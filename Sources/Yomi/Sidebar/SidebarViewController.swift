import AppKit
import YomiCore

/// File operations the sidebar asks for. The window controller does them,
/// because it also has to save the open note first and follow it if it moves.
@MainActor
protocol FileActions: AnyObject {
    func newNote(in folder: URL?, kind: Workspace.NewNoteKind)
    func newFolder(in folder: URL?)
    func rename(_ url: URL)
    func trash(_ urls: [URL])
    func reveal(_ url: URL)
    func openInNewTab(_ url: URL)
    func openInNewWindow(_ url: URL)
    func openToTheRight(_ url: URL)
    /// Keyboard focus to the open note.
    func focusNote()
    func transfer(_ urls: [URL], into folder: URL, copy: Bool)
    /// Dropped from elsewhere on no folder in particular: folders open as
    /// notes folders and files are copied in.
    func takeDropped(_ urls: [URL])
    func removeNotesFolder(_ folder: NotesFolder)
}

/// The sidebar: a list of notes or a folder tree, switched from its header
/// or the View menu. Both show the same selection.
@MainActor
final class SidebarViewController: NSViewController, NSSearchFieldDelegate {
    enum Mode: Int { case list, tree }

    let list: NoteListController
    let tree: FolderTreeController
    /// Notes list / folder tree switch; the window puts it in the toolbar.
    let modeControl = NSSegmentedControl()
    private let container = NSView()
    let searchField = SearchField()
    /// Under the search field: what's wrong with a regular expression.
    private let problemLabel = NSTextField(labelWithString: "")
    private let strip = FolderStrip()
    /// Git status at the foot of the sidebar; hidden outside a repository.
    let statusButton = NSButton(title: "", target: nil, action: nil)
    private let workspace: Workspace
    private let runner = SearchRunner()

    /// Current search; empty when not searching. A regular expression that's
    /// no good yet leaves the one before.
    private(set) var pattern = SearchPattern.none
    /// What's in the search field.
    var query: SearchQuery {
        .init(searchField.stringValue.trimmingCharacters(in: searchField.mode == .regex ? [] : .whitespaces), mode: searchField.mode,
              folder: listedFolder?.url.path)
    }
    /// After every search (and when it's cleared, with an empty one).
    var onSearch: ((SearchPattern) -> Void)?
    /// Return in the search field.
    var onShowAllResults: (() -> Void)?

    /// The user picked a file.
    var onSelect: ((URL) -> Void)? {
        didSet { list.onSelect = onSelect; tree.onSelect = onSelect }
    }
    weak var actions: FileActions? {
        didSet { list.actions = actions; tree.actions = actions }
    }

    private(set) var mode: Mode = Mode(rawValue: UserDefaults.standard.integer(forKey: "sidebarMode")) ?? .list

    init(workspace: Workspace) {
        self.workspace = workspace
        list = NoteListController(workspace: workspace)
        tree = FolderTreeController(workspace: workspace)
        super.init(nibName: nil, bundle: nil)
        strip.onPick = { [weak self] in self?.limit(to: $0?.url.path) }
        strip.menuForFolder = { [weak self] folder in
            let menu = NSMenu()
            if let self { menu.addItems(for: folder, in: self.workspace, actions: self.actions) }
            return menu
        }
        NotificationCenter.default.addObserver(self, selector: #selector(workspaceDidChange),
                                               name: Workspace.didChange, object: workspace)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = ThemedBackgroundView()

        // Shown in the window's toolbar, not in the sidebar itself.
        modeControl.segmentStyle = .automatic
        modeControl.trackingMode = .selectOne
        modeControl.segmentCount = 2
        modeControl.setImage(NSImage(systemSymbolName: "list.bullet", accessibilityDescription: "Notes"), forSegment: 0)
        modeControl.setImage(NSImage(systemSymbolName: "folder", accessibilityDescription: "Folders"), forSegment: 1)
        modeControl.setToolTip("Show notes as a list", forSegment: 0)
        modeControl.setToolTip("Show folders", forSegment: 1)
        modeControl.target = self
        modeControl.action = #selector(modeControlChanged)

        searchField.placeholderString = "Search"
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.target = self
        searchField.action = #selector(searchChanged)
        searchField.delegate = self
        searchField.onModeChange = { [weak self] in self?.searchChanged() }
        problemLabel.font = .systemFont(ofSize: 11)
        problemLabel.textColor = .secondaryLabelColor
        problemLabel.lineBreakMode = .byTruncatingTail
        problemLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        problemLabel.isHidden = true
        // Gives the label's room back while it's hidden.
        let search = NSStackView(views: [searchField, problemLabel, strip])
        search.orientation = .vertical
        search.alignment = .leading
        search.spacing = 4
        search.setCustomSpacing(7, after: searchField)
        search.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(search)

        container.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(container)

        statusButton.isBordered = false
        statusButton.font = .systemFont(ofSize: 11)
        statusButton.contentTintColor = .secondaryLabelColor
        statusButton.alignment = .left
        statusButton.lineBreakMode = .byTruncatingTail
        statusButton.isHidden = true
        statusButton.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(statusButton)
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 6),
            search.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            search.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            searchField.widthAnchor.constraint(equalTo: search.widthAnchor),
            strip.widthAnchor.constraint(equalTo: search.widthAnchor),
            container.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 6),
            container.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: statusButton.topAnchor, constant: -4),
            statusButton.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            statusButton.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -12),
            statusButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),
        ])
        view = root
        addChild(list)
        addChild(tree)
        show(mode)
    }

    func show(_ newMode: Mode, remember: Bool = true) {
        mode = newMode
        // Snapshots mustn't change the real app's setting.
        if remember, ProcessInfo.processInfo.environment["YOMI_SNAPSHOT"] == nil { UserDefaults.standard.set(newMode.rawValue, forKey: "sidebarMode") }
        modeControl.selectedSegment = newMode.rawValue
        let (visible, hidden): (NSViewController, NSViewController) = newMode == .list ? (list, tree) : (tree, list)
        hidden.view.removeFromSuperview()
        if visible.view.superview == nil { pin(visible.view, to: container) }
        updateLimit()
        view.window?.makeFirstResponder(newMode == .list ? list.tableView : tree.outlineView)
    }

    @objc private func modeControlChanged() {
        show(Mode(rawValue: modeControl.selectedSegment) ?? .list)
    }

    func reload() {
        updateLimit()
        list.reload()
        tree.reload()
    }

    /// Selection follows the open file in both modes.
    func select(_ url: URL?) {
        list.select(url)
        tree.select(url)
    }

    /// Shows git status at the foot of the sidebar (nil hides it).
    func setStatus(_ text: String?, detail: String?, isError: Bool) {
        _ = view
        statusButton.isHidden = text == nil
        let symbol = isError ? "exclamationmark.triangle" : "arrow.triangle.branch"
        statusButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        statusButton.imagePosition = .imageLeading
        statusButton.contentTintColor = isError ? .systemOrange : .secondaryLabelColor
        statusButton.attributedTitle = NSAttributedString(string: text ?? "", attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: isError ? NSColor.systemOrange : NSColor.secondaryLabelColor])
        statusButton.toolTip = detail
    }

    // MARK: One folder's notes

    /// The notes folder the list was limited to, by its path. Folders view
    /// has them all, and leaves it for when the list is back.
    private(set) var limit: String?

    /// The one it's limited to now.
    var listedFolder: NotesFolder? { mode == .list && workspace.folders.count > 1 ? workspace.folder(at: limit) : nil }

    /// Lists only the notes in one notes folder, or all of them; searching
    /// and Go to Note do the same.
    func limit(to path: String?) {
        guard path != limit else { return }
        limit = path
        updateLimit()
        limitChanged?()
    }

    var limitChanged: (() -> Void)?

    private func updateLimit() {
        if limit != nil, !workspace.folders.isEmpty, workspace.folder(at: limit) == nil { limit = nil }
        strip.isHidden = mode != .list || workspace.folders.count < 2
        strip.show(workspace.folders, selected: listedFolder)
        searchField.placeholderString = listedFolder.map { "Search \($0.name)" } ?? "Search"
        let folder = listedFolder?.url.path
        guard folder != list.folder else { return }
        list.folder = folder
        if !pattern.isEmpty { search() }
    }

    private var notesView: NSView { mode == .list ? list.tableView : tree.outlineView }

    /// The list or tree, or the search field, has keyboard focus.
    var hasKeyboardFocus: Bool {
        guard let responder = view.window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: view)
    }

    func focusNotes() { view.window?.makeFirstResponder(notesView) }

    // MARK: Search

    func focusSearch() {
        view.window?.makeFirstResponder(searchField)
        searchField.currentEditor()?.selectAll(nil)
    }

    /// ⌘F while the sidebar has focus searches notes.
    @objc func performFindPanelAction(_ sender: Any?) { focusSearch() }

    func setSearch(_ text: String, mode: SearchQuery.Mode? = nil) {
        _ = view
        if let mode { searchField.mode = mode }
        searchField.stringValue = text
        searchChanged()
    }

    @objc private func searchChanged() {
        runSearch(query.pattern)
    }

    @objc private func workspaceDidChange() {
        updateLimit()
        if !pattern.isEmpty { search() }
    }

    /// Again, after a change to what's searched.
    private func search() {
        let typed = query.pattern
        runSearch(typed.problem == nil ? typed : pattern)
        show(typed.problem)
    }

    private func runSearch(_ new: SearchPattern) {
        show(new.problem)
        guard !new.isEmpty, let snapshot = workspace.snapshot else {
            runner.cancel()
            let wasSearching = !pattern.isEmpty
            pattern = .none
            list.applySearch(nil, pattern: .none)
            tree.applySearch(nil, pattern: .none)
            if wasSearching { onSearch?(.none) }
            return
        }
        guard new.problem == nil else { runner.cancel(); return }
        runner.run(new, folder: listedFolder?.url.path, in: snapshot) { [weak self] found in
            guard let self else { return }
            show(new.problem)
            guard new.problem == nil else { return }
            pattern = new
            list.applySearch(found, pattern: new)
            tree.applySearch(Set(found.map(\.id)), pattern: new)
            onSearch?(new)
        }
    }

    private func show(_ problem: SearchPattern.Problem?) {
        problemLabel.stringValue = problem?.message ?? ""
        problemLabel.isHidden = problem == nil
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            if mode == .list { list.focusFirstRow() } else { tree.focusFirstFile() }
            return true
        case #selector(NSResponder.insertNewline(_:)):
            if !query.pattern.isEmpty { onShowAllResults?() }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            setSearch("")
            return false
        default:
            return false
        }
    }

    /// Where a new note or folder goes: the folder selected in the tree, or
    /// the selected file's folder; nil means the active note's notes folder.
    var folderForNewItems: URL? {
        mode == .tree ? tree.selectedFolder : nil
    }
}
