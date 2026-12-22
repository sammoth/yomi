import AppKit
import PDFKit
import WebKit
import YomiCore

/// Modification date, for noticing changes made by other apps to files
/// that can't be compared as text.
private func modificationDate(_ url: URL) -> Date? {
    (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
}

// MARK: - Rich text

/// RTF and RTFD in the same text view TextEdit uses, with a formatting bar
/// above it (part of this view, so nothing else moves when it shows).
/// Saved automatically. Word, ODT and .doc files open read-only,
/// because saving through `NSAttributedString` would lose their formatting.
@MainActor
final class RichTextController: NSViewController, NoteContentController, NSTextViewDelegate {
    private(set) var fileURL: URL?
    private var textView: NSTextView!
    private let formattingBar = FormattingBar()
    private var isDirty = false
    private var loadedDate: Date?
    private lazy var autosaver = Autosaver { [weak self] in self?.save() }

    override func loadView() {
        let scroll = SpellingTextView.scrollableTextView()
        textView = scroll.documentView as? NSTextView
        textView.isRichText = true
        textView.importsGraphics = true
        textView.allowsImageEditing = true
        textView.allowsUndo = true
        textView.usesFontPanel = true
        textView.usesRuler = true
        // Not AppKit's bar: it's a title-bar accessory that shifts the
        // window's content when it comes and goes. FormattingBar replaces it.
        textView.usesInspectorBar = false
        textView.usesFindBar = true
        textView.textContainerInset = NSSize(width: 32, height: 24)
        textView.backgroundColor = Theme.background
        textView.delegate = self
        formattingBar.textView = textView

        let container = NSView()
        let stack = NSStackView(views: [formattingBar, scroll])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .width
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        view = container
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        formattingBar.refresh()
    }

    static func isEditable(_ url: URL) -> Bool {
        ["rtf", "rtfd"].contains(url.pathExtension.lowercased())
    }

    func load(_ url: URL) {
        _ = view
        autosaver.flush()
        fileURL = url
        reload()
        textView.undoManager?.removeAllActions()
        textView.scrollToBeginningOfDocument(nil)
    }

    private func reload() {
        guard let fileURL else { return }
        let text = NSMutableAttributedString(attributedString: (try? NSAttributedString(url: fileURL, options: [:], documentAttributes: nil))
            ?? NSAttributedString(string: "This file couldn't be read."))
        // Text with no colour would draw black, invisible on the black
        // background: give it the standard text colour (other apps read
        // that back as plain black).
        text.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: text.length)) { color, range, _ in
            if color == nil { text.addAttribute(.foregroundColor, value: NSColor.textColor, range: range) }
        }
        textView.textStorage?.setAttributedString(text)
        if text.length == 0 {
            // A new, empty note: start with a readable font, not AppKit's
            // Helvetica 12 (and a named font, so the font menu shows it), in the standard (appearance-following) colour.
            textView.typingAttributes = [.font: NSFont(name: "HelveticaNeue", size: 15) ?? .systemFont(ofSize: 15), .foregroundColor: NSColor.textColor]
        }
        textView.isEditable = Self.isEditable(fileURL)
        // Word and other read-only formats get no formatting bar.
        formattingBar.isHidden = !textView.isEditable
        formattingBar.refresh()
        isDirty = false
        loadedDate = modificationDate(fileURL)
    }

    func textDidChange(_ notification: Notification) {
        isDirty = true
        autosaver.schedule()
    }

    private func save() {
        guard let fileURL, isDirty, Self.isEditable(fileURL), let storage = textView.textStorage else { return }
        let range = NSRange(location: 0, length: storage.length)
        do {
            if fileURL.pathExtension.lowercased() == "rtfd" {
                let wrapper = try storage.fileWrapper(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
                try wrapper.write(to: fileURL, options: .atomic, originalContentsURL: fileURL)
            } else {
                let data = try storage.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
                try data.write(to: fileURL, options: .atomic)
            }
            isDirty = false
            loadedDate = modificationDate(fileURL)
        } catch {
            NSLog("Yomi: saving \(fileURL.path) failed: \(error)")
        }
    }

    func flush() { autosaver.flush() }

    func fileMayHaveChanged() {
        guard let fileURL, !isDirty, modificationDate(fileURL) != loadedDate else { return }
        let selection = textView.selectedRanges
        reload()
        let length = textView.string.utf16.count
        textView.selectedRanges = selection.filter { $0.rangeValue.upperBound <= length }
    }

    func reveal(line: Int?, terms: [String], scroll: Bool) {
        SearchHighlight.apply(terms, in: textView, line: line, scroll: scroll)
    }

    func focusEditor() {
        view.window?.makeFirstResponder(textView)
    }
}

// MARK: - HTML

/// HTML in a web view, read-only. Pages can load anything under the notes
/// folder (stylesheets, images). Links to files in the folder open in
/// Yomi; web links open in the browser.
@MainActor
final class WebController: NSViewController, NoteContentController, WKNavigationDelegate {
    private(set) var fileURL: URL?
    private let workspace: Workspace
    private var webView: WKWebView!
    private var loadedDate: Date?
    /// A find to run once the page has loaded.
    private var pendingFind: String?
    /// While a page loads: callbacks waiting for it (see `whenReady`).
    private var isLoadingPage = false
    private var readyCallbacks: [@MainActor () -> Void] = []
    var onOpenFile: ((URL) -> Void)?

    init(workspace: Workspace) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        // The view draws no background of its own (so pages sit on the
        // window's), which leaves unstyled pages as black text on a dark
        // window in dark mode. Declaring that pages support both schemes
        // makes WebKit's default text and controls follow the appearance.
        // A page's own color-scheme or colours still win: this rule comes
        // first and has the lowest specificity.
        let colorScheme = WKUserScript(
            source: """
            (function () {
              var style = document.createElement('style');
              style.textContent = ':where(:root) { color-scheme: light dark; }';
              (document.head || document.documentElement).prepend(style);
            })();
            """,
            injectionTime: .atDocumentStart, forMainFrameOnly: true)
        config.userContentController.addUserScript(colorScheme)
        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.allowsMagnification = true
        webView.setValue(false, forKey: "drawsBackground")
        view = webView
    }

    func load(_ url: URL) {
        _ = view
        fileURL = url
        loadedDate = modificationDate(url)
        isLoadingPage = true
        webView.loadFileURL(url, allowingReadAccessTo: workspace.root ?? url.deletingLastPathComponent())
    }

    /// Ready when the page has loaded (or failed); after a second at most,
    /// so a slow page shows progressively instead of not at all.
    func whenReady(_ ready: @escaping @MainActor () -> Void) {
        guard isLoadingPage else { ready(); return }
        readyCallbacks.append(ready)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated { self?.pageLoaded() }
        }
    }

    private func pageLoaded() {
        isLoadingPage = false
        let callbacks = readyCallbacks
        readyCallbacks = []
        for callback in callbacks { callback() }
    }

    func flush() {}

    func fileMayHaveChanged() {
        guard let fileURL, modificationDate(fileURL) != loadedDate else { return }
        loadedDate = modificationDate(fileURL)
        webView.reload()
    }

    /// WebKit's find shows the first match of the first term; lines don't
    /// map onto a rendered page.
    func reveal(line: Int?, terms: [String], scroll: Bool) {
        guard scroll, let term = terms.first else { return }
        if webView.isLoading { pendingFind = term } else { find(term) }
    }

    private func find(_ term: String) {
        let config = WKFindConfiguration()
        config.caseSensitive = false
        config.wraps = true
        webView.find(term, configuration: config) { _ in }
    }

    /// With YOMI_DEBUG set, log what loaded: title, stylesheet and images.
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageLoaded()
        if let term = pendingFind {
            pendingFind = nil
            find(term)
        }
        guard ProcessInfo.processInfo.environment["YOMI_DEBUG"] != nil else { return }
        let js = "[document.title, getComputedStyle(document.body).backgroundColor, 'text ' + getComputedStyle(document.body).color, Array.from(document.images).map(i => i.src.split('/').pop() + ':' + i.naturalWidth).join(',')].join(' | ')"
        webView.evaluateJavaScript(js) { result, error in
            NSLog("Yomi: web loaded: \(result ?? "nil") \(error.map { "\($0)" } ?? "")")
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        pageLoaded()
        NSLog("Yomi: web load failed: \(error)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        pageLoaded()
        NSLog("Yomi: web load failed: \(error)")
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard action.navigationType == .linkActivated, let target = action.request.url else {
            decisionHandler(.allow)
            return
        }
        if target.isFileURL {
            // Same page, different anchor: let the web view scroll.
            if let fileURL, target.path == fileURL.path {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
            if FileManager.default.fileExists(atPath: target.path) { onOpenFile?(target) }
        } else {
            decisionHandler(.cancel)
            NSWorkspace.shared.open(target)
        }
    }
}

// MARK: - Images

/// One image, fitted to the window until you zoom (pinch, or ⌘+/⌘−).
/// Animated GIFs play.
@MainActor
final class ImageController: NSViewController, NoteContentController {
    private(set) var fileURL: URL?
    private var scrollView: NSScrollView!
    private let imageView = NSImageView()
    private var fitsWindow = true
    private var loadedDate: Date?

    override func loadView() {
        scrollView = NSScrollView()
        scrollView.contentView = CenteringClipView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.05
        scrollView.maxMagnification = 16
        scrollView.backgroundColor = Theme.background
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.animates = true
        imageView.imageFrameStyle = .none
        scrollView.documentView = imageView
        NotificationCenter.default.addObserver(self, selector: #selector(userMagnified),
                                               name: NSScrollView.willStartLiveMagnifyNotification, object: scrollView)
        view = scrollView
    }

    /// Whether AppKit can draw this file; Quick Look handles the rest.
    static func canShow(_ url: URL) -> Bool {
        NSImage(contentsOf: url)?.isValid ?? false
    }

    func load(_ url: URL) {
        _ = view
        fileURL = url
        loadedDate = modificationDate(url)
        let image = NSImage(contentsOf: url) ?? NSImage()
        imageView.image = image
        // Pixel size, so a 2x screenshot shows at its real size.
        let rep = image.representations.first
        let size = (rep.map { NSSize(width: $0.pixelsWide, height: $0.pixelsHigh) }).flatMap { $0.width > 0 ? $0 : nil } ?? image.size
        let scale = view.window?.backingScaleFactor ?? 2
        imageView.frame = NSRect(origin: .zero, size: NSSize(width: size.width / scale, height: size.height / scale))
        fitsWindow = true
        fit()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if fitsWindow { fit() }
    }

    /// Fit inside the window without enlarging past actual size.
    private func fit() {
        let image = imageView.frame.size
        let space = scrollView.contentSize
        guard image.width > 0, image.height > 0, space.width > 0 else { return }
        let scale = min(1, min(space.width / image.width, space.height / image.height))
        scrollView.magnification = scale
    }

    @objc private func userMagnified() { fitsWindow = false }

    func zoomIn() { fitsWindow = false; scrollView.magnification *= 1.25 }
    func zoomOut() { fitsWindow = false; scrollView.magnification /= 1.25 }
    func zoomToFit() { fitsWindow = true; fit() }

    func flush() {}

    func fileMayHaveChanged() {
        guard let fileURL, modificationDate(fileURL) != loadedDate else { return }
        load(fileURL)
    }
}

/// Keeps a smaller-than-window document centred instead of pinned to the
/// bottom-left corner.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView else { return rect }
        if rect.width > document.frame.width { rect.origin.x = (document.frame.width - rect.width) / 2 }
        if rect.height > document.frame.height { rect.origin.y = (document.frame.height - rect.height) / 2 }
        return rect
    }
}

// MARK: - PDF

@MainActor
final class PDFController: NSViewController, NoteContentController {
    private(set) var fileURL: URL?
    private var pdfView: PDFView!
    private var loadedDate: Date?

    override func loadView() {
        pdfView = PDFView()
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displaysPageBreaks = true
        pdfView.backgroundColor = Theme.background
        view = pdfView
    }

    func load(_ url: URL) {
        _ = view
        fileURL = url
        loadedDate = modificationDate(url)
        pdfView.document = PDFDocument(url: url)
        pdfView.highlightedSelections = nil
        if ProcessInfo.processInfo.environment["YOMI_DEBUG"] != nil {
            NSLog("Yomi: pdf pages=\(pdfView.document?.pageCount ?? -1) frame=\(pdfView.frame)")
        }
    }

    func flush() {}

    func fileMayHaveChanged() {
        guard let fileURL, modificationDate(fileURL) != loadedDate else { return }
        let page = pdfView.currentPage.flatMap { pdfView.document?.index(for: $0) }
        load(fileURL)
        if let page, let restored = pdfView.document?.page(at: page) { pdfView.go(to: restored) }
    }

    func reveal(line: Int?, terms: [String], scroll: Bool) {
        guard let document = pdfView.document else { return }
        let selections = terms.flatMap { document.findString($0, withOptions: [.caseInsensitive, .diacriticInsensitive]) }
        for selection in selections { selection.color = .findHighlightColor }
        pdfView.highlightedSelections = selections.isEmpty ? nil : selections
        if scroll, let first = selections.first { pdfView.go(to: first) }
    }
}
