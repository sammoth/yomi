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

/// What's pinned first, then folders, then files, each sorted the way Finder sorts names. With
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
    private var scrollBeforeSearch: CGFloat = 0

    init(workspace: Workspace) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(workspaceDidChange),
                                               name: Workspace.didChange, object: workspace)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsDidChange), name: Settings.didChange, object: nil)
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
        // As wide as the sidebar, not as what's in it.
        outlineView.autoresizesOutlineColumn = false
        outlineView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outlineView.dataSource = self
        outlineView.delegate = self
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
        // (⌘-clicking a folder still adds it to the selection.)
        outlineView.rowOpener = { [weak self] row in
            guard let node = self?.outlineView.item(atRow: row) as? TreeNode, !node.isFolder else { return nil }
            return { [weak self] in self?.actions?.open(node.url, in: $0) }
        }
        outlineView.onCollapseAll = { [weak self] item in
            guard let self, !self.isUpdating, self.searchPaths == nil else { return }
            let path = (item as? TreeNode)?.path
            self.openFolders = path.map { path in self.openFolders.filter { !$0.hasPrefix(path + "/") } } ?? []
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
        scroll.autohidesScrollers = true
        scroll.themeScrollers()
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        view = scroll
    }

    // MARK: Building the tree

    @objc private func workspaceDidChange() { reload() }

    private var iconColors = Settings.iconColors

    @objc private func settingsDidChange() {
        guard Settings.iconColors != iconColors else { return }
        iconColors = Settings.iconColors
        reload()
    }

    /// Something changed while the list was shown instead, and whether what's
    /// open is to be as it was before a search.
    private var isStale = true
    private var staleClosesOthers = false

    /// Before it's shown.
    func catchUp() { if isStale { reload(closingOthers: staleClosesOthers, evenIfHidden: true) } }

    func reload() { reload(closingOthers: false) }

    /// What decides which rows there are, and their order.
    private struct Shape {
        var folders: [(folder: NotesFolder, name: String)]
        var contents: [FolderSnapshot]
        var pinned: Set<String>
        var searchPaths: Set<String>?

        func isSame(as other: Shape) -> Bool {
            searchPaths == other.searchPaths && pinned == other.pinned
                && folders.elementsEqual(other.folders) { $0.folder === $1.folder && $0.name == $1.name }
                && contents.elementsEqual(other.contents) { a, b in
                    a.root == b.root && a.folders == b.folders
                        && a.entries.elementsEqual(b.entries) { $0.relativePath == $1.relativePath && $0.kind == $1.kind }
                }
        }
    }
    private var shape: Shape?

    private func reload(closingOthers closesOthers: Bool, evenIfHidden: Bool = false) {
        _ = view
        isStale = view.superview == nil && !evenIfHidden
        staleClosesOthers = isStale && (staleClosesOthers || closesOthers)
        if isStale { return }
        let old = shape
        shape = workspace.snapshot.map { snapshot in
            Shape(folders: workspace.folders.map { ($0, $0.name) }, contents: snapshot.folders.map(\.content), pinned: snapshot.pinnedInFolders, searchPaths: searchPaths)
        }
        // Mostly it's only what's in a note that changed.
        if !closesOthers, let old, let shape, shape.isSame(as: old) {
            // Colours and marks can have. Rows without a view get them later.
            var rows = IndexSet()
            outlineView.enumerateAvailableRowViews { _, row in if row >= 0 { rows.insert(row) } }
            outlineView.reloadData(forRowIndexes: rows, columnIndexes: [0])
            applyScroll()
            restoreSelection()
            return
        }
        guard let snapshot = workspace.snapshot else {
            nodes = [:]
            rootChildren = []
            outlineView.reloadData()
            return
        }
        let folders = workspace.folders
        let showsFolders = folders.count > 1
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
        let pinned = snapshot.pinnedInFolders
        func sort(_ list: inout [TreeNode]) {
            list.sort { a, b in
                let isPinned = pinned.contains(a.path)
                if isPinned != pinned.contains(b.path) { return isPinned }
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
        // Notes folders open when they're added.
        let added = Set(newRows.map(\.path))
        openFolders.formUnion(added.subtracting(restoredRows))
        restoredRows.subtract(added)
        if !nodes.isEmpty, searchPaths == nil, pendingScroll == nil { pendingScroll = (view as! NSScrollView).contentView.bounds.minY }
        nodes = fresh
        rootChildren = top
        isUpdating = true
        outlineView.reloadData()
        if searchPaths != nil { outlineView.expandItem(nil, expandChildren: true) }
        isUpdating = false
        if searchPaths == nil { openRows(closingOthers: closesOthers) }
        applyScroll()
        restoreSelection()
    }

    /// Show only matching files (and the folders above them), expanded.
    /// nil ends the search and has the folders as they were.
    func applySearch(_ paths: Set<String>?, pattern: SearchPattern) {
        _ = view
        let wasSearching = searchPaths != nil
        if paths != nil, !wasSearching {
            scrollBeforeSearch = pendingScroll ?? (view as! NSScrollView).contentView.bounds.minY
        } else if paths == nil, wasSearching {
            pendingScroll = scrollBeforeSearch
        }
        searchPaths = paths
        self.pattern = pattern
        reload(closingOthers: paths == nil && wasSearching)
    }

    // MARK: What's open, and scrolling

    /// Paths of the folders the user has open, also in ones that aren't. Not
    /// what a search opens.
    private var openFolders: Set<String> = []
    /// The outline view's rows are being changed, not by the user.
    private var isUpdating = false
    /// Where to scroll to, once it can be.
    private var pendingScroll: CGFloat?
    /// It was scrolled to a restored position, but not as far: there may be
    /// more room once the window is laid out.
    private var isScrollShort = false
    private var isRestoringScroll = false
    /// Folders open or close, or it's scrolled.
    var onStateChange: (() -> Void)?

    /// How it's left, for the next launch or another window.
    var state: SavedWindow.FolderTree? {
        guard isRestored || !nodes.isEmpty else { return nil }
        // Without the ones that are gone, unless their notes folder may be back.
        let read = workspace.snapshot?.folders.map(\.content).filter { !$0.folders.isEmpty }.map(\.root.path) ?? []
        // While it's hidden, `nodes` can be from before.
        let added = isStale && workspace.folders.count > 1 ? Set(workspace.folders.map(\.url.path)).subtracting(nodes.keys).subtracting(restoredRows) : []
        let open = isStale ? openFolders.union(added) : openFolders.filter { path in nodes[path] != nil || workspace.folders.contains { path == $0.url.path || path.hasPrefix($0.url.path + "/") } && !read.contains { path.hasPrefix($0 + "/") } }
        return .init(open: open.sorted(), scroll: Double(pendingScroll ?? (view as! NSScrollView).contentView.bounds.minY))
    }
    private var isRestored = false
    /// Notes folders there were when it was restored, which open only if they
    /// were open then.
    private var restoredRows: Set<String> = []

    /// Has it as it was left, even if that hides the open note.
    func restore(_ state: SavedWindow.FolderTree?) {
        guard let state else { return }
        _ = view
        isRestored = true
        openFolders = Set(state.open)
        pendingScroll = state.scroll
        isRestoringScroll = true
        revealsSelection = false
        restoredRows = workspace.folders.count > 1 ? Set(workspace.folders.filter { nodes[$0.url.path]?.notesFolder !== $0 }.map(\.url.path)) : []
        guard !nodes.isEmpty else { return }
        openRows(closingOthers: true)
        applyScroll()
    }

    private func openRows(closingOthers: Bool = false) {
        isUpdating = true
        defer { isUpdating = false }
        if closingOthers { outlineView.collapseItem(nil, collapseChildren: true) }
        // Outer ones first: the rows in them aren't there until then.
        for path in openFolders.sorted(by: { $0.count < $1.count }) {
            if let node = nodes[path], !outlineView.isItemExpanded(node) { outlineView.expandItem(node) }
        }
    }

    private func applyScroll() {
        guard let y = pendingScroll, workspace.snapshot != nil, searchPaths == nil, view.window != nil else { return }
        let clip = (view as! NSScrollView).contentView
        guard clip.bounds.height > 0 else { return }
        isScrollShort = isRestoringScroll && y > maxScroll
        let wasUpdating = isUpdating
        isUpdating = true
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: min(y, maxScroll)))
        (view as! NSScrollView).reflectScrolledClipView(clip)
        isUpdating = wasUpdating
        if !isScrollShort { endScroll() }
    }

    private func endScroll() {
        pendingScroll = nil
        isRestoringScroll = false
        isScrollShort = false
    }

    private var maxScroll: CGFloat {
        let height = outlineView.numberOfRows > 0 ? outlineView.rect(ofRow: outlineView.numberOfRows - 1).maxY : 0
        return max(0, height - (view as! NSScrollView).contentView.bounds.height)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        applyScroll()
    }

    @objc private func scrolled() {
        guard !isUpdating else { return }
        // The user went elsewhere.
        if isScrollShort, (view as! NSScrollView).contentView.bounds.minY < maxScroll - 0.5 { endScroll() }
        if pendingScroll == nil { onStateChange?() }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !isUpdating, searchPaths == nil, let node = notification.userInfo?["NSObject"] as? TreeNode else { return }
        openFolders.insert(node.path)
        openRows()
        // The open note may have been in it, out of sight.
        if outlineView.selectedRowIndexes.isEmpty { restoreSelection() }
        onStateChange?()
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !isUpdating, searchPaths == nil, let node = notification.userInfo?["NSObject"] as? TreeNode else { return }
        // The ones in it close first, and open again with it.
        if let parent = outlineView.parent(forItem: node), !outlineView.isItemExpanded(parent) { return }
        openFolders.remove(node.path)
        onStateChange?()
    }

    /// A folder that's renamed or moved stays open.
    func followMove(from old: URL, to new: URL) {
        let (old, new) = (NotesFolder.resolved(old).path, NotesFolder.resolved(new).path)
        openFolders = Set(openFolders.map { $0 == old || $0.hasPrefix(old + "/") ? new + $0.dropFirst(old.count) : $0 })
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
        if url?.path != selectedURL?.path {
            revealsSelection = url != nil
            // A click on the one that was open is to open it again, also when
            // nothing else gets selected. A folder the user selected stays.
            if isViewLoaded, let old = selectedURL.flatMap({ nodes[NotesFolder.resolved($0).path] }) {
                isSelectingProgrammatically = true
                outlineView.deselectRow(outlineView.row(forItem: old))
                isSelectingProgrammatically = false
            }
        }
        selectedURL = url
        restoreSelection()
    }

    /// The folders above the selected file are to open, and it's to scroll
    /// into view. Only once: closing them or scrolling away is up to the user.
    private var revealsSelection = false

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
        if revealsSelection {
            isUpdating = true
            for n in ancestors { outlineView.expandItem(n) }
            isUpdating = false
        }
        let row = outlineView.row(forItem: target)
        if row >= 0 {
            if !outlineView.selectedRowIndexes.contains(row) {
                outlineView.selectRowIndexes([row], byExtendingSelection: false)
            }
            if revealsSelection { outlineView.scrollRowToVisible(row) }
        }
        // Again after a search, which has everything open.
        guard revealsSelection, searchPaths == nil else { return }
        revealsSelection = false
        openFolders.formUnion(ancestors.map(\.path))
        onStateChange?()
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

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        FlatRowView()
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? TreeNode else { return nil }
        let cell = outlineView.makeView(withIdentifier: TreeCellView.identifier, owner: nil) as? TreeCellView ?? TreeCellView()
        var marks: [TreeCellView.Mark] = []
        if node.isFolder, workspace.isForNewNotes(node.url) { marks.append(.newNotes) }
        if workspace.isPinnedInFolder(node.url) { marks.append(.pinned) }
        cell.configure(with: node, folderColor: node.isFolder ? workspace.color(of: node.url) : nil, marks: marks, pattern: pattern)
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
            // A search can leave some out.
            let shown = rootChildren.compactMap { node in workspace.folders.firstIndex { $0 === node.notesFolder } }
            workspace.move(folder, to: shown.indices.contains(index) ? shown[index] : (shown.last ?? workspace.folders.count - 1) + 1)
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

    /// The items keep what was clicked: rows can move while the menu is open.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let folder = clickedFolder
        if let node = clickedNode, !node.isFolder {
            menu.addOpenItems { [weak self] in self?.actions?.open(node.url, in: $0) }
            menu.addItem(.separator())
        }
        menu.addItem(ActionMenuItem("New Note") { [weak self] in self?.actions?.newNote(in: folder, kind: .markdown) })
        menu.addItem(ActionMenuItem("New Plain Text Note") { [weak self] in self?.actions?.newNote(in: folder, kind: .plainText) })
        menu.addItem(ActionMenuItem("New Rich Text Note") { [weak self] in self?.actions?.newNote(in: folder, kind: .richText) })
        menu.addItem(ActionMenuItem("New Diagram") { [weak self] in self?.actions?.newNote(in: folder, kind: .diagram) })
        menu.addItem(ActionMenuItem("New Folder") { [weak self] in self?.actions?.newFolder(in: folder) })
        guard let node = clickedNode else {
            // One notes folder alone has no row.
            if workspace.folders.count == 1, let folder = workspace.folders.first {
                menu.addItem(.separator())
                menu.addNewNotesItem(for: folder.url, title: "Use \u{201C}\(folder.name)\u{201D} for New Notes", in: workspace)
            }
            return
        }
        menu.addItem(.separator())
        if let folder = node.notesFolder {
            menu.addItems(for: folder, in: workspace, actions: actions)
            return
        }
        if node.isFolder { menu.addNewNotesItem(for: node.url, in: workspace) }
        let isPinned = workspace.isPinnedInFolder(node.url)
        menu.addItem(ActionMenuItem("Pin to Top of Folder", isOn: isPinned) { [weak self] in self?.actions?.setPinnedInFolder(!isPinned, node.url) })
        menu.addItem(ActionMenuItem("Rename…") { [weak self] in self?.actions?.rename(node.url) })
        menu.addItem(ActionMenuItem("Show in Finder") { [weak self] in self?.actions?.reveal(node.url) })
        menu.addItem(.separator())
        // Right-clicking inside a multiple selection acts on all of it.
        let row = outlineView.clickedRow
        let urls = files(in: outlineView.selectedRowIndexes.contains(row) ? outlineView.selectedRowIndexes : [row])
        menu.addItem(ActionMenuItem("Move to Trash") { [weak self] in self?.actions?.trash(urls) })
    }

    /// What can be moved to the Trash: not the notes folders.
    private func files(in rows: IndexSet) -> [URL] {
        rows.compactMap { outlineView.item(atRow: $0) as? TreeNode }.filter { $0.notesFolder == nil }.map(\.url)
    }

}

final class TreeCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("TreeCell")
    static let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize + 1)

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(labelWithString: "")
        label.font = Self.font
        label.textColor = Theme.text
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.usesSingleLineMode = true
        label.translatesAutoresizingMaskIntoConstraints = false
        marks.spacing = 4
        marks.translatesAutoresizingMaskIntoConstraints = false
        marks.setHuggingPriority(.required, for: .horizontal)
        label.setContentHuggingPriority(.init(1), for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(icon)
        addSubview(label)
        addSubview(marks)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: marks.leadingAnchor, constant: -4),
            marks.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            marks.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        imageView = icon
        textField = label
    }

    required init?(coder: NSCoder) { fatalError() }

    private var shown: (name: String, pattern: SearchPattern, isMissing: Bool)?

    /// Shown small at the right.
    enum Mark: String {
        case newNotes = "square.and.pencil", pinned = "pin.fill"

        var label: String {
            switch self {
            case .newNotes: "New notes go here"
            case .pinned: "Pinned to the top of its folder"
            }
        }
    }

    private let marks = NSStackView()
    private var shownMarks: [Mark] = []

    private func show(_ marks: [Mark]) {
        guard marks != shownMarks else { return }
        shownMarks = marks
        self.marks.setViews(marks.map { mark in
            let view = NSImageView()
            view.image = NSImage(systemSymbolName: mark.rawValue, accessibilityDescription: mark.label)
            view.symbolConfiguration = .init(pointSize: 10, weight: .regular)
            view.contentTintColor = NSColor(white: 1, alpha: 0.5)
            view.toolTip = mark.label
            view.setContentHuggingPriority(.required, for: .horizontal)
            return view
        }, in: .trailing)
    }

    func configure(with node: TreeNode, folderColor: FolderColor?, marks: [Mark] = [], pattern: SearchPattern = .none) {
        shown = (node.displayName, pattern, node.notesFolder?.isMissing ?? false)
        applyText()
        show(marks)
        imageView?.image = Self.icon(for: node, folderColor: folderColor).image(size: 12)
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

    static func icon(for node: TreeNode, folderColor: FolderColor?) -> FileIcon {
        if let folder = node.notesFolder { return .notesFolder(folder.color) }
        return node.isFolder ? .folder(folderColor) : FileIcon(kind: node.kind ?? .other, name: node.url.lastPathComponent)
    }
}
