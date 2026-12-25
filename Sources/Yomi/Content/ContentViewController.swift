import AppKit
import YomiCore

/// What a tab's content needs from the window around it.
@MainActor
protocol ContentHost: AnyObject {
    /// The sidebar's search, highlighted in every note.
    var searchPattern: SearchPattern { get }
    var neovims: NeovimPool { get }
    /// It's the tab that has keyboard focus, or would.
    func isActive(_ content: ContentViewController) -> Bool
    /// The tab shows something else: another file, Neovim, results, nothing.
    func contentChanged(_ content: ContentViewController)
    /// A note was closed or replaced: a good moment to commit its edits.
    func contentLeftNote(_ content: ContentViewController)
    /// The tab's file is gone from disk.
    func contentFileVanished(_ content: ContentViewController)
    /// A search tab picked a note.
    func content(_ content: ContentViewController, openResult url: URL, line: Int, in destination: PanesController.Destination)
    /// A search tab is for something else now, or closed.
    func contentSearchChanged(_ content: ContentViewController)
    /// The user wants a file back as it was.
    func content(_ content: ContentViewController, restore file: Comparison.File, in repository: GitRepository)
    /// The user followed a link, on `line` of the note if that's known.
    func content(_ content: ContentViewController, open url: URL, at place: NotePlace?, from line: Int?, in destination: PanesController.Destination)
    /// The user wants a diagram in a note on the canvas, counted from 0.
    func content(_ content: ContentViewController, editDiagram index: Int, in note: URL)
    /// The mouse is held down on a link, at a point in the window.
    func content(_ content: ContentViewController, preview url: URL, at place: NotePlace?, near point: NSPoint) -> LinkPreview?
}

/// One tab: shows its file with the controller for that kind of file, or
/// Neovim, or the search results. Controllers are created once and reused,
/// so the markdown editor keeps its per-note undo and scroll state across
/// switches.
///
/// Switching is atomic on screen: every controller's view stays in the
/// tab (hidden when not shown), a file loads into its view while that
/// view is hidden, and the tab swaps views only once it's ready. Until
/// then the previous file stays visible.
@MainActor
final class ContentViewController: NSViewController {
    private let workspace: Workspace
    /// The panes it's in; others once it's moved to another window.
    weak var host: ContentHost?
    /// The controller for the open file. Changes as soon as a file opens,
    /// so saving, titles and search act on the new file straight away.
    private(set) var current: NoteContentController?
    /// The controller on screen; catches up with `current` when it's ready.
    private var displayed: NoteContentController?
    /// Ignores ready calls from loads that were superseded.
    private var displayGeneration = 0
    /// Give the current editor keyboard focus once it's on screen.
    private var focusWhenDisplayed = false

    private lazy var markdown: MarkdownEditorController = {
        let controller = MarkdownEditorController(workspace: workspace)
        controller.model.onOpenLink = { [weak self] link, destination, line in self?.openLink(link, in: destination, from: line) }
        controller.model.opensLink = { [weak self] link in if case .file = self?.goal(of: link) { true } else { false } }
        controller.model.onPreviewLink = { [weak self] link, point in
            guard let self, case .file(let url, let place) = self.goal(of: link) else { return nil }
            return self.host?.content(self, preview: url, at: place, near: point)
        }
        controller.model.onEditDiagram = { [weak self] index in
            if let self, let url = self.fileURL { self.host?.content(self, editDiagram: index, in: url) }
        }
        controller.model.onOpenFile = { [weak self] url in self.map { $0.host?.content($0, open: url, at: nil, from: nil, in: .newTab) } }
        controller.model.onViewImages = { [weak self] files, index in self?.viewImages(files, at: index) }
        return controller
    }()
    private lazy var plainText = PlainTextController(workspace: workspace)
    private lazy var richText = RichTextController(workspace: workspace)
    private lazy var web: WebController = {
        let controller = WebController(workspace: workspace)
        controller.onOpenFile = { [weak self] url, destination in self.map { $0.host?.content($0, open: url, at: nil, from: nil, in: destination) } }
        return controller
    }()
    private lazy var diagram: DiagramController = {
        let controller = DiagramController(workspace: workspace)
        controller.onBlockChange = { [weak self] in self.map { $0.host?.contentChanged($0) } }
        controller.onSaved = { [weak self] url in self?.open(url) }
        return controller
    }()
    private lazy var image = ImageController(workspace: workspace)
    private lazy var pdf = PDFController(workspace: workspace)
    private lazy var quickLook = QuickLookController()
    private(set) lazy var results: SearchResultsController = {
        let controller = SearchResultsController(workspace: workspace)
        controller.onOpen = { [weak self] url, line, destination in
            self.map { $0.host?.content($0, openResult: url, line: line, in: destination) }
        }
        controller.onChange = { [weak self] in self.map { $0.host?.contentSearchChanged($0) } }
        return controller
    }()
    private lazy var comparison: DiffController = {
        let controller = DiffController(workspace: workspace)
        controller.onRestore = { [weak self] file, repository in self.map { $0.host?.content($0, restore: file, in: repository) } }
        return controller
    }()
    /// The search tab whose result this note was opened as.
    private(set) weak var foundBy: SearchResultsController?
    /// The sidebar has searched for something since.
    var prefersSidebarSearch = false
    /// What's highlighted in the note: that search, or the sidebar's.
    private var pattern: SearchPattern {
        if !prefersSidebarSearch, let found = foundBy?.pattern, !found.isEmpty { return found }
        return host?.searchPattern ?? .none
    }

    func updateHighlights() {
        if !isShowingResults { current?.reveal(line: nil, pattern: pattern, scroll: false) }
    }
    /// The Neovim this tab has, from when it's asked for until another view
    /// has replaced it on screen.
    private(set) var neovim: NeovimController?
    /// Called once this tab has given its Neovim back.
    private var onNeovimGone: [@MainActor () -> Void] = []

    private let emptyLabel: NSTextField = {
        let label = NSTextField(labelWithString: "No note selected")
        label.font = .systemFont(ofSize: 15)
        label.textColor = .tertiaryLabelColor
        label.alignment = .center
        return label
    }()

    init(workspace: Workspace, host: ContentHost) {
        self.workspace = workspace
        self.host = host
        super.init(nibName: nil, bundle: nil)
        Self.all.add(self)
        NotificationCenter.default.addObserver(self, selector: #selector(workspaceDidChange),
                                               name: Workspace.didChange, object: workspace)
        NotificationCenter.default.addObserver(self, selector: #selector(documentProblemDidChange(_:)), name: DocumentProblem.didChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = ThemedBackgroundView()
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: root.centerYAnchor),
        ])
        view = root
    }

    // MARK: State

    var isShowingResults: Bool { current is SearchResultsController }
    var isShowingNeovim: Bool { current is NeovimController }
    var isEmpty: Bool { current == nil && missing == nil }
    var imageController: ImageController? { overlay?.image ?? current as? ImageController }

    /// The search, in a search tab.
    var search: SearchResultsController? { current as? SearchResultsController }

    /// The difference between two versions, in a history tab.
    var diff: DiffController? { current as? DiffController }

    /// For a diagram in a note, that note.
    var fileURL: URL? { current?.fileURL }

    /// The diagram of a note that's on the canvas here.
    var noteDiagram: DiagramBlockTracker? { (current as? DiagramController)?.block }

    /// The file, if that's what it shows, not a diagram in it.
    var noteURL: URL? { noteDiagram == nil ? fileURL : nil }

    /// Whether it shows the file itself, not a diagram in it.
    func isShowing(_ url: URL) -> Bool {
        noteDiagram == nil && current?.fileURL?.standardizedFileURL.path == url.standardizedFileURL.path
    }

    /// Draws the border that says typing goes to this pane.
    var showsFocus = false {
        didSet {
            guard showsFocus != oldValue else { return }
            if showsFocus, focusBorder.superview == nil { pin(focusBorder, to: view) }
            focusBorder.isHidden = !showsFocus
        }
    }
    private lazy var focusBorder = FocusBorderView()

    /// Focuses the current editor now if it's on screen, else when it is
    /// (a hidden view can't take focus). Opening anything else cancels it.
    func focusCurrentEditor() {
        // Not the note behind it.
        if let overlay { return overlay.image.focusEditor() }
        if let current, current === displayed {
            current.focusEditor()
        } else {
            focusWhenDisplayed = true
        }
    }

    // MARK: Images over a note

    private var overlay: ImageOverlay?

    /// Shows a note's images over it, starting with one of them.
    func viewImages(_ files: [URL], at index: Int) {
        closeOverlay()
        let overlay = ImageOverlay(files, at: index, workspace: workspace, openInTab: { [weak self] file in
            guard let self else { return }
            self.closeOverlay()
            self.host?.content(self, open: file, at: nil, from: nil, in: .newTab)
        }, close: { [weak self] in
            self?.closeOverlay()
            self?.focusCurrentEditor()
        })
        self.overlay = overlay
        addChild(overlay)
        pin(overlay.view, to: view)
        view.layoutSubtreeIfNeeded()
        overlay.image.focusEditor()
    }

    private func closeOverlay() {
        guard let overlay else { return }
        self.overlay = nil
        // Else the window would have it, and hold what's typed.
        if let responder = view.window?.firstResponder as? NSView, responder.isDescendant(of: overlay.view) { view.window?.makeFirstResponder(nil) }
        overlay.view.removeFromSuperview()
        overlay.removeFromParent()
    }

    // MARK: Saving the layout

    /// What to do once a tab from the last session is first shown: go to
    /// its place, or into Neovim. Not before: it may not be shown at all.
    private var restoring: SavedLayout.Tab?

    /// A tab from the last session, in a notes folder that isn't there now.
    private(set) var missing: SavedLayout.Tab? {
        didSet {
            let name = missing.map { SearchQuery.name(ofNote: $0.searchNote ?? $0.path) }
            emptyLabel.stringValue = name.map { "\u{201C}\($0)\u{201D} is in a folder that isn\u{2019}t available now" } ?? "No note selected"
        }
    }

    /// This tab, to open again later. Nil without a file or a search.
    func saved() -> SavedLayout.Tab? {
        if let missing { return missing }
        // Which one matters only among several.
        func root(_ folder: NotesFolder) -> String? { workspace.folders.count > 1 ? folder.url.path : nil }
        if let search {
            if search.pattern.isEmpty { return nil }
            var query = search.query
            let note = query.note.map { URL(fileURLWithPath: $0) }
            let folder = note.flatMap(workspace.folder(of:))
            if note != nil, folder == nil { return nil }
            query.note = note.flatMap { folder?.relativePath(of: $0) }
            var tab = SavedLayout.Tab(search: query)
            if note != nil { tab.root = folder.flatMap(root) }
            return tab
        }
        guard let url = fileURL, let folder = workspace.folder(of: url), let path = folder.relativePath(of: url), !path.isEmpty else { return nil }
        if let restoring, restoring.path == path, restoring.root == root(folder) { return restoring }
        var tab = SavedLayout.Tab(path: path, isNeovim: isShowingNeovim, place: place)
        tab.root = root(folder)
        if let noteDiagram { tab.diagram = .init(fingerprint: noteDiagram.fingerprint, index: noteDiagram.index) }
        return tab
    }

    /// Where the caret is in Yomi's own editor.
    private var place: SavedLayout.Place? {
        guard !isShowingNeovim, let current else { return nil }
        return (current as? MarkdownEditorController)?.placeLeft ?? SearchHighlight.findTextView(in: current.view).flatMap(SearchHighlight.place(in:))
    }

    private func go(to place: SavedLayout.Place) {
        view.layoutSubtreeIfNeeded()
        current?.placeCaret(TextCaret(line: place.line, byteColumn: place.column), atFraction: place.fraction)
    }

    func restore(_ tab: SavedLayout.Tab) {
        let folder = workspace.folder(of: tab)
        if tab.search == nil || tab.searchNote != nil, folder?.isMissing ?? true {
            missing = tab
            return
        }
        missing = nil
        let root = folder?.url ?? URL(fileURLWithPath: "/")
        if var query = tab.query {
            // As the scanner has it, symlinks resolved.
            query.note = query.note.map { root.appendingPathComponent($0).standardizedFileURL.resolvingSymlinksInPath().path }
            showSearch(query)
            return
        }
        let url = root.appendingPathComponent(tab.path)
        if let saved = tab.diagram,
           let diagram = DiagramBlockTracker(note: workspace.textDocuments.document(for: url).text, fingerprint: saved.fingerprint, index: saved.index) {
            openDiagram(diagram, in: url)
            return
        }
        open(url)
        restoring = tab
    }

    private func finishRestoring() {
        guard let tab = restoring else { return }
        restoring = nil
        guard let url = fileURL, workspace.folder(of: tab)?.relativePath(of: url) == tab.path else { return }
        if tab.isNeovim {
            if !isShowingNeovim { enterNeovim(at: tab.place.map { TextCaret(line: $0.line, byteColumn: $0.column) }, focus: host?.isActive(self) ?? false) }
        } else if let place = tab.place {
            go(to: place)
        }
    }

    // MARK: Opening

    /// Shows a file, in Neovim if that's what the tab is showing. While
    /// searching, terms are highlighted and it scrolls to `line` or the
    /// first match. `search` is the search tab it was picked in, if any, and
    /// `place` is where a link goes.
    func open(_ url: URL, line: Int? = nil, at place: NotePlace? = nil, returningTo spot: SearchHighlight.Spot? = nil,
              from search: SearchResultsController? = nil) {
        closeOverlay()
        foundBy = search
        missing = nil
        prefersSidebarSearch = false
        if isShowingNeovim {
            let text = place == nil || ![.markdown, .plainText].contains(NoteKind(url: url)) ? nil : TextFile.text(of: url)
            editInNeovim(url, line: line ?? text.flatMap { place?.line(in: $0, isMarkdown: NoteKind(url: url) == .markdown) })
            return
        }
        let previous = current?.fileURL
        load(url)
        if previous != nil, previous != current?.fileURL { host?.contentLeftNote(self) }
        let pattern = pattern
        if !pattern.isEmpty || line != nil { current?.reveal(line: line, pattern: pattern, scroll: place == nil && spot == nil) }
        host?.contentChanged(self)
        shownPlace += 1
        if let spot { go(to: spot, in: url) } else if let place { show(place, in: url) }
        if isPreview, place == nil, let line {
            onceShown(url) { textView in
                let text = textView.string as NSString
                SearchHighlight.mark(Lines.range(at: Lines.start(of: line, in: text), in: text), in: textView)
            }
        }
    }

    /// Shows a diagram in a note on the canvas.
    func openDiagram(_ diagram: DiagramBlockTracker, in note: URL) {
        current?.flush()
        foundBy = nil
        missing = nil
        attach(self.diagram)
        self.diagram.load(note, block: diagram)
        show(self.diagram)
        host?.contentChanged(self)
    }

    /// It's in a `LinkPreview`, where what the link goes to stays marked.
    var isPreview = false

    /// How the note is scrolled, and what's selected.
    var spot: SearchHighlight.Spot? {
        isShowingNeovim ? nil : current.flatMap { SearchHighlight.findTextView(in: $0.view) }.flatMap(SearchHighlight.spot(in:))
    }

    /// Back to how it was.
    func go(to spot: SearchHighlight.Spot, in url: URL) {
        shownPlace += 1
        onceShown(url) { SearchHighlight.go(to: spot, in: $0) }
    }

    /// Puts the caret at the start of a line, once the open note is shown.
    func putCaret(atLine line: Int) {
        guard let url = fileURL else { return }
        onceShown(url) { textView in
            textView.setSelectedRange(NSRange(location: Lines.start(of: line, in: textView.string as NSString), length: 0))
        }
    }

    /// Counts the places shown, to stop at a newer one.
    private var shownPlace = 0

    /// Scrolls to where a link goes and marks it for a moment. If it isn't
    /// there any more, the note is just open.
    private func show(_ place: NotePlace, in url: URL) {
        onceShown(url) { [weak self] textView in
            guard let number = self?.shownPlace,
                  let range = place.range(in: textView.string, isMarkdown: NoteKind(url: url) == .markdown) else { return }
            SearchHighlight.scroll(range, in: textView, toFraction: 0.25)
            if self?.isPreview == true { return SearchHighlight.mark(range, in: textView) }
            SearchHighlight.flash(range, in: textView) { [weak self] in
                if self?.shownPlace == number { self?.updateHighlights() }
            }
        }
    }

    /// Does something with the note's text when it's on screen, unless another
    /// place has been asked for by then.
    private func onceShown(_ url: URL, _ body: @escaping @MainActor (NSTextView) -> Void) {
        let number = shownPlace
        guard let current else { return }
        current.whenReady { [weak self, weak current] in
            DispatchQueue.main.async {
                guard let self, let current, self.shownPlace == number, self.current === current, self.isShowing(url), !self.isShowingNeovim,
                      let textView = SearchHighlight.findTextView(in: current.view) else { return }
                current.view.layoutSubtreeIfNeeded()
                body(textView)
            }
        }
    }

    /// The tab a view is in.
    static func holding(_ view: NSView) -> ContentViewController? {
        sequence(first: view as NSResponder, next: \.nextResponder).lazy.compactMap { $0 as? ContentViewController }.first
    }

    /// Whether something is selected that can be linked to.
    var hasPassage: Bool {
        guard !isShowingNeovim, let url = fileURL, NoteKind(url: url).isNote else { return false }
        return (current.flatMap { SearchHighlight.findTextView(in: $0.view) }?.selectedRange().length ?? 0) > 0
    }

    /// What's selected, for a link to it or a quote.
    var passage: Passage? {
        guard !isShowingNeovim, let url = fileURL, let textView = current.flatMap({ SearchHighlight.findTextView(in: $0.view) }) else { return nil }
        return Passage(selectedIn: textView, showing: url)
    }

    private func controller(for url: URL) -> NoteContentController {
        switch NoteKind(url: url) {
        case .markdown: markdown
        case .plainText: plainText
        case .richText: richText
        case .html: web
        case .diagram: diagram
        case .image where ImageController.canShow(url): image
        case .pdf: pdf
        default: quickLook
        }
    }

    /// Shows a file in Yomi's own view for its kind.
    private func load(_ url: URL) {
        let next = controller(for: url)
        // Already showing it (Neovim showing the same file doesn't count).
        if !isShowingNeovim, isShowing(url), next === current { return }
        current?.flush()
        keepDeletedNote()

        // In the tab and laid out at full size before loading, so loading
        // and any jump to a search match happen at the real geometry while
        // the view is still hidden.
        attach(next)
        next.load(url)
        show(next)
    }

    /// Makes this a search tab.
    func showSearch(_ query: SearchQuery) {
        current?.flush()
        foundBy = nil
        missing = nil
        results.search(query)
        show(results)
        host?.contentChanged(self)
    }

    /// Makes this a tab with the differences between versions.
    func showDiff(_ comparison: Comparison) {
        current?.flush()
        foundBy = nil
        missing = nil
        self.comparison.compare(comparison)
        show(self.comparison)
        host?.contentChanged(self)
    }

    /// Shows nothing.
    func clear() {
        current?.flush()
        search?.close()
        missing = nil
        foundBy = nil
        show(nil)
        host?.contentChanged(self)
    }

    private static let all = NSHashTable<ContentViewController>.weakObjects()

    /// This tab is leaving a deleted note with unsaved edits. It can't be
    /// opened again to choose, so nothing is lost, unless another tab asks too.
    private func keepDeletedNote() {
        guard let document = current?.openDocument, document.isDirty, document.problem == .deletedOnDisk,
              !Self.all.allObjects.contains(where: { $0 !== self && !$0.isPreview && $0.current?.openDocument === document }) else { return }
        document.keepEdits()
    }

    /// The tab closed.
    func close() {
        closeOverlay()
        keepDeletedNote()
        displayGeneration += 1
        current = nil
        displayed = nil
        for case let child as NoteContentController in children where !(child is NeovimController) { child.close() }
        if let neovim {
            self.neovim = nil
            host?.neovims.giveBack(neovim)
            neovimGone()
        }
    }

    /// Where a file is after it, or a folder it's in, moved; nil if it wasn't.
    static func moved(_ url: URL, from old: URL, to new: URL) -> URL? {
        let path = url.standardizedFileURL.path, oldPath = old.standardizedFileURL.path
        if path == oldPath { return new }
        guard path.hasPrefix(oldPath + "/") else { return nil }
        return URL(fileURLWithPath: new.standardizedFileURL.path + path.dropFirst(oldPath.count))
    }

    /// The tab's file, or a folder it's in, moved.
    func followMove(from old: URL, to new: URL) {
        func moved(_ url: URL?) -> URL? { url.flatMap { Self.moved($0, from: old, to: new) } }
        if isShowingNeovim {
            if let target = moved(neovim?.fileURL) { editInNeovim(target, line: nil) }
        } else if let search {
            if let target = search.query.note.flatMap({ moved(URL(fileURLWithPath: $0)) }) { search.follow(note: target.standardizedFileURL.resolvingSymlinksInPath().path) }
        } else if noteDiagram != nil {
            // Its note's document has moved. Only Markdown has diagrams in it:
            // as another kind, the note itself is shown.
            if let url = current?.fileURL, NoteKind(url: url) != .markdown { change(to: url) }
        } else if let current {
            // Text notes know: their shared document moved, taking its views
            // along. The others would load again, losing the page and zoom.
            let knows = current is MarkdownEditorController || current is PlainTextController || current is RichTextController || current is DiagramController
            if let target = moved(current.fileURL) ?? (knows ? current.fileURL : nil) {
                if controller(for: target) === current { current.load(target); load(target) } else { change(to: target) }
            }
        }
        host?.contentChanged(self)
    }

    /// The tab's file has a name of another kind now, and with it another view:
    /// one note open in two kinds of them would be two documents, each saving
    /// over the other.
    private func change(to url: URL) {
        let old = current, place = place
        let hadFocus = (view.window?.firstResponder as? NSView).map { responder in old.map { responder.isDescendant(of: $0.view) } ?? false } ?? false
        load(url)
        if let place { go(to: place) }
        if hadFocus { focusCurrentEditor() }
        // They'd keep a document that nothing else uses.
        if old is PlainTextController || old is RichTextController { old?.close() }
    }

    /// Makes `controller` current, then puts it on screen once its file
    /// has loaded. A controller already on screen updates in place.
    private func show(_ controller: NoteContentController?) {
        if current !== controller { keepDeletedNote() }
        current = controller
        closeOverlay()
        focusWhenDisplayed = false
        displayGeneration += 1
        let generation = displayGeneration
        guard let controller else {
            display(nil)
            return
        }
        attach(controller)
        if controller === displayed { return updateNotice() }
        controller.whenReady { [weak self] in
            guard let self, generation == self.displayGeneration else { return }
            self.display(controller)
        }
    }

    /// Adds a controller's view to the tab, hidden, the first time it's used.
    private func attach(_ controller: NoteContentController) {
        guard controller.parent !== self else { return }
        addChild(controller)
        controller.view.isHidden = true
        pin(controller.view, to: view)
        view.layoutSubtreeIfNeeded()
    }

    private func display(_ controller: NoteContentController?) {
        if ProcessInfo.processInfo.environment["YOMI_DEBUG"] != nil {
            NSLog("Yomi: display \(controller.map { String(describing: type(of: $0)) } ?? "nothing") \(controller?.fileURL?.lastPathComponent ?? "")")
        }
        if let outgoing = displayed, outgoing !== controller {
            // Hidden views keep keyboard focus (removing them used to end
            // it), so typing would go to a note that's no longer visible.
            if let window = view.window, let responder = window.firstResponder as? NSView,
               responder.isDescendant(of: outgoing.view) {
                window.makeFirstResponder(nil)
            }
            outgoing.leavesScreen()
            outgoing.view.isHidden = true
            outgoing.visibilityChanged(false)
            if let neovim, outgoing === neovim {
                self.neovim = nil
                host?.neovims.giveBack(neovim)
                neovimGone()
            }
        }
        let appearing = displayed !== controller
        displayed = controller
        controller?.view.isHidden = false
        if appearing { controller?.visibilityChanged(true) }
        if focusWhenDisplayed, let controller, controller === current {
            focusWhenDisplayed = false
            controller.focusEditor()
        }
        emptyLabel.isHidden = controller != nil
        updateNotice()
    }

    // MARK: Problems with the file

    private var notice: DocumentNotice?

    @objc private func documentProblemDidChange(_ notification: Notification) {
        guard let document = current?.openDocument, document === notification.object as AnyObject? else { return }
        updateNotice()
        // The edits to a deleted note were discarded.
        if document.problem == nil, !document.isDirty, !FileManager.default.fileExists(atPath: document.url.path), workspace.isReachable(document.url) {
            host?.contentFileVanished(self)
        }
    }

    /// Says what's wrong with the open note, over it, with what can be done.
    private func updateNotice() {
        let document = displayed === current ? current?.openDocument : nil
        guard document !== notice?.document || document?.problem != notice?.problem else { return }
        notice?.removeFromSuperview()
        notice = nil
        guard let document, let problem = document.problem else { return }
        // Added last, so in front.
        notice = DocumentNotice(document, problem: problem, in: view)
    }

    /// Another tab is selected in its pane, or it's moved.
    func leavesScreen() { displayed?.leavesScreen() }

    /// Its tab was selected, or moved to another pane.
    func returnedToScreen() {
        displayed?.visibilityChanged(true)
        // Once it has its size.
        if restoring != nil { DispatchQueue.main.async { MainActor.assumeIsolated { self.finishRestoring() } } }
    }

    @objc private func workspaceDidChange() {
        for case let markdown as MarkdownEditorController in children { markdown.model.workspaceDidChange() }
        if let missing, let folder = workspace.folder(of: missing), folder.isAvailable {
            if FileManager.default.fileExists(atPath: folder.url.appendingPathComponent(missing.searchNote ?? missing.path).path) {
                restore(missing)
                host?.contentChanged(self)
                returnedToScreen()
            } else {
                host?.contentFileVanished(self)
            }
            return
        }
        // Neovim watches its own buffers.
        if isShowingNeovim { return }
        guard let current, let url = current.fileURL else { return }
        // One that's gone but has unsaved edits stays, and asks about them.
        if FileManager.default.fileExists(atPath: url.path) || current.openDocument?.isDirty == true {
            current.fileMayHaveChanged()
        } else if workspace.folder(of: url)?.isAvailable != false {
            host?.contentFileVanished(self)
        }
    }

    /// A wiki-link id is a path relative to the root, or else the name in
    /// the brackets.
    private enum LinkGoal {
        case file(URL, NotePlace?)
        case web(URL)
        case missing
    }

    private func openLink(_ link: String, in destination: PanesController.Destination, from line: Int?) {
        let line = line ?? PathLinks.takeClickedLine(in: SearchHighlight.findTextView(in: markdown.view))
        switch goal(of: link) {
        case .file(let url, let place): host?.content(self, open: url, at: place, from: line, in: destination)
        case .web(let url): NSWorkspace.shared.open(url)
        case .missing: NSSound.beep()
        case nil: break
        }
    }

    /// Where a link in the note goes, as the engine reports it.
    private func goal(of link: String) -> LinkGoal? {
        if let destination = PathLinks.destination(of: link) { return goal(ofDestination: destination) }
        guard let root = fileURL.flatMap({ workspace.folder(of: $0)?.url }) else { return nil }
        let url = root.appendingPathComponent(link)
        if FileManager.default.fileExists(atPath: url.path), !Workspace.isFolder(url) { return .file(url, nil) }
        if let target = markdown.model.target(ofLink: link) { return .file(target.url, target.place) }
        return URL(string: link).flatMap { $0.scheme == nil ? nil : .web($0) }
    }

    /// The `path` of `[text](path)`, or an address without `https://`.
    private func goal(ofDestination destination: String) -> LinkGoal? {
        let isHere = destination.hasPrefix("#")
        if let url = isHere ? fileURL : markdown.model.target(ofDestination: destination) {
            let fragment = destination.firstIndex(of: "#").map { String(destination[destination.index(after: $0)...]) }
            return .file(url, fragment.flatMap { NotePlace(fragment: $0, isEscaped: true) })
        }
        if MarkdownLink.hasScheme(destination) { return URL(string: destination).map { .web($0) } }
        if "./#".contains(destination.first!) || NoteKind(url: URL(fileURLWithPath: String(destination.prefix { $0 != "#" }))) != .other {
            // A file that isn't there, not a web address.
            return .missing
        }
        return URL(string: "https://" + destination).map { .web($0) }
    }

    // MARK: Neovim

    /// ⌘E: edit the open note in Neovim, or go back to Yomi's own view.
    func toggleNeovim() {
        if isShowingResults || diff != nil { return }
        if isShowingNeovim { leaveNeovim() } else { enterNeovim(at: current?.caret) }
    }

    /// Edits the open note in Neovim, at a line of it if one is given.
    func edit(inNeovimAt line: Int?, focus: Bool) {
        if isShowingResults || diff != nil { return }
        if isShowingNeovim {
            if let url = fileURL { editInNeovim(url, line: line, focus: focus) }
        } else { enterNeovim(at: line == nil ? current?.caret : nil, line: line, focus: focus) }
    }

    private func enterNeovim(at caret: TextCaret?, line: Int? = nil, focus: Bool = true) {
        let url = fileURL
        guard let root = (url.flatMap(workspace.folder(of:)) ?? workspace.folders.first)?.url, let host else { return }
        current?.flush()
        let controller = neovim ?? host.neovims.take()
        neovim = controller
        onNeovimGone = []
        controller.session.onExit = { [weak self] in self?.neovimExited() }
        controller.fileURL = nil
        show(controller)
        if let url {
            editInNeovim(url, line: line, caret: caret, focus: focus)
        } else {
            if !controller.session.isRunning { controller.session.start(in: root, file: nil) }
            controller.focus()
        }
        host.contentChanged(self)
    }

    private func editInNeovim(_ url: URL, line: Int?, caret: TextCaret? = nil, focus: Bool = false) {
        guard let root = (workspace.folder(of: url) ?? workspace.folders.first)?.url, let controller = neovim, let host else { return }
        let previous = controller.fileURL
        controller.fileURL = url
        host.neovims.release(url, for: controller) { [weak self] in
            // Another file, or another view, was asked for in the meantime.
            guard let self, self.neovim === controller, controller.fileURL == url else { return }
            controller.session.edit(NeovimController.editableFile(for: url), in: root, cursor: caret)
            // Only now is there a terminal to focus, if Neovim just started.
            if focus { controller.focus() }
            let pattern = self.pattern
            // With a caret to keep, search terms set Neovim's pattern without jumping.
            if line != nil || !pattern.isEmpty {
                controller.reveal(line: line, pattern: pattern, scroll: caret == nil)
            }
        }
        if previous != nil, previous != url { host.contentLeftNote(self) }
        host.contentChanged(self)
    }

    /// The file that's shown: in Neovim, the one it's on by now. Nothing
    /// happens if that isn't a note.
    func withCurrentFile(_ body: @escaping @MainActor (URL) -> Void) {
        guard isShowingNeovim, let controller = neovim else {
            if let fileURL { body(fileURL) }
            return
        }
        controller.session.currentFile { [weak self] file in
            guard let note = file.map(NeovimController.note(for:)), self?.workspace.contains(note) == true else { return NSSound.beep() }
            body(self?.workspace.entry(for: note)?.url ?? note)
        }
    }

    /// Goes back to Yomi's own view so another tab can have the note in
    /// Neovim. Calls back once this tab has given up its Neovim.
    func giveUpNeovim(then done: @escaping @MainActor () -> Void) {
        guard neovim != nil else { done(); return }
        onNeovimGone.append(done)
        if isShowingNeovim { leaveNeovim() }
    }

    private func neovimGone() {
        let callbacks = onNeovimGone
        onNeovimGone = []
        guard !callbacks.isEmpty else { return }
        // Once the views have finished changing over.
        DispatchQueue.main.async { MainActor.assumeIsolated { callbacks.forEach { $0() } } }
    }

    /// Saves Neovim's buffers, then shows whatever file Neovim was on.
    private func leaveNeovim() {
        guard let controller = neovim else { return }
        // If Neovim had keyboard focus, the editor takes it over, so typing
        // carries on at the same place.
        let terminalHadFocus = (view.window?.firstResponder as? NSView)?.isDescendant(of: controller.view) ?? false
        controller.session.saveAll { [weak self] _ in
            controller.session.currentFile { file in
                guard let self, self.current === controller else { return }
                guard let target = file.map(NeovimController.note(for:)) ?? controller.fileURL, self.workspace.contains(target) else {
                    self.clear()
                    self.host?.contentLeftNote(self)
                    return
                }
                // Same spot as in Neovim: caret on its cursor, line at the
                // same height in the window.
                controller.session.cursor { position in
                    guard self.current === controller else { return }
                    self.showInsteadOfNeovim(target)
                    // Another tab may have the note open, as it was before
                    // Neovim saved just now.
                    self.current?.fileMayHaveChanged()
                    if let position, file != nil {
                        self.current?.placeCaret(position.caret, atFraction: position.fraction)
                    }
                    if terminalHadFocus { self.focusCurrentEditor() }
                    self.host?.contentLeftNote(self)
                }
            }
        }
    }

    private func neovimExited() {
        guard isShowingNeovim else { return }
        if let target = neovim?.fileURL, FileManager.default.fileExists(atPath: target.path) {
            showInsteadOfNeovim(target)
        } else {
            clear()
        }
        host?.contentLeftNote(self)
    }

    /// Shows a file in Yomi's own view (plain `open` would hand it to
    /// Neovim while that's showing).
    private func showInsteadOfNeovim(_ url: URL) {
        // Neovim may spell the path differently (/private/tmp vs /tmp).
        load(workspace.entry(for: url)?.url ?? url)
        let pattern = pattern
        if !pattern.isEmpty { current?.reveal(line: nil, pattern: pattern, scroll: false) }
        host?.contentChanged(self)
    }
}
