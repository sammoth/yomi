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
    var onOpen: ((URL, Int, PanesController.Destination) -> Void)?
    /// The tab its results open in, one after another.
    weak var noteTab: ContentViewController?
    /// The search is for something else.
    var onChange: (() -> Void)?

    private let workspace: Workspace
    private let runner = SearchRunner()
    private let searchField = SearchField()
    /// Says which note or folder a search is limited to; pressing it lifts that.
    private let noteButton = NSButton(title: "", target: nil, action: nil)
    private var webView: LinkWebView!
    private(set) var targets: [(URL, Int)] = []
    /// The results on the page or on their way, to draw again when settings
    /// change.
    private var last: (found: SearchRunner.Found, query: SearchQuery, pattern: SearchPattern, snapshot: LibrarySnapshot)?
    private var shellLoaded = false
    private var recovery = PageRecovery()
    /// Rendered but not yet on the page (the shell is still loading).
    private var pendingBody: String?
    /// What's on the page.
    private var renderedPage: [String]?
    /// Go back to the top: it's another search, not the same one again.
    private var startsAtTop = true
    private var rendering = false
    private var searching = false
    /// Return was pressed before the results were up, with ⌘ or not.
    private var opensNewTab: Bool?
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
        config.setURLSchemeHandler(Thumbnails(workspace: workspace), forURLScheme: Thumbnails.scheme)
        webView = LinkWebView(frame: .zero, configuration: config)
        webView.isOwnPage = true
        webView.onOpenLink = { [weak self] in self?.open($0, in: $1) }
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        webView.loadHTMLString(SearchResultsHTML.shell, baseURL: nil)

        searchField.sendsSearchStringImmediately = true
        searchField.target = self
        searchField.action = #selector(fieldChanged)
        searchField.delegate = self
        searchField.onModeChange = { [weak self] in self?.fieldChanged() }
        searchField.onCommandReturn = { [weak self] in self?.openSelected(inNewTab: true) }
        noteButton.bezelStyle = .accessoryBar
        noteButton.controlSize = .small
        noteButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 8, weight: .bold))
        noteButton.imagePosition = .imageTrailing
        noteButton.imageHugsTitle = true
        noteButton.lineBreakMode = .byTruncatingMiddle
        noteButton.toolTip = "Search all notes instead"
        noteButton.refusesFirstResponder = true
        noteButton.target = self
        noteButton.action = #selector(searchEverywhere)
        noteButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        noteButton.setContentHuggingPriority(.required, for: .horizontal)
        searchField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true
        let bar = NSStackView(views: [searchField, noteButton])
        bar.spacing = 8
        updateNote()
        let root = NSView()
        for view in [bar, webView!] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            webView.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 2),
            webView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: Settings.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(workspaceDidChange), name: Workspace.didChange, object: workspace)
    }

    // MARK: Searching

    /// For a tab or window: what's searched for, and where.
    var searchTitle: String {
        let what = pattern.isEmpty ? "Search" : query.text
        return scope.map { "\(what) in \($0)" } ?? what
    }

    /// The name of the note or notes folder it's limited to.
    private var scope: String? {
        query.note.map(SearchQuery.name(ofNote:))
            ?? query.folder.map { workspace.folder(at: $0)?.name ?? URL(fileURLWithPath: $0).lastPathComponent }
    }

    /// What's in the search field, and the note or folder it's limited to.
    private(set) var query = SearchQuery("")
    private(set) var pattern = SearchPattern.none

    func search(_ query: SearchQuery) {
        _ = view
        if searchField.stringValue != query.text { searchField.stringValue = query.text }
        searchField.mode = query.mode
        guard query != self.query else { return }
        let (old, oldPattern) = (self.query, pattern)
        self.query = query
        pattern = query.pattern
        let isElsewhere = query.note != old.note || query.folder != old.folder
        if isElsewhere { updateNote() }
        if pattern != oldPattern || isElsewhere {
            startsAtTop = true
            opensNewTab = nil
            run()
        }
        onChange?()
    }

    @objc private func fieldChanged() { search(.init(searchField.stringValue, mode: searchField.mode, note: query.note, folder: query.folder)) }

    @objc private func searchEverywhere() {
        search(.init(query.text, mode: query.mode))
        focusEditor()
    }

    /// The note it's limited to was moved or renamed.
    func follow(note: String) {
        query.note = note
        updateNote()
        run()
        onChange?()
    }

    private func updateNote() {
        noteButton.isHidden = scope == nil
        noteButton.title = scope.map { "In \($0)" } ?? ""
        searchField.placeholderString = query.note != nil ? "Search this note" : query.folder != nil ? "Search this folder" : "Search all notes"
    }

    private func run() {
        isStale = false
        guard !pattern.isEmpty, let snapshot = workspace.snapshot else {
            // Without a snapshot, the folder is still being read.
            runner.cancel()
            last = nil
            targets = []
            put("")
            return
        }
        rendering = true
        searching = true
        let (query, pattern) = (query, pattern)
        runner.run(pattern, note: query.note, folder: query.folder, in: snapshot, findsUses: true) { [weak self] found in
            self?.show(found, query: query, pattern: pattern, snapshot: snapshot)
        }
    }

    @objc private func workspaceDidChange() {
        if view.window == nil || view.isHiddenOrHasHiddenAncestor { isStale = true } else { run() }
    }

    func visibilityChanged(_ visible: Bool) {
        if visible, isStale { run() }
    }

    /// The arrows go through the matches and Return opens one, with the
    /// keyboard still in the field. Escape mustn't clear a search that's
    /// meant to stay.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(moveDown(_:)): move(1)
        case #selector(moveUp(_:)): move(-1)
        case #selector(scrollPageDown(_:)), #selector(pageDown(_:)): move(10)
        case #selector(scrollPageUp(_:)), #selector(pageUp(_:)): move(-10)
        case #selector(insertNewline(_:)): openSelected(inNewTab: false)
        case #selector(cancelOperation(_:)): break
        default: return false
        }
        return true
    }

    private func move(_ by: Int) {
        webView.evaluateJavaScript("move(\(by))") { _, _ in }
    }

    /// Opens the selected match, once the results are up.
    private func openSelected(inNewTab: Bool) {
        guard !rendering else { opensNewTab = inNewTab; return }
        opensNewTab = nil
        webView.evaluateJavaScript("selected()") { [weak self] index, _ in
            MainActor.assumeIsolated {
                guard let self, let index = index as? Int, self.targets.indices.contains(index) else { return }
                self.onOpen?(self.targets[index].0, self.targets[index].1, inNewTab ? .newTab : .currentTab)
            }
        }
    }

    /// ⌘F.
    @objc func performFindPanelAction(_ sender: Any?) { focusEditor() }

    func focusEditor() { view.window?.makeFirstResponder(searchField) }

    func flush() {}
    func fileMayHaveChanged() {}

    func close() {
        search(.init(""))
        runner.cancel()
    }

    // MARK: Showing

    private func show(_ found: SearchRunner.Found, query: SearchQuery, pattern: SearchPattern, snapshot: LibrarySnapshot) {
        last = (found, query, pattern, snapshot)
        var page = SearchResultsHTML(query: query, pattern: pattern)
        let body = page.body(hits: found.hits, uses: found.uses, snapshot: snapshot)
        targets = page.targets
        put(body)
    }

    private func put(_ body: String) {
        searching = false
        pendingBody = body
        rendering = true
        renderPending()
    }

    @objc private func settingsChanged() {
        if let last { show(last.found, query: last.query, pattern: last.pattern, snapshot: last.snapshot) }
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
        // Those were the results before.
        if searching { return }
        rendering = false
        if let inNewTab = opensNewTab { openSelected(inNewTab: inNewTab) }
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

    static func json(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]),
              let string = String(data: data, encoding: .utf8) else { return "null" }
        return string
    }

    // MARK: WKNavigationDelegate

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        shellLoaded = false
        renderedPage = nil
        webView.loadHTMLString(SearchResultsHTML.shell, baseURL: nil)
        // New ones on their way will be put there by themselves.
        if recovery.mayShowAgain(), !searching, pendingBody == nil { settingsChanged() }
    }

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
        open(url, in: self.webView.destination(of: navigationAction))
    }

    private func open(_ link: URL, in destination: PanesController.Destination) {
        guard link.scheme == "yomi-result", let index = Int(link.absoluteString.dropFirst("yomi-result:".count)), targets.indices.contains(index) else { return }
        onOpen?(targets[index].0, targets[index].1, destination)
    }
}
