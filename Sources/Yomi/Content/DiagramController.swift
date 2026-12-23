import AppKit
import DiagramEditor
import UniformTypeIdentifiers
import WebKit
import YomiCore

/// A Mermaid file on a canvas, drawn and edited by the page in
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
    private var documents: [Int: TextDocument] = [:]
    private var isPageReady = false
    private var isLoading = false
    private var readyCallbacks: [@MainActor () -> Void] = []

    var fileURL: URL? { document?.url }

    init(workspace: Workspace) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// How wide the panels are and such, by the page's names for them. The
    /// page's own storage is gone when Yomi quits.
    private static var remembered: [String: String] = isTest ? [:] : UserDefaults.standard.dictionary(forKey: "diagram.preferences") as? [String: String] ?? [:] {
        didSet { if !isTest { UserDefaults.standard.set(remembered, forKey: "diagram.preferences") } }
    }
    private static let isTest = ProcessInfo.processInfo.environment["YOMI_SNAPSHOT"] != nil
    private static let store = WKWebsiteDataStore.nonPersistent()

    override func loadView() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = Self.store
        config.setURLSchemeHandler(PageFiles(), forURLScheme: PageFiles.scheme)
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
        view = webView
        webView.load(URLRequest(url: PageFiles.index))
    }

    // MARK: The file

    func load(_ url: URL) {
        _ = view
        let next = workspace.textDocuments.document(for: url)
        guard next !== document else { return }
        document?.removeObserver(self)
        document = next
        next.addObserver(self)
        number += 1
        documents = documents.filter { $0.key >= number - 1 }
        documents[number] = next
        isLoading = true
        // Off screen, the page draws nothing: coming back, it would show the
        // last file until it has.
        if webView.isHiddenOrHasHiddenAncestor || webView.window == nil { webView.alphaValue = 0 }
        send(isAnother: true)
    }

    private func send(isAnother: Bool) {
        guard isPageReady, let document else { return }
        webView.callAsyncJavaScript("window.postMessage({ type: 'load', doc, code, fresh }, '*')",
                                    arguments: ["doc": number, "code": document.text, "fresh": isAnother], in: nil, in: .page)
    }

    /// The page keeps what still exists where it was, even if the new text
    /// says nothing of its layout.
    func textDocument(_ document: TextDocument, didChange change: TextChange) { send(isAnother: false) }

    func flush() { document?.flush() }
    func fileMayHaveChanged() { document?.fileMayHaveChanged() }

    func close() {
        document?.removeObserver(self)
        document = nil
        documents = [:]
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
            if let key = message["key"] as? String { Self.remembered[key] = message["value"] as? String }
        case "change":
            if let document = number.flatMap({ documents[$0] }), let code = message["code"] as? String {
                document.edit(code, from: document === self.document ? self : nil)
                // Its last editor may be gone, and with it who'd save it.
                if document !== self.document { document.flush() }
            }
        default: break
        }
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
        return action.request.url == PageFiles.index ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let panel = NSSavePanel()
        let name = document?.url.deletingPathExtension().lastPathComponent ?? "Diagram"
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
        webView.load(URLRequest(url: PageFiles.index))
    }
}

/// The page's own files, which are all it can load.
@MainActor
private final class PageFiles: NSObject, WKURLSchemeHandler {
    static let scheme = "yomi-diagram"
    static let index = URL(string: "\(scheme)://page/index.html")!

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
