import AppKit
import WebKit
import YomiCore

/// A search in a tab: its own search field, and every match, note by note
/// (`SearchResultsHTML`), in a web view. The results keep up with the notes.
/// Clicking a header opens the note; clicking a line opens it there.
@MainActor
final class SearchResultsController: NSViewController, NoteContentController, WKNavigationDelegate, NSSearchFieldDelegate {
    var fileURL: URL? { nil }
    /// Open a note at a zero-based line, in a new tab if asked (⌘-click).
    var onOpen: ((URL, Int, Bool) -> Void)?
    /// The tab its results open in, one after another.
    weak var noteTab: ContentViewController?
    /// The search is for something else.
    var onChange: (() -> Void)?

    private let workspace: Workspace
    private let runner = SearchRunner()
    private let searchField = NSSearchField()
    private var webView: WKWebView!
    private(set) var targets: [(URL, Int)] = []
    /// The results on the page or on their way, to draw again when settings
    /// change.
    private var last: (hits: [NoteSearch.Hit], terms: [String], snapshot: FolderSnapshot)?
    private var shellLoaded = false
    /// Rendered but not yet on the page (the shell is still loading).
    private var pendingBody: String?
    /// What's on the page.
    private var renderedPage: [String]?
    /// Go back to the top: it's another search, not the same one again.
    private var startsAtTop = true
    private var rendering = false
    /// The notes changed while the tab was out of sight.
    private var isStale = false
    private var readyCallbacks: [@MainActor () -> Void] = []

    init(workspace: Workspace) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        webView.loadHTMLString(SearchResultsHTML.shell, baseURL: nil)

        searchField.placeholderString = "Search all notes"
        searchField.sendsSearchStringImmediately = true
        searchField.target = self
        searchField.action = #selector(fieldChanged)
        searchField.delegate = self
        let root = NSView()
        for view in [searchField, webView!] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            searchField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            searchField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            webView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 2),
            webView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: Settings.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(workspaceDidChange), name: Workspace.didChange, object: workspace)
    }

    // MARK: Searching

    /// What's in the search field.
    private(set) var query = ""
    var terms: [String] { NoteSearch.terms(query) }

    func search(_ query: String) {
        _ = view
        if searchField.stringValue != query { searchField.stringValue = query }
        guard query != self.query else { return }
        let old = terms
        self.query = query
        if terms != old {
            startsAtTop = true
            run()
        }
        onChange?()
    }

    @objc private func fieldChanged() { search(searchField.stringValue) }

    private func run() {
        isStale = false
        guard !terms.isEmpty, let snapshot = workspace.snapshot else {
            // Without a snapshot, the folder is still being read.
            runner.cancel()
            last = nil
            targets = []
            put("")
            return
        }
        rendering = true
        let terms = terms
        runner.run(terms, in: snapshot) { [weak self] hits in self?.show(hits, terms: terms, snapshot: snapshot) }
    }

    @objc private func workspaceDidChange() {
        if view.window == nil || view.isHiddenOrHasHiddenAncestor { isStale = true } else { run() }
    }

    func visibilityChanged(_ visible: Bool) {
        if visible, isStale { run() }
    }

    /// Return: the results are up already, so nothing more. Escape mustn't
    /// clear a search that's meant to stay.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        selector == #selector(NSResponder.cancelOperation(_:)) || selector == #selector(NSResponder.insertNewline(_:))
    }

    /// ⌘F.
    @objc func performFindPanelAction(_ sender: Any?) { focusEditor() }

    func focusEditor() { view.window?.makeFirstResponder(searchField) }

    func flush() {}
    func fileMayHaveChanged() {}

    func close() {
        search("")
        runner.cancel()
    }

    // MARK: Showing

    private func show(_ hits: [NoteSearch.Hit], terms: [String], snapshot: FolderSnapshot) {
        last = (hits, terms, snapshot)
        var page = SearchResultsHTML(terms: terms)
        let body = page.body(hits: hits, snapshot: snapshot)
        targets = page.targets
        put(body)
    }

    private func put(_ body: String) {
        pendingBody = body
        rendering = true
        renderPending()
    }

    @objc private func settingsChanged() {
        if let last { show(last.hits, terms: last.terms, snapshot: last.snapshot) }
    }

    private func renderPending() {
        guard shellLoaded, let body = pendingBody else { return }
        pendingBody = nil
        let style = Settings.resultsStyle.rawValue
        // Most changes to the notes don't change the results.
        let variables = SearchResultsHTML.variables
        let page = [style, body] + variables.sorted { $0.key < $1.key }.map(\.value)
        guard page != renderedPage else { rendered(); return }
        renderedPage = page
        let script = "render(\(Self.json(style)), \(Self.json(variables)), \(Self.json(body)), \(startsAtTop))"
        startsAtTop = false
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
            onOpen?(targets[index].0, targets[index].1, navigationAction.modifierFlags.contains(.command))
        }
    }
}
