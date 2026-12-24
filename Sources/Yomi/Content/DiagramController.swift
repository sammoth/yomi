import AppKit
import DiagramEditor
import UniformTypeIdentifiers
import WebKit
import YomiCore

/// A Mermaid file, or a diagram in a Markdown note, on a canvas, drawn and edited by the page in
/// Vendor/archyne. The page holds the drawing; the file's text, its saving
/// and the other views showing it are the shared `TextDocument`'s.
@MainActor
final class DiagramController: NSViewController, NoteContentController, TextDocumentObserver {
    private let workspace: Workspace
    private var webView: WKWebView!
    private var document: TextDocument?
    /// The page knows files by number. An edit may still be on its way here
    /// when another file is loaded, so it says which one it's to.
    private var number = 0
    private var shown: [Int: Shown] = [:]
    private var isPageReady = false
    private var isLoading = false
    private var readyCallbacks: [@MainActor () -> Void] = []

    var fileURL: URL? { document?.url }
    var openDocument: (any OpenDocument)? { document }

    /// What the page was given to edit: a file, or a diagram in one.
    private final class Shown {
        let document: TextDocument
        var block: DiagramBlockTracker?
        init(_ document: TextDocument, block: DiagramBlockTracker?) {
            self.document = document
            self.block = block
        }
    }

    /// The diagram, if it's one in a note.
    var block: DiagramBlockTracker? { shown[number]?.block }
    /// It's another of the note's diagrams now, counted from the top.
    var onBlockChange: (() -> Void)?
    /// A diagram that's no longer in its note was saved as a file.
    var onSaved: ((URL) -> Void)?
    private let notice = NSStackView()
    private let noticeText = NSTextField(labelWithString: "")
    /// Edited since its note lost it: only here.
    private var unsavedCode: String?

    init(workspace: Workspace) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged(_:)), name: Self.themeDidChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// How wide the panels are and such, by the page's names for them. The
    /// page's own storage is gone when Yomi quits.
    private static var remembered: [String: String] = isTest ? [:] : UserDefaults.standard.dictionary(forKey: "diagram.preferences") as? [String: String] ?? [:] {
        didSet { if !isTest { UserDefaults.standard.set(remembered, forKey: "diagram.preferences") } }
    }
    private static let themeKey = "graph:theme"
    private static let themeDidChange = Notification.Name("YomiDiagramThemeDidChange")

    /// For the diagrams in notes, which are always on black: the page's
    /// theme, if it's a dark one.
    static var noteTheme: String { ["dark", "system", "light"].contains(remembered[themeKey]) ? "dark" : "mermaid" }

    private func remember(_ value: String?, for key: String) {
        guard Self.remembered[key] != value else { return }
        let old = Self.noteTheme
        Self.remembered[key] = value
        guard key == Self.themeKey else { return }
        NotificationCenter.default.post(name: Self.themeDidChange, object: self)
        if Self.noteTheme != old { DiagramDrawings.shared.drawAgain() }
    }

    /// Chosen in another tab.
    @objc private func themeChanged(_ notification: Notification) {
        guard notification.object as? DiagramController !== self, isPageReady, let choice = Self.remembered[Self.themeKey] else { return }
        webView.callAsyncJavaScript("window.postMessage({ type: 'theme', choice }, '*')", arguments: ["choice": choice], in: nil, in: .page)
    }

    private static let isTest = ProcessInfo.processInfo.environment["YOMI_SNAPSHOT"] != nil
    private static let store = WKWebsiteDataStore.nonPersistent()

    /// WebKit changes what's typed as text views do: it corrects spelling,
    /// and makes a dash of `--`. Nobody wants that in a diagram. It goes by
    /// these, or the system's settings; set for this launch only, over any it
    /// has kept. Before the app's first web view, as it reads them once.
    static func typeAsIs() {
        let defaults = UserDefaults.standard
        var values = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        for name in ["SpellingCorrection", "DashSubstitution", "QuoteSubstitution", "TextReplacement"] {
            values["WebAutomatic\(name)Enabled"] = false
        }
        defaults.setVolatileDomain(values, forName: UserDefaults.argumentDomain)
    }

    override func loadView() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = Self.store
        config.setURLSchemeHandler(DiagramPageFiles(), forURLScheme: DiagramPageFiles.scheme)
        config.userContentController.add(Messages(controller: self), name: "yomi")
        config.userContentController.addScriptMessageHandler(DiagramPicture(), contentWorld: .page, name: "yomiDraw")
        if let values = try? JSONEncoder().encode(Self.remembered), let json = String(data: values, encoding: .utf8) {
            config.userContentController.addUserScript(WKUserScript(
                source: "for (const [key, value] of Object.entries(\(json))) localStorage.setItem(key, value)",
                injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        config.preferences.drawAtDisplayRate()
        webView = WKWebView(frame: .zero, configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        webView.underPageBackgroundColor = Theme.background
        webView.navigationDelegate = self
        webView.uiDelegate = self
        view = ThemedBackgroundView()
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor), webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.topAnchor.constraint(equalTo: view.topAnchor), webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        addNotice()
        webView.load(URLRequest(url: DiagramPageFiles.index))
    }

    // MARK: The file

    func load(_ url: URL) { load(url, block: nil) }

    func load(_ url: URL, block: DiagramBlockTracker?) {
        _ = view
        let next = workspace.textDocuments.document(for: url)
        guard next !== document || block != nil || self.block != nil else { return }
        document?.removeObserver(self)
        document = next
        next.addObserver(self)
        number += 1
        shown = shown.filter { $0.key >= number - 1 }
        shown[number] = Shown(next, block: block)
        unsavedCode = nil
        updateNotice()
        isLoading = true
        // Off screen, the page draws nothing: coming back, it would show the
        // last file until it has.
        if webView.isHiddenOrHasHiddenAncestor || webView.window == nil { webView.alphaValue = 0 }
        send(isAnother: true)
    }

    private func send(isAnother: Bool) {
        guard isPageReady, let document else { return }
        webView.callAsyncJavaScript("window.postMessage({ type: 'load', doc, code, fresh }, '*')",
                                    arguments: ["doc": number, "code": block?.code ?? document.text, "fresh": isAnother], in: nil, in: .page)
    }

    /// The page keeps what still exists where it was, even if the new text
    /// says nothing of its layout.
    func textDocument(_ document: TextDocument, didChange change: TextChange) {
        guard let old = block else { return send(isAnother: false) }
        shown[number]?.block?.noteChanged(to: document.text)
        guard let new = block else { return }
        if new.block != nil, new.code != old.code || unsavedCode != nil {
            unsavedCode = nil
            send(isAnother: false)
        }
        updateNotice()
        if new.index != old.index { onBlockChange?() }
    }

    // MARK: No longer in its note

    private func addNotice() {
        noticeText.lineBreakMode = .byTruncatingTail
        noticeText.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let button = NSButton(title: "Save as a File", target: self, action: #selector(saveAsFile))
        button.controlSize = .small
        let red = NSColor(srgbRed: 0.95, green: 0.35, blue: 0.36, alpha: 1)
        let sign = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Warning") ?? NSImage())
        sign.symbolConfiguration = .init(pointSize: 15, weight: .semibold)
        sign.contentTintColor = red
        noticeText.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        notice.setViews([sign, noticeText, button], in: .leading)
        notice.spacing = 12
        notice.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        notice.wantsLayer = true
        notice.layer?.backgroundColor = NSColor(white: 0.17, alpha: 1).cgColor
        notice.layer?.cornerRadius = 8
        notice.layer?.borderColor = red.cgColor
        notice.layer?.borderWidth = 1.5
        notice.isHidden = true
        notice.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(notice)
        NSLayoutConstraint.activate([
            notice.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            notice.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20),
            notice.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -40),
        ])
    }

    private var noteName: String { document?.url.deletingPathExtension().lastPathComponent ?? "" }

    private func updateNotice() {
        notice.isHidden = block == nil || block?.block != nil
        noticeText.stringValue = "This diagram is no longer in \u{201C}\(noteName)\u{201D}. Changes to it aren\u{2019}t saved."
    }

    @objc private func saveAsFile() {
        guard let block, let folder = document?.url.deletingLastPathComponent() else { return }
        do {
            onSaved?(try workspace.createDiagram(in: folder, named: noteName + " diagram", code: unsavedCode ?? block.code))
        } catch {
            if let window = view.window { NSAlert(error: error).beginSheetModal(for: window) }
        }
    }

    func flush() { document?.flush() }
    func fileMayHaveChanged() { document?.fileMayHaveChanged() }

    func close() {
        document?.removeObserver(self)
        document = nil
        shown = [:]
        webView?.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    func focusEditor() { view.window?.makeFirstResponder(webView) }

    /// Ready when it's drawn, or after three seconds.
    func whenReady(_ ready: @escaping @MainActor () -> Void) {
        guard isLoading else { ready(); return }
        readyCallbacks.append(ready)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            MainActor.assumeIsolated { self?.finishLoading() }
        }
    }

    func visibilityChanged(_ visible: Bool) {
        guard visible, webView.alphaValue == 0 else { return }
        // Should the page never say it has drawn.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated { self?.webView.alphaValue = 1 }
        }
    }

    private func finishLoading() {
        isLoading = false
        let callbacks = readyCallbacks
        readyCallbacks = []
        for callback in callbacks { callback() }
    }

    fileprivate func received(_ message: [String: Any]) {
        let number = message["doc"] as? Int
        switch message["type"] as? String {
        case "ready":
            isPageReady = true
            send(isAnother: true)
        case "loaded":
            if number == self.number { finishLoading() }
        case "painted":
            if number == self.number { webView.alphaValue = 1 }
        case "remember":
            if let key = message["key"] as? String { remember(message["value"] as? String, for: key) }
        case "change":
            if let number, let shown = shown[number], let code = message["code"] as? String { edit(shown, to: code, isCurrent: number == self.number) }
        default: break
        }
    }

    private func edit(_ shown: Shown, to code: String, isCurrent: Bool) {
        let document = shown.document
        if document.problem?.preventsEditing == true {
            // The page can't be told not to edit, only to go back.
            if isCurrent { send(isAnother: false) }
            return
        }
        var text = code
        if let old = shown.block {
            // Nobody kept it up to date if another file is shown by now.
            shown.block?.noteChanged(to: document.text)
            guard let changed = shown.block?.replaceCode(with: code) else {
                if isCurrent {
                    unsavedCode = code
                    updateNotice()
                }
                return
            }
            DiagramDrawings.shared.changed(old.code, to: shown.block?.code ?? code)
            text = changed
        }
        document.edit(text, from: isCurrent ? self : nil)
        // Its last editor may be gone, and with it who'd save it.
        if !isCurrent { document.flush() }
    }

    /// The web view keeps what it's given for good, so not the controller.
    private final class Messages: NSObject, WKScriptMessageHandler {
        weak var controller: DiagramController?
        init(controller: DiagramController) { self.controller = controller }
        func userContentController(_ content: WKUserContentController, didReceive message: WKScriptMessage) {
            if let body = message.body as? [String: Any] { controller?.received(body) }
        }
    }
}

extension DiagramController: WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    /// The page stays; what it exports is saved. It has no links.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if action.shouldPerformDownload { return .download }
        return action.request.url == DiagramPageFiles.index ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let panel = NSSavePanel()
        let name = noteName + (block.map { " diagram \($0.index + 1)" } ?? "")
        panel.nameFieldStringValue = name + "." + (suggestedFilename as NSString).pathExtension
        panel.directoryURL = document?.url.deletingLastPathComponent()
        guard let window = view.window, await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return nil }
        // The panel has asked about replacing it.
        try? FileManager.default.removeItem(at: url)
        return url
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        guard let window = view.window, await panel.beginSheetModal(for: window) == .OK else { return nil }
        return panel.urls
    }

    /// WebKit's process for the page ended: start it again.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isPageReady = false
        webView.load(URLRequest(url: DiagramPageFiles.index))
    }
}

/// The page's own files, which are all it can load.
@MainActor
final class DiagramPageFiles: NSObject, WKURLSchemeHandler {
    static let scheme = "yomi-diagram"
    static let index = URL(string: "\(scheme)://page/index.html")!
    /// Without the editor: see `DiagramDrawings`.
    static let drawing = URL(string: "\(scheme)://page/index.html#draw")!

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let folder = DiagramPage.folder.standardizedFileURL
        let file = folder.appendingPathComponent(url.path).standardizedFileURL
        guard file.path.hasPrefix(folder.path + "/"), let data = try? Data(contentsOf: file) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
            "Content-Type": type.hasPrefix("text/") ? type + "; charset=utf-8" : type, "Content-Length": "\(data.count)",
        ])!)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

private extension WKPreferences {
    /// WebKit holds pages near 60 frames a second, also on faster displays.
    /// Only its list of features, which isn't public, can turn that off;
    /// without it, it stays at 60.
    func drawAtDisplayRate() {
        let list = NSSelectorFromString("_features"), set = NSSelectorFromString("_setEnabled:forFeature:")
        guard WKPreferences.responds(to: list), responds(to: set),
              let features = (WKPreferences.self as AnyObject).perform(list)?.takeUnretainedValue() as? [NSObject],
              let feature = features.first(where: {
                  $0.responds(to: NSSelectorFromString("key")) && $0.value(forKey: "key") as? String == "PreferPageRenderingUpdatesNear60FPSEnabled"
              }) else { return }
        typealias SetEnabled = @convention(c) (NSObject, Selector, Bool, NSObject) -> Void
        unsafeBitCast(method(for: set), to: SetEnabled.self)(self, set, false, feature)
    }
}
