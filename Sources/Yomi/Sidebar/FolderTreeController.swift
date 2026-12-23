import AppKit
import YomiCore

/// One row of the tree. Nodes are reused across rescans (looked up by
/// path), so the outline view keeps folders expanded and rows selected.
final class TreeNode: NSObject {
    let relativePath: String
    let url: URL
    let isFolder: Bool
    var kind: NoteKind?
    var children: [TreeNode] = []

    init(relativePath: String, url: URL, isFolder: Bool) {
        self.relativePath = relativePath
        self.url = url
        self.isFolder = isFolder
    }

    var name: String { (relativePath as NSString).lastPathComponent }

    /// Markdown notes drop their extension, like titles; other files keep it.
    var displayName: String {
        kind == .markdown ? (name as NSString).deletingPathExtension : name
    }

    override func isEqual(_ object: Any?) -> Bool {
        (object as? TreeNode)?.relativePath == relativePath
    }

    override var hash: Int { relativePath.hashValue }
}

/// Folders first, then files, each sorted the way Finder sorts names.
@MainActor
final class FolderTreeController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    private let workspace: Workspace
    private var nodes: [String: TreeNode] = [:]
    private var rootChildren: [TreeNode] = []
    private(set) var outlineView: SidebarOutlineView!
    var onSelect: ((URL) -> Void)?
    weak var actions: FileActions?
    private var selectedURL: URL?
    private var isSelectingProgrammatically = false
    /// While searching: the matching files; folders show if they hold one.
    private var searchPaths: Set<String>?
    private var pattern = SearchPattern.none
    /// Folders that were open before the search expanded everything.
    private var expandedBeforeSearch: [String]?

    init(workspace: Workspace) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(workspaceDidChange),
                                               name: Workspace.didChange, object: workspace)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        outlineView = SidebarOutlineView()
        // Dense list styling, as in Finder's list view (and Rumi's playlist
        // browser): 20pt rows, small icons, flat rectangular selection.
        outlineView.style = .plain
        outlineView.backgroundColor = Theme.background
        outlineView.gridStyleMask = []
        outlineView.headerView = nil
        outlineView.rowSizeStyle = .custom
        outlineView.rowHeight = 20
        outlineView.intercellSpacing = NSSize(width: 3, height: 0)
        outlineView.floatsGroupRows = false
        outlineView.indentationPerLevel = 14
        outlineView.allowsMultipleSelection = true
        let column = NSTableColumn(identifier: .init("name"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outlineView.dataSource = self
        outlineView.delegate = self
        // After the data source: restoring expanded folders asks it for items.
        // Off-screen snapshots mustn't overwrite the real app's saved state.
        outlineView.autosaveExpandedItems = ProcessInfo.processInfo.environment["YOMI_SNAPSHOT"] == nil
        outlineView.autosaveName = "YomiTree"
        outlineView.registerForDraggedTypes([.fileURL])
        outlineView.setDraggingSourceOperationMask(.move, forLocal: true)
        outlineView.setDraggingSourceOperationMask(.copy, forLocal: false)
        outlineView.target = self
        outlineView.doubleAction = #selector(doubleClicked)
        outlineView.onTrash = { [weak self] in
            guard let self else { return }
            let urls = self.outlineView.selectedRowIndexes.compactMap { (self.outlineView.item(atRow: $0) as? TreeNode)?.url }
            if !urls.isEmpty { self.actions?.trash(urls) }
        }
        // Opens or closes a folder; a file is already open, so goes to it.
        outlineView.onReturn = { [weak self] in
            guard let self, let node = self.outlineView.item(atRow: self.outlineView.selectedRow) as? TreeNode else { return }
            guard node.isFolder else {
                self.onSelect?(node.url)
                self.actions?.focusNote()
                return
            }
            if self.outlineView.isItemExpanded(node) { self.outlineView.collapseItem(node) } else { self.outlineView.expandItem(node) }
        }

        let menu = NSMenu()
        menu.delegate = self
        outlineView.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = outlineView
        scroll.hasVerticalScroller = true
        // Overlay scrollers, so rows run the sidebar's full width.
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        view = scroll
    }

    // MARK: Building the tree

    @objc private func workspaceDidChange() { reload() }

    func reload() {
        _ = view
        guard let snapshot = workspace.snapshot else {
            rootChildren = []
            outlineView.reloadData()
            return
        }
        let root = snapshot.root
        var fresh: [String: TreeNode] = [:]
        func node(_ path: String, isFolder: Bool) -> TreeNode {
            let existing = nodes[path]
            let n = (existing?.isFolder == isFolder ? existing : nil)
                ?? TreeNode(relativePath: path, url: root.appendingPathComponent(path, isDirectory: isFolder), isFolder: isFolder)
            n.children = []
            fresh[path] = n
            return n
        }
        for folder in snapshot.folders { _ = node(folder, isFolder: true) }
        for entry in snapshot.entries { node(entry.relativePath, isFolder: false).kind = entry.kind }

        var top: [TreeNode] = []
        for (path, n) in fresh {
            let parent = (path as NSString).deletingLastPathComponent
            if parent.isEmpty { top.append(n) } else { fresh[parent]?.children.append(n) }
        }
        func sort(_ list: inout [TreeNode]) {
            list.sort { a, b in
                if a.isFolder != b.isFolder { return a.isFolder }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
            for n in list where n.isFolder { sort(&n.children) }
        }
        sort(&top)
        if let searchPaths {
            func prune(_ list: [TreeNode]) -> [TreeNode] {
                list.compactMap { n in
                    if n.isFolder {
                        n.children = prune(n.children)
                        return n.children.isEmpty ? nil : n
                    }
                    return searchPaths.contains(n.relativePath) ? n : nil
                }
            }
            top = prune(top)
        }
        nodes = fresh
        rootChildren = top
        outlineView.reloadData()
        if searchPaths != nil { outlineView.expandItem(nil, expandChildren: true) }
        restoreSelection()
    }

    /// Show only matching files (and the folders above them), expanded.
    /// nil ends the search and restores the folders that were open.
    func applySearch(_ paths: Set<String>?, pattern: SearchPattern) {
        _ = view
        if paths != nil, expandedBeforeSearch == nil {
            expandedBeforeSearch = (0..<outlineView.numberOfRows).compactMap {
                let node = outlineView.item(atRow: $0) as? TreeNode
                return node.map { outlineView.isItemExpanded($0) } == true ? node?.relativePath : nil
            }
        }
        searchPaths = paths
        self.pattern = pattern
        reload()
        if paths == nil, let expanded = expandedBeforeSearch {
            expandedBeforeSearch = nil
            outlineView.collapseItem(nil, collapseChildren: true)
            for path in expanded.sorted(by: { $0.count < $1.count }) {
                if let node = nodes[path] { outlineView.expandItem(node) }
            }
            restoreSelection()
        }
    }

    /// ↓ from the search field: select the first file and move focus here.
    func focusFirstFile() {
        view.window?.makeFirstResponder(outlineView)
        guard outlineView.selectedRow < 0 else { return }
        for row in 0..<outlineView.numberOfRows {
            if let node = outlineView.item(atRow: row) as? TreeNode, !node.isFolder {
                outlineView.selectRowIndexes([row], byExtendingSelection: false)
                return
            }
        }
    }

    // MARK: Selection

    func select(_ url: URL?) {
        selectedURL = url
        restoreSelection()
    }

    private func restoreSelection() {
        guard isViewLoaded, let root = workspace.root else { return }
        isSelectingProgrammatically = true
        defer { isSelectingProgrammatically = false }
        guard let url = selectedURL, let path = relativePath(of: url, in: root), let target = nodes[path] else {
            return
        }
        // Expand the folders above it so the row exists.
        var ancestors: [TreeNode] = []
        var parent = (path as NSString).deletingLastPathComponent
        while !parent.isEmpty, let n = nodes[parent] {
            ancestors.insert(n, at: 0)
            parent = (parent as NSString).deletingLastPathComponent
        }
        for n in ancestors { outlineView.expandItem(n) }
        let row = outlineView.row(forItem: target)
        if row >= 0 {
            if !outlineView.selectedRowIndexes.contains(row) {
                outlineView.selectRowIndexes([row], byExtendingSelection: false)
            }
            outlineView.scrollRowToVisible(row)
        }
    }

    private func relativePath(of url: URL, in root: URL) -> String? {
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return path.hasPrefix(rootPath) ? String(path.dropFirst(rootPath.count)) : nil
    }

    private var selectedNode: TreeNode? {
        outlineView.item(atRow: outlineView.selectedRow) as? TreeNode
    }

    /// The selected folder, or the selected file's folder.
    var selectedFolder: URL? {
        guard let node = selectedNode else { return nil }
        return node.isFolder ? node.url : node.url.deletingLastPathComponent()
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isSelectingProgrammatically, outlineView.selectedRowIndexes.count == 1,
              let node = selectedNode, !node.isFolder else { return }
        selectedURL = node.url
        onSelect?(node.url)
    }

    @objc private func doubleClicked() {
        guard let node = outlineView.item(atRow: outlineView.clickedRow) as? TreeNode, node.isFolder else { return }
        if outlineView.isItemExpanded(node) { outlineView.collapseItem(node) } else { outlineView.expandItem(node) }
    }

    // MARK: Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? TreeNode)?.children.count ?? rootChildren.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? TreeNode)?.children[index] ?? rootChildren[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        // Empty folders show without a disclosure triangle.
        guard let node = item as? TreeNode else { return false }
        return node.isFolder && !node.children.isEmpty
    }

    func outlineView(_ outlineView: NSOutlineView, persistentObjectForItem item: Any?) -> Any? {
        (item as? TreeNode)?.relativePath
    }

    func outlineView(_ outlineView: NSOutlineView, itemForPersistentObject object: Any) -> Any? {
        (object as? String).flatMap { nodes[$0] }
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        FlatRowView()
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? TreeNode else { return nil }
        let cell = outlineView.makeView(withIdentifier: TreeCellView.identifier, owner: nil) as? TreeCellView ?? TreeCellView()
        cell.configure(with: node, pattern: pattern)
        return cell
    }

    // MARK: Drag and drop

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        (item as? TreeNode)?.url as NSURL?
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        // Drops land in a folder: a file row stands for its folder.
        var folder = item as? TreeNode
        if let node = folder, !node.isFolder {
            let parent = (node.relativePath as NSString).deletingLastPathComponent
            folder = parent.isEmpty ? nil : nodes[parent]
        }
        outlineView.setDropItem(folder, dropChildIndex: NSOutlineViewDropOnItemIndex)

        let targetPath = folder?.url.standardizedFileURL.path ?? workspace.root?.standardizedFileURL.path ?? ""
        for url in draggedURLs(info) {
            let path = url.standardizedFileURL.path
            // Not into itself, its own folder, or anything inside it.
            if targetPath == path || targetPath.hasPrefix(path + "/") { return [] }
        }
        return isFromInsideRoot(info) ? .move : .copy
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard let root = workspace.root else { return false }
        let folder = (item as? TreeNode)?.url ?? root
        let urls = draggedURLs(info)
        guard !urls.isEmpty else { return false }
        actions?.transfer(urls, into: folder, copy: !isFromInsideRoot(info))
        return true
    }

    private func draggedURLs(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    /// Files from inside the notes folder move; files from elsewhere copy in.
    private func isFromInsideRoot(_ info: NSDraggingInfo) -> Bool {
        guard let root = workspace.root?.standardizedFileURL.resolvingSymlinksInPath().path else { return false }
        return draggedURLs(info).allSatisfy {
            $0.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(root + "/")
        }
    }

    // MARK: Context menu

    private var clickedNode: TreeNode? {
        outlineView.item(atRow: outlineView.clickedRow) as? TreeNode
    }

    /// The clicked folder, the clicked file's folder, or nil (the root) for empty space.
    private var clickedFolder: URL? {
        guard let node = clickedNode else { return nil }
        return node.isFolder ? node.url : node.url.deletingLastPathComponent()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if let node = clickedNode, !node.isFolder {
            menu.addItem(withTitle: "Open in New Tab", action: #selector(openInNewTabClicked), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Open in New Window", action: #selector(openInNewWindowClicked), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Open to the Right", action: #selector(openToTheRightClicked), keyEquivalent: "").target = self
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: "New Note", action: #selector(newNoteClicked), keyEquivalent: "").target = self
        menu.addItem(withTitle: "New Plain Text Note", action: #selector(newPlainTextClicked), keyEquivalent: "").target = self
        menu.addItem(withTitle: "New Rich Text Note", action: #selector(newRichTextClicked), keyEquivalent: "").target = self
        menu.addItem(withTitle: "New Folder", action: #selector(newFolderClicked), keyEquivalent: "").target = self
        guard clickedNode != nil else { return }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Rename…", action: #selector(renameClicked), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Show in Finder", action: #selector(revealClicked), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Move to Trash", action: #selector(trashClicked), keyEquivalent: "").target = self
    }

    @objc private func openInNewTabClicked() { if let node = clickedNode { actions?.openInNewTab(node.url) } }
    @objc private func openInNewWindowClicked() { if let node = clickedNode { actions?.openInNewWindow(node.url) } }
    @objc private func openToTheRightClicked() { if let node = clickedNode { actions?.openToTheRight(node.url) } }
    @objc private func newNoteClicked() { actions?.newNote(in: clickedFolder, kind: .markdown) }
    @objc private func newPlainTextClicked() { actions?.newNote(in: clickedFolder, kind: .plainText) }
    @objc private func newRichTextClicked() { actions?.newNote(in: clickedFolder, kind: .richText) }
    @objc private func newFolderClicked() { actions?.newFolder(in: clickedFolder) }
    @objc private func renameClicked() { if let node = clickedNode { actions?.rename(node.url) } }
    @objc private func revealClicked() { if let node = clickedNode { actions?.reveal(node.url) } }

    @objc private func trashClicked() {
        guard let node = clickedNode else { return }
        // Right-clicking inside a multiple selection acts on all of it.
        let row = outlineView.clickedRow
        let rows = outlineView.selectedRowIndexes.contains(row) ? outlineView.selectedRowIndexes : [row]
        let urls = rows.compactMap { (outlineView.item(atRow: $0) as? TreeNode)?.url }
        actions?.trash(urls.isEmpty ? [node.url] : urls)
    }
}

final class TreeCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("TreeCell")
    static let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize + 1)
    private static let iconConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
        .applying(.init(paletteColors: [NSColor(white: 1, alpha: 0.75)]))

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.symbolConfiguration = Self.iconConfiguration
        let label = NSTextField(labelWithString: "")
        label.font = Self.font
        label.textColor = Theme.text
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.usesSingleLineMode = true
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        addSubview(label)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        imageView = icon
        textField = label
    }

    required init?(coder: NSCoder) { fatalError() }

    private var shown: (name: String, pattern: SearchPattern)?

    func configure(with node: TreeNode, pattern: SearchPattern = .none) {
        shown = (node.displayName, pattern)
        applyText()
        imageView?.image = Self.icon(for: node)
        toolTip = node.relativePath
    }

    /// The name, with search terms highlighted while searching.
    private func applyText() {
        guard let shown else { return }
        if shown.pattern.isEmpty {
            textField?.stringValue = shown.name
        } else {
            textField?.attributedStringValue = NoteCellView.highlighted(
                shown.name, pattern: shown.pattern, font: Self.font,
                color: Theme.text)
        }
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { if backgroundStyle != oldValue { applyText() } }
    }

    static func icon(for node: TreeNode) -> NSImage? {
        let symbol: String
        if node.isFolder {
            symbol = "folder"
        } else {
            switch node.kind ?? .other {
            case .markdown: symbol = "doc.text"
            case .plainText: symbol = "doc.plaintext"
            case .richText: symbol = "doc.richtext"
            case .html: symbol = "globe"
            case .image: symbol = "photo"
            case .pdf: symbol = "doc.on.doc"
            case .other: symbol = "doc"
            }
        }
        return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }
}
