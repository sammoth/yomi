import AppKit
import WebKit
import YomiCore

/// Every match of a search, note by note (`SearchResultsHTML`), in a web
/// view. Clicking a header opens the note; clicking a line opens it there.
@MainActor
final class SearchResultsController: NSViewController, NoteContentController, WKNavigationDelegate {
    var fileURL: URL? { nil }
    /// Open a note at a zero-based line.
    var onOpen: ((URL, Int) -> Void)?

    private var webView: WKWebView!
    private var targets: [(URL, Int)] = []
    /// The last results shown, for re-rendering when settings change.
    private var last: (hits: [NoteSearch.Hit], terms: [String], snapshot: FolderSnapshot?)?
    private var shellLoaded = false
    /// Rendered but not yet on the page (the shell is still loading).
    private var pendingBody: String?
    private var rendering = false
    private var readyCallbacks: [@MainActor () -> Void] = []

    override func loadView() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        webView.loadHTMLString(SearchResultsHTML.shell, baseURL: nil)
        view = webView
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: Settings.didChange, object: nil)
    }

    func flush() {}
    func fileMayHaveChanged() {}

    func show(hits: [NoteSearch.Hit], terms: [String], snapshot: FolderSnapshot?) {
        _ = view
        last = (hits, terms, snapshot)
        var page = SearchResultsHTML(terms: terms)
        let body = page.body(hits: hits, snapshot: snapshot)
        targets = page.targets
        pendingBody = body
        rendering = true
        renderPending()
    }

    @objc private func settingsChanged() {
        guard let last else { return }
        show(hits: last.hits, terms: last.terms, snapshot: last.snapshot)
    }

    private func renderPending() {
        guard shellLoaded, let body = pendingBody else { return }
        pendingBody = nil
        let style = Settings.resultsStyle.rawValue
        let script = "render(\(Self.json(style)), \(Self.json(SearchResultsHTML.variables)), \(Self.json(body)))"
        webView.evaluateJavaScript(script) { [weak self] _, error in
            MainActor.assumeIsolated {
                if let error { NSLog("Yomi: rendering results failed: \(error)") }
                self?.rendered()
            }
        }
    }

    private func rendered() {
        guard pendingBody == nil else { renderPending(); return }
        rendering = false
        let callbacks = readyCallbacks
        readyCallbacks = []
        callbacks.forEach { $0() }
    }

    /// Ready once the results are on the page; after a second at most.
    func whenReady(_ ready: @escaping @MainActor () -> Void) {
        guard rendering else { ready(); return }
        readyCallbacks.append(ready)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.readyCallbacks.isEmpty else { return }
                let callbacks = self.readyCallbacks
                self.readyCallbacks = []
                callbacks.forEach { $0() }
            }
        }
    }

    private static func json(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]),
              let string = String(data: data, encoding: .utf8) else { return "null" }
        return string
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        shellLoaded = true
        renderPending()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url, url.scheme == "yomi-result" else {
            // The shell itself (about:blank); nothing else navigates.
            decisionHandler(navigationAction.navigationType == .other ? .allow : .cancel)
            return
        }
        decisionHandler(.cancel)
        let raw = url.absoluteString.dropFirst("yomi-result:".count)
        if let index = Int(raw), index < targets.count {
            onOpen?(targets[index].0, targets[index].1)
        }
    }
}
