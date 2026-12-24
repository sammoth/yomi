import AppKit
import PDFKit
import WebKit
import YomiCore

// MARK: - Rich text

/// RTF and RTFD in the same text view TextEdit uses, with a formatting bar
/// above it (part of this view, so nothing else moves when it shows).
/// Saved automatically. Word, ODT and .doc files open read-only,
/// because saving through `NSAttributedString` would lose their formatting.
@MainActor
final class RichTextController: NSViewController, NoteContentController, NSTextViewDelegate {
    private let workspace: Workspace
    private var textView: SpellingTextView!
    private let formattingBar = FormattingBar()

    var fileURL: URL? { textView?.document?.url }
    var openDocument: (any OpenDocument)? { textView?.document }

    init(workspace: Workspace) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let scroll: NSScrollView
        (scroll, textView) = SpellingTextView.inScrollView()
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

    func load(_ url: URL) {
        _ = view
        flush()
        let document = workspace.storageDocuments.document(for: url)
        textView.show(document)
        if document.storage.length == 0 { textView.typingAttributes = StorageDocument.emptyRichAttributes }
        // Word and other read-only formats get no formatting bar.
        formattingBar.isHidden = !document.isEditable
        formattingBar.refresh()
    }

    func undoManager(for view: NSTextView) -> UndoManager? { textView.document?.undoManager }
    func textDidChange(_ notification: Notification) { textView.document?.edited(in: textView) }

    func flush() { textView?.document?.flush() }

    func fileMayHaveChanged() {
        textView.document?.fileMayHaveChanged()
        formattingBar.isHidden = textView.document?.isEditable != true
        formattingBar.refresh()
    }

    func close() {
        flush()
        textView?.show(nil)
    }

    var caret: TextCaret? { TextCaret.of(textView) }

    func placeCaret(_ caret: TextCaret, atFraction fraction: Double) {
        SearchHighlight.place(caret, in: textView, atFraction: fraction)
    }

    func reveal(line: Int?, pattern: SearchPattern, scroll: Bool) {
        SearchHighlight.apply(pattern, in: textView, line: line, scroll: scroll)
    }

    func focusEditor() {
        view.window?.makeFirstResponder(textView)
    }
}

// MARK: - HTML

/// For when the process a page runs in ends: WebKit then leaves the view
/// blank. It's shown again, but not over and over if it's the page's doing.
@MainActor
struct PageRecovery {
    private var last = Date.distantPast

    mutating func mayShowAgain() -> Bool {
        defer { last = Date() }
        return Date().timeIntervalSince(last) > 10
    }
}

/// HTML in a web view, read-only. Pages can load anything under the notes
/// folder (stylesheets, images). Links to files in the folder open in
/// Yomi; web links open in the browser.
@MainActor
final class WebController: NSViewController, NoteContentController, WKNavigationDelegate {
    private(set) var fileURL: URL?
    private let workspace: Workspace
    private var webView: LinkWebView!
    private var loadedDate: Date?
    /// A find to run once the page has loaded.
    private var pendingFind: String?
    /// While a page loads: callbacks waiting for it (see `whenReady`).
    private var isLoadingPage = false
    private var recovery = PageRecovery()
    private var readyCallbacks: [@MainActor () -> Void] = []
    var onOpenFile: ((URL, PanesController.Destination) -> Void)?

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
              style.textContent = ':where(:root) { color-scheme: light dark; \(Theme.scrollCSS) }';
              (document.head || document.documentElement).prepend(style);
            })();
            """,
            injectionTime: .atDocumentStart, forMainFrameOnly: true)
        config.userContentController.addUserScript(colorScheme)
        webView = LinkWebView(frame: .zero, configuration: config)
        webView.onOpenLink = { [weak self] in self?.open($0, in: $1) }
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
        webView.loadFileURL(url, allowingReadAccessTo: workspace.folder(of: url)?.url ?? url.deletingLastPathComponent())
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

    /// WebKit's find shows the first match of one term; lines don't
    /// map onto a rendered page.
    func reveal(line: Int?, pattern: SearchPattern, scroll: Bool) {
        guard scroll, let fileURL,
              let term = pattern.literals(in: workspace.entry(for: fileURL).flatMap { workspace.snapshot?.texts[$0.id] } ?? "").first else { return }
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

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if let fileURL, recovery.mayShowAgain() { load(fileURL) } else { pageLoaded() }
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
        }
        decisionHandler(.cancel)
        open(target, in: self.webView.destination(of: action))
    }

    private func open(_ target: URL, in destination: PanesController.Destination) {
        if !target.isFileURL {
            NSWorkspace.shared.open(target)
        } else if FileManager.default.fileExists(atPath: target.path) {
            onOpenFile?(target, destination)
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
    private let workspace: Workspace
    private let imageView = NSImageView()
    private let marks = PictureMarks()
    private var fitsWindow = true
    private var loadedDate: Date?

    init(workspace: Workspace) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        scrollView = NSScrollView()
        scrollView.contentView = CenteringClipView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.themeScrollers()
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.05
        scrollView.maxMagnification = 16
        scrollView.backgroundColor = Theme.background
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.animates = true
        imageView.imageFrameStyle = .none
        scrollView.documentView = imageView
        marks.autoresizingMask = [.width, .height]
        imageView.addSubview(marks)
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
        marks.marks = []
        // Pixel size, so a 2x screenshot shows at its real size.
        let rep = image.representations.first
        let scale = view.window?.backingScaleFactor ?? 2
        // A drawing (SVG) has no pixels, only a size.
        let size = rep.flatMap { $0.pixelsWide > 0 ? NSSize(width: CGFloat($0.pixelsWide) / scale, height: CGFloat($0.pixelsHigh) / scale) : nil } ?? image.size
        imageView.frame = NSRect(origin: .zero, size: size)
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

    /// Marks the words that were recognised. `line` is one of the text
    /// that's searched.
    func reveal(line: Int?, pattern: SearchPattern, scroll: Bool) {
        let found = fileURL.flatMap { workspace.entry(for: $0) }.flatMap { workspace.snapshot?.fileTexts[$0.id] }
        guard let found, !pattern.isEmpty else { marks.marks = []; return }
        let runs = pattern.runs(in: found.text)
        marks.marks = runs.flatMap { run in found.boxes(for: run.range).map { ($0, run.term) } }
        guard scroll else { return }
        let lines = FileText.lines(of: found.text)
        let start = line.flatMap { lines.indices.contains($0) ? lines[$0].location : nil } ?? 0
        guard let box = runs.first(where: { $0.range.location >= start }).flatMap({ found.boxes(for: $0.range).first }) else { return }
        imageView.layoutSubtreeIfNeeded()
        marks.scrollToVisible(marks.rect(of: box).insetBy(dx: -40, dy: -40))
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

/// The matches of a search, over the picture they're in.
final class PictureMarks: NSView {
    /// Boxes in parts of the picture's size, from its top left corner, and
    /// the number of the term that's there.
    var marks: [(box: CGRect, term: Int)] = [] {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }
    /// Clicks are for the picture.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func rect(of box: CGRect) -> NSRect {
        NSRect(x: box.minX * bounds.width, y: box.minY * bounds.height, width: box.width * bounds.width, height: box.height * bounds.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        for (box, term) in marks {
            let rect = rect(of: box).insetBy(dx: -2, dy: -1)
            let color = SearchHighlight.color(ofTerm: term)
            color.withAlphaComponent(0.3).setFill()
            color.withAlphaComponent(1).setStroke()
            let path = NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
            path.fill()
            path.stroke()
        }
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
    private let workspace: Workspace
    private var pdfView: PDFView!
    private var loadedDate: Date?

    init(workspace: Workspace) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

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
        pdfView.themeScrollers()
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

    /// `line` is one of the text that's searched, which comes from the pages'.
    func reveal(line: Int?, pattern: SearchPattern, scroll: Bool) {
        guard let document = pdfView.document else { return }
        let fileText = fileURL.flatMap { workspace.entry(for: $0) }.flatMap { workspace.snapshot?.fileTexts[$0.id] }
        guard let fileText, !pattern.isEmpty else { pdfView.highlightedSelections = nil; return }
        // Getting a page's text takes a while: only for those with matches.
        let lines = FileText.lines(of: fileText.text), text = fileText.text as NSString
        var selections: [PDFSelection] = [], target: PDFSelection?
        for (i, start) in fileText.pages.enumerated() where selections.count < 2000 {
            let end = i + 1 < fileText.pages.count ? fileText.pages[i + 1] : lines.count
            guard start < end, end <= lines.count, let page = document.page(at: i) else { continue }
            let range = NSRange(location: lines[start].location, length: lines[end - 1].upperBound - lines[start].location)
            guard !pattern.runs(in: text.substring(with: range), limit: 1).isEmpty, let string = page.string else { continue }
            let wanted = line.flatMap { $0 >= start && $0 < end ? $0 - start : nil }.flatMap { line -> Int? in
                let lines = FileText.lines(of: string)
                return lines.indices.contains(line) ? lines[line].location : nil
            }
            for (range, term) in pattern.runs(in: string) {
                guard let selection = page.selection(for: range) else { continue }
                selection.color = SearchHighlight.color(ofTerm: term).withAlphaComponent(1)
                selections.append(selection)
                if target == nil, let wanted, range.location >= wanted { target = selection }
            }
        }
        pdfView.highlightedSelections = selections.isEmpty ? nil : selections
        if scroll, let target = target ?? selections.first { pdfView.go(to: target) }
    }
}
