import AppKit
import YomiCore

/// One row of the tree. Nodes are reused across rescans (looked up by
/// path), so the outline view keeps folders expanded and rows selected.
final class TreeNode: NSObject {
    let url: URL
    let isFolder: Bool
    /// The notes folder, if that's what this row is.
    let notesFolder: NotesFolder?
    var kind: NoteKind?
    var children: [TreeNode] = []

    init(url: URL, isFolder: Bool, notesFolder: NotesFolder? = nil) {
        self.url = url
        self.isFolder = isFolder
        self.notesFolder = notesFolder
        path = url.path
    }

    let path: String
    var name: String { url.lastPathComponent }

    /// Markdown notes drop their extension, like titles; other files keep it.
    @MainActor var displayName: String {
        notesFolder?.name ?? (kind == .markdown ? (name as NSString).deletingPathExtension : name)
    }

    override func isEqual(_ object: Any?) -> Bool { (object as? TreeNode)?.path == path }
    override var hash: Int { path.hashValue }
}

/// Folders first, then files, each sorted the way Finder sorts names. With
/// several notes folders open, each is a row at the top level.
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
    /// There was a row for each notes folder.
    private var showedFolders = false
    /// Notes folders just added, to open once they've been read.
    private var rowsToOpen: Set<String> = []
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
        outlineView.registerForDraggedTypes([.fileURL, Self.notesFolderType])
        outlineView.setDraggingSourceOperationMask(.move, forLocal: true)
        outlineView.setDraggingSourceOperationMask(.copy, forLocal: false)
        outlineView.target = self
        outlineView.doubleAction = #selector(doubleClicked)
        outlineView.onTrash = { [weak self] in
            guard let self else { return }
            let urls = self.files(in: self.outlineView.selectedRowIndexes)
            if !urls.isEmpty { self.actions?.trash(urls) }
        }
        // Opens or closes a folder; a file is already open, so goes to it.
        outlineView.middleClick.action = { [weak self] row in
            guard let self, let node = self.outlineView.item(atRow: row) as? TreeNode, !node.isFolder else { return }
            self.actions?.openInNewTab(node.url)
        }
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
        let folders = workspace.folders
        let showsFolders = folders.count > 1
        // A row that moves in under a notes folder's doesn't stay open.
        let wasOpen = showsFolders == showedFolders || expandedBeforeSearch != nil ? [] : openPaths
        var fresh: [String: TreeNode] = [:]
        func node(_ url: URL, isFolder: Bool, notesFolder: NotesFolder? = nil) -> TreeNode {
            let existing = nodes[url.path]
            let n = (existing?.isFolder == isFolder && existing?.notesFolder === notesFolder ? existing : nil)
                ?? TreeNode(url: url, isFolder: isFolder, notesFolder: notesFolder)
            n.children = []
            fresh[n.path] = n
            return n
        }
        var top: [TreeNode] = []
        for content in snapshot.folders.map(\.content) {
            for folder in content.folders { _ = node(content.root.appendingPathComponent(folder, isDirectory: true), isFolder: true) }
        }
        for entry in snapshot.entries { node(entry.url, isFolder: false).kind = entry.kind }
        let rows = showsFolders ? folders.map { node($0.url, isFolder: true, notesFolder: $0) } : []
        let newRows = rows.filter { nodes[$0.path] !== $0 }
        for (path, n) in fresh where n.notesFolder == nil {
            if let parent = fresh[(path as NSString).deletingLastPathComponent] { parent.children.append(n) } else { top.append(n) }
        }
        func sort(_ list: inout [TreeNode]) {
            list.sort { a, b in
                if a.isFolder != b.isFolder { return a.isFolder }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
            for n in list where n.isFolder { sort(&n.children) }
        }
        sort(&top)
        if showsFolders {
            for row in rows { sort(&row.children) }
            top = rows
        }
        if let searchPaths {
            func prune(_ list: [TreeNode]) -> [TreeNode] {
                list.compactMap { n in
                    if n.isFolder {
                        n.children = prune(n.children)
                        return n.children.isEmpty ? nil : n
                    }
                    return searchPaths.contains(n.path) ? n : nil
                }
            }
            top = prune(top)
        }
        // At launch the rows open as they were left.
        let opensNewRows = !nodes.isEmpty || !outlineView.autosaveExpandedItems
        nodes = fresh
        rootChildren = top
        showedFolders = showsFolders
        outlineView.reloadData()
        if opensNewRows { rowsToOpen.formUnion(newRows.map(\.path)) }
        for row in rows where rowsToOpen.contains(row.path) && !row.children.isEmpty {
            outlineView.expandItem(row)
            rowsToOpen.remove(row.path)
        }
        expand(wasOpen)
        if searchPaths != nil { outlineView.expandItem(nil, expandChildren: true) }
        restoreSelection()
    }

    /// Show only matching files (and the folders above them), expanded.
    /// nil ends the search and restores the folders that were open.
    func applySearch(_ paths: Set<String>?, pattern: SearchPattern) {
        _ = view
        if paths != nil, expandedBeforeSearch == nil {
            expandedBeforeSearch = openPaths
        }
        searchPaths = paths
        self.pattern = pattern
        reload()
        if paths == nil, let expanded = expandedBeforeSearch {
            expandedBeforeSearch = nil
            outlineView.collapseItem(nil, collapseChildren: true)
            expand(expanded)
            restoreSelection()
        }
    }

    /// The folders that are open.
    private var openPaths: [String] {
        (0..<outlineView.numberOfRows).compactMap {
            let node = outlineView.item(atRow: $0) as? TreeNode
            return node.map { outlineView.isItemExpanded($0) } == true ? node?.path : nil
        }
    }

    private func expand(_ paths: [String]) {
        for path in paths.sorted(by: { $0.count < $1.count }) {
            if let node = nodes[path] { outlineView.expandItem(node) }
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
        guard isViewLoaded else { return }
        isSelectingProgrammatically = true
        defer { isSelectingProgrammatically = false }
        guard let path = selectedURL.map({ NotesFolder.resolved($0).path }), let target = nodes[path] else {
            return
        }
        // Expand the folders above it so the row exists.
        var ancestors: [TreeNode] = []
        var parent = (path as NSString).deletingLastPathComponent
        while let n = nodes[parent] {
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
        (item as? TreeNode)?.path
    }

    func outlineView(_ outlineView: NSOutlineView, itemForPersistentObject object: Any) -> Any? {
        guard let path = object as? String else { return nil }
        // Saved from the notes folder, before there could be several.
        return nodes[path] ?? workspace.folders.first.flatMap { nodes[$0.url.appendingPathComponent(path).path] }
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
        guard let node = item as? TreeNode else { return nil }
        guard node.notesFolder != nil else { return node.url as NSURL }
        // Only to put them in another order: not a file to move or open.
        let item = NSPasteboardItem()
        item.setString(node.path, forType: Self.notesFolderType)
        return item
    }

    private static let notesFolderType = NSPasteboard.PasteboardType("yomi.notes-folder")

    private func draggedNotesFolder(_ info: NSDraggingInfo) -> NotesFolder? {
        info.draggingPasteboard.string(forType: Self.notesFolderType).flatMap { path in workspace.folders.first { $0.url.path == path } }
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        if draggedNotesFolder(info) != nil { return item == nil && index >= 0 ? .move : [] }
        // Drops land in a folder: a file row stands for its folder.
        var folder = item as? TreeNode
        if let node = folder, !node.isFolder {
            folder = nodes[(node.path as NSString).deletingLastPathComponent]
        }
        outlineView.setDropItem(folder, dropChildIndex: NSOutlineViewDropOnItemIndex)

        let isInside = isFromInside(info)
        guard let target = folder?.url ?? (workspace.folders.count == 1 ? workspace.folders[0].url : nil) else { return isInside ? [] : .copy }
        let targetPath = target.standardizedFileURL.path
        for url in draggedURLs(info) {
            let path = url.standardizedFileURL.path
            // Not into itself, its own folder, or anything inside it.
            if targetPath == path || targetPath.hasPrefix(path + "/") { return [] }
        }
        return isInside ? .move : .copy
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        if let folder = draggedNotesFolder(info) {
            workspace.move(folder, to: index)
            return true
        }
        let urls = draggedURLs(info)
        let isInside = isFromInside(info)
        guard !urls.isEmpty else { return false }
        if let folder = (item as? TreeNode)?.url ?? (isInside ? workspace.folders.first?.url : nil) {
            actions?.transfer(urls, into: folder, copy: !isInside)
        } else {
            actions?.takeDropped(urls)
        }
        return true
    }

    private func draggedURLs(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    /// Files from inside the notes folders move; files from elsewhere copy in.
    private func isFromInside(_ info: NSDraggingInfo) -> Bool { draggedURLs(info).allSatisfy(workspace.contains) }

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
        guard let node = clickedNode else { return }
        menu.addItem(.separator())
        if let folder = node.notesFolder {
            menu.addItems(for: folder, in: workspace, actions: actions)
            return
        }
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
        if node.notesFolder == nil { actions?.trash(files(in: rows)) }
    }

    /// What can be moved to the Trash: not the notes folders.
    private func files(in rows: IndexSet) -> [URL] {
        rows.compactMap { outlineView.item(atRow: $0) as? TreeNode }.filter { $0.notesFolder == nil }.map(\.url)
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

    private var shown: (name: String, pattern: SearchPattern, isMissing: Bool)?

    func configure(with node: TreeNode, pattern: SearchPattern = .none) {
        shown = (node.displayName, pattern, node.notesFolder?.isMissing ?? false)
        applyText()
        imageView?.image = Self.icon(for: node)
        imageView?.symbolConfiguration = node.notesFolder?.color.map { Self.iconConfiguration.applying(.init(paletteColors: [$0.color])) } ?? Self.iconConfiguration
        toolTip = node.notesFolder.map { $0.isMissing ? "\($0.url.path) isn\u{2019}t available now" : $0.url.path } ?? node.url.lastPathComponent
        imageView?.alphaValue = node.notesFolder?.isMissing == true ? 0.4 : 1
    }

    /// The name, with search terms highlighted while searching.
    private func applyText() {
        guard let shown else { return }
        if shown.pattern.isEmpty {
            textField?.stringValue = shown.name
            textField?.textColor = shown.isMissing ? Theme.faintText : Theme.text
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
        if node.notesFolder != nil {
            symbol = "books.vertical"
        } else if node.isFolder {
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
