import AppKit
import YomiCore

/// File operations the sidebar asks for. The window controller does them,
/// because it also has to save the open note first and follow it if it moves.
@MainActor
protocol FileActions: AnyObject {
    func newNote(in folder: URL?)
    func newFolder(in folder: URL?)
    func rename(_ url: URL)
    func trash(_ urls: [URL])
    func reveal(_ url: URL)
    func transfer(_ urls: [URL], into folder: URL, copy: Bool)
}

/// The sidebar: a list of notes or a folder tree, switched from its header
/// or the View menu. Both show the same selection.
@MainActor
final class SidebarViewController: NSViewController {
    enum Mode: Int { case list, tree }

    let list: NoteListController
    let tree: FolderTreeController
    private let modeControl = NSSegmentedControl()
    private let container = NSView()

    /// The user picked a file.
    var onSelect: ((URL) -> Void)? {
        didSet { list.onSelect = onSelect; tree.onSelect = onSelect }
    }
    weak var actions: FileActions? {
        didSet { list.actions = actions; tree.actions = actions }
    }

    private(set) var mode: Mode = Mode(rawValue: UserDefaults.standard.integer(forKey: "sidebarMode")) ?? .list

    init(workspace: Workspace) {
        list = NoteListController(workspace: workspace)
        tree = FolderTreeController(workspace: workspace)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView()

        modeControl.segmentStyle = .automatic
        modeControl.trackingMode = .selectOne
        modeControl.segmentCount = 2
        modeControl.setImage(NSImage(systemSymbolName: "list.bullet", accessibilityDescription: "Notes"), forSegment: 0)
        modeControl.setImage(NSImage(systemSymbolName: "folder", accessibilityDescription: "Folders"), forSegment: 1)
        modeControl.setToolTip("Show notes as a list", forSegment: 0)
        modeControl.setToolTip("Show folders", forSegment: 1)
        modeControl.target = self
        modeControl.action = #selector(modeControlChanged)
        modeControl.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(modeControl)

        container.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(container)
        NSLayoutConstraint.activate([
            modeControl.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 8),
            modeControl.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            container.topAnchor.constraint(equalTo: modeControl.bottomAnchor, constant: 8),
            container.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        addChild(list)
        addChild(tree)
        show(mode)
    }

    func show(_ newMode: Mode, remember: Bool = true) {
        mode = newMode
        if remember { UserDefaults.standard.set(newMode.rawValue, forKey: "sidebarMode") }
        modeControl.selectedSegment = newMode.rawValue
        let (visible, hidden): (NSViewController, NSViewController) = newMode == .list ? (list, tree) : (tree, list)
        hidden.view.removeFromSuperview()
        if visible.view.superview == nil { pin(visible.view, to: container) }
        view.window?.makeFirstResponder(newMode == .list ? list.tableView : tree.outlineView)
    }

    @objc private func modeControlChanged() {
        show(Mode(rawValue: modeControl.selectedSegment) ?? .list)
    }

    /// Selection follows the open file in both modes.
    func select(_ url: URL?) {
        list.select(url)
        tree.select(url)
    }

    /// Where a new note or folder goes: the folder selected in the tree, or
    /// the selected file's folder; nil means the root.
    var folderForNewItems: URL? {
        mode == .tree ? tree.selectedFolder : nil
    }
}
