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
    let searchField = NSSearchField()
    /// Git status at the foot of the sidebar; hidden outside a repository.
    let statusButton = NSButton(title: "", target: nil, action: nil)
    private let workspace: Workspace
    private var searchTask: Task<Void, Never>?

    /// Current search; empty when not searching.
    private(set) var terms: [String] = []
    private(set) var hits: [NoteSearch.Hit] = []
    /// After every search (and when it's cleared, with empty terms).
    var onSearch: (([String], [NoteSearch.Hit]) -> Void)?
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
        searchField.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(searchField)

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
            searchField.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 6),
            searchField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            container.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 6),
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
        view.window?.makeFirstResponder(newMode == .list ? list.tableView : tree.outlineView)
    }

    @objc private func modeControlChanged() {
        show(Mode(rawValue: modeControl.selectedSegment) ?? .list)
    }

    func reload() {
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

    func setSearch(_ text: String) {
        _ = view
        searchField.stringValue = text
        searchChanged()
    }

    @objc private func searchChanged() {
        runSearch(NoteSearch.terms(searchField.stringValue))
    }

    @objc private func workspaceDidChange() {
        if !terms.isEmpty { runSearch(terms) }
    }

    /// Searches off the main thread; a newer search cancels an older one.
    private func runSearch(_ newTerms: [String]) {
        searchTask?.cancel()
        guard !newTerms.isEmpty, let snapshot = workspace.snapshot else {
            let wasSearching = !terms.isEmpty
            terms = []
            hits = []
            list.applySearch(nil, terms: [])
            tree.applySearch(nil, terms: [])
            if wasSearching { onSearch?([], []) }
            return
        }
        let entries = snapshot.entries.sorted { $0.modified > $1.modified }
        // Detached so cancelling it stops the search loop itself.
        searchTask = Task.detached(priority: .userInitiated) { [weak self] in
            let found = NoteSearch.search(newTerms, entries: entries, texts: snapshot.texts)
            guard !Task.isCancelled else { return }
            await self?.finishSearch(newTerms, found)
        }
    }

    private func finishSearch(_ newTerms: [String], _ found: [NoteSearch.Hit]) {
        // A newer search, or a clear, may have started since.
        guard newTerms == NoteSearch.terms(searchField.stringValue) else { return }
        terms = newTerms
        hits = found
        list.applySearch(found, terms: newTerms)
        tree.applySearch(Set(found.map(\.relativePath)), terms: newTerms)
        onSearch?(newTerms, found)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            if mode == .list { list.focusFirstRow() } else { tree.focusFirstFile() }
            return true
        case #selector(NSResponder.insertNewline(_:)):
            if !terms.isEmpty { onShowAllResults?() }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            setSearch("")
            return false
        default:
            return false
        }
    }

    /// Where a new note or folder goes: the folder selected in the tree, or
    /// the selected file's folder; nil means the root.
    var folderForNewItems: URL? {
        mode == .tree ? tree.selectedFolder : nil
    }
}
