import AppKit
import YomiCore

/// The flat note list: every note under the root, newest first, each row a
/// title, up to two lines of preview, and the date and folder. A search also
/// lists the pictures and PDFs it finds.
@MainActor
final class NoteListController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private let workspace: Workspace
    private var notes: [NoteEntry] = []
    private(set) var tableView: SidebarTableView!
    var onSelect: ((URL) -> Void)?
    weak var actions: FileActions?
    private(set) var selectedURL: URL?
    /// The only notes folder whose notes are listed, by its path.
    var folder: String? {
        didSet { if folder != oldValue { reload() } }
    }
    private var isSelectingProgrammatically = false
    /// While searching: the matching notes by path, and what they match.
    private var searchHits: [String: NoteSearch.Hit]?
    /// Where each comes in the list: the best first.
    private var searchRanks: [String: Int] = [:]
    private var pattern = SearchPattern.none

    init(workspace: Workspace) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(workspaceDidChange),
                                               name: Workspace.didChange, object: workspace)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsDidChange), name: Settings.didChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        tableView = SidebarTableView()
        // A stack of flat rows divided by hairlines (FlatRowView), on black.
        tableView.style = .plain
        tableView.backgroundColor = Theme.background
        tableView.gridStyleMask = []
        tableView.headerView = nil
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.allowsEmptySelection = true
        let column = NSTableColumn(identifier: .init("note"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self
        tableView.setDraggingSourceOperationMask(.copy, forLocal: false)
        tableView.registerForDraggedTypes([.fileURL])
        tableView.onTrash = { [weak self] in
            guard let self, let entry = self.selectedEntry else { return }
            self.actions?.trash([entry.url])
        }
        // The selected note is already open: go to it.
        tableView.onReturn = { [weak self] in
            guard let self, let entry = self.selectedEntry else { return }
            self.onSelect?(entry.url)
            self.actions?.focusNote()
        }
        tableView.rowOpener = { [weak self] row in
            guard let self, self.notes.indices.contains(row) else { return nil }
            let url = self.notes[row].url
            return { [weak self] in self?.actions?.open(url, in: $0) }
        }

        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.themeScrollers()
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        view = scroll
        NotificationCenter.default.addObserver(self, selector: #selector(widthChanged),
                                               name: NSView.frameDidChangeNotification, object: scroll)
        scroll.postsFrameChangedNotifications = true
    }

    // MARK: Data

    @objc private func workspaceDidChange() { reload() }

    private var iconColors = Settings.iconColors

    @objc private func settingsDidChange() {
        guard Settings.iconColors != iconColors else { return }
        iconColors = Settings.iconColors
        reload()
    }

    /// Something changed while the folders were shown instead.
    private var isStale = true

    /// Before it's shown.
    func catchUp() { if isStale { reload(evenIfHidden: true) } }

    func reload() { reload(evenIfHidden: false) }

    private func reload(evenIfHidden: Bool) {
        _ = view
        isStale = view.superview == nil && !evenIfHidden
        if isStale { return }
        let entries = workspace.snapshot?.entries(in: folder) ?? []
        // An entry's `id` takes a moment to get: once for each, not for each
        // comparison.
        if let searchHits {
            notes = entries.compactMap { entry -> (entry: NoteEntry, rank: Int)? in
                guard entry.kind != .other, case let id = entry.id, searchHits[id] != nil else { return nil }
                return (entry, searchRanks[id] ?? .max)
            }.sorted { $0.rank < $1.rank }.map(\.entry)
        } else {
            let pinned = workspace.snapshot?.pinnedInList ?? []
            let sorted = entries.filter(\.kind.isNote).sorted {
                if $0.modified != $1.modified { return $0.modified > $1.modified }
                // Committed together.
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
            let isPinned = pinned.isEmpty ? [] : sorted.map { pinned.contains($0.id) }
            notes = pinned.isEmpty ? sorted : zip(sorted, isPinned).filter(\.1).map(\.0) + zip(sorted, isPinned).filter { !$0.1 }.map(\.0)
        }
        // Keeps the open note in sight as it moves up, but doesn't go back to
        // it when the user has scrolled away.
        let row = tableView.selectedRow
        if row >= 0, tableView.visibleRect.contains(tableView.rect(ofRow: row)) { revealsSelection = true }
        tableView.reloadData()
        restoreSelection()
    }

    /// Filter to search hits and highlight the terms; nil shows every note.
    func applySearch(_ hits: [NoteSearch.Hit]?, pattern: SearchPattern) {
        searchHits = hits.map { Dictionary($0.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
        searchRanks = Dictionary((hits ?? []).enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.pattern = pattern
        revealsSelection = true
        reload()
    }

    /// ↓ from the search field: select the first note and move focus here.
    func focusFirstRow() {
        guard !notes.isEmpty else { return }
        view.window?.makeFirstResponder(tableView)
        if tableView.selectedRow < 0 {
            tableView.selectRowIndexes([0], byExtendingSelection: false)
        }
    }

    func select(_ url: URL?) {
        if url?.path != selectedURL?.path { revealsSelection = true }
        selectedURL = url
        restoreSelection()
    }

    /// The selected note is to scroll into view, once it's in the list.
    private var revealsSelection = false

    private func restoreSelection() {
        guard isViewLoaded else { return }
        isSelectingProgrammatically = true
        defer { isSelectingProgrammatically = false }
        if let selectedURL, let row = notes.firstIndex(where: { $0.url.path == selectedURL.path }) {
            tableView.selectRowIndexes([row], byExtendingSelection: false)
            if revealsSelection { tableView.scrollRowToVisible(row) }
            revealsSelection = false
        } else {
            tableView.deselectAll(nil)
        }
    }

    var selectedEntry: NoteEntry? {
        let row = tableView.selectedRow
        return row >= 0 && row < notes.count ? notes[row] : nil
    }

    func numberOfRows(in tableView: NSTableView) -> Int { notes.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = FlatRowView()
        rowView.drawsSeparator = true
        return rowView
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: NoteCellView.identifier, owner: nil) as? NoteCellView ?? NoteCellView()
        let entry = notes[row]
        // With one folder's notes there's no need to say which.
        cell.configure(with: entry, place: folder == nil ? workspace.place(of: entry) : entry.folderPath,
                       color: folder == nil ? workspace.snapshot?.color(of: entry) : nil, isPinned: workspace.isPinnedInList(entry), snippet: searchHits?[entry.id]?.snippet, pattern: pattern)
        return cell
    }

    /// Rows fit their preview: one or two lines at the current width.
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        let entry = notes[row], width = tableView.bounds.width
        let preview = NoteCellView.previewText(entry, snippet: searchHits.flatMap { $0[entry.id]?.snippet })
        if width != heights.width || heights.known.count > 50_000 { heights = (width, [:]) }
        if let known = heights.known[preview] { return known }
        let height = NoteCellView.height(forPreview: preview, width: width)
        heights.known[preview] = height
        return height
    }

    /// Of rows by their preview, at one width. The table asks for all of them
    /// each time it's reloaded.
    private var heights: (width: CGFloat, known: [String: CGFloat]) = (0, [:])

    @objc private func widthChanged() {
        guard !notes.isEmpty else { return }
        tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<notes.count))
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isSelectingProgrammatically, let entry = selectedEntry else { return }
        selectedURL = entry.url
        onSelect?(entry.url)
    }

    /// Notes can be dragged out, to Finder or into the tree's folders.
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        notes[row].url as NSURL
    }

    /// Notes and folders from elsewhere are copied into the notes folder.
    /// (Other files wouldn't show in this list; the tree takes them.)
    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation: NSTableView.DropOperation) -> NSDragOperation {
        let urls = droppedURLs(info)
        guard !urls.isEmpty, urls.allSatisfy({ NoteKind(url: $0).isNote || $0.hasDirectoryPath }),
              !urls.contains(where: workspace.contains) else { return [] }
        tableView.setDropRow(-1, dropOperation: .on)
        return .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        actions?.takeDropped(droppedURLs(info))
        return true
    }

    private func droppedURLs(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    // MARK: Context menu

    private var clickedEntry: NoteEntry? {
        let row = tableView.clickedRow
        return row >= 0 && row < notes.count ? notes[row] : nil
    }

    /// The items keep what was clicked: rows can move while the menu is open.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let entry = clickedEntry else {
            addNewNoteItems(to: menu, in: nil, suffix: "")
            return
        }
        menu.addOpenItems { [weak self] in self?.actions?.open(entry.url, in: $0) }
        menu.addItem(.separator())
        addNewNoteItems(to: menu, in: entry.url.deletingLastPathComponent(), suffix: " in \u{201C}\(workspace.place(of: entry).isEmpty ? workspace.folder(of: entry.url)?.name ?? "Notes" : workspace.place(of: entry))\u{201D}")
        menu.addItem(.separator())
        if entry.kind.isNote {
            let isPinned = workspace.isPinnedInList(entry)
            menu.addItem(ActionMenuItem("Pin to Top of List", isOn: isPinned) { [weak self] in self?.actions?.setPinnedInList(!isPinned, entry) })
        }
        menu.addItem(ActionMenuItem("Rename…") { [weak self] in self?.actions?.rename(entry.url) })
        menu.addItem(ActionMenuItem("Show in Finder") { [weak self] in self?.actions?.reveal(entry.url) })
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Move to Trash") { [weak self] in self?.actions?.trash([entry.url]) })
    }

    private func addNewNoteItems(to menu: NSMenu, in folder: URL?, suffix: String) {
        let kinds: [(String, Workspace.NewNoteKind)] = [("New Note", .markdown), ("New Plain Text Note", .plainText), ("New Rich Text Note", .richText), ("New Diagram", .diagram)]
        for (title, kind) in kinds {
            menu.addItem(ActionMenuItem(title + suffix) { [weak self] in self?.actions?.newNote(in: folder, kind: kind) })
        }
    }
}

/// ⌘⌫ moves the selection to the Trash, like Finder. Handled here rather
/// than as a menu shortcut so it doesn't steal ⌘⌫ from text editing.
final class SidebarTableView: NSTableView, OpensRows {
    var onTrash: (() -> Void)?
    var onReturn: (() -> Void)?
    var rowOpener: ((Int) -> (@MainActor (PanesController.Destination) -> Void)?)?
    lazy var rowPointer = RowPointer(self)
    override func mouseDown(with event: NSEvent) { rowPointer.click(event) { super.mouseDown(with: $0) } }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.keyCode == 51 /* delete */ {
            onTrash?()
        } else if isPlainReturn(event) {
            onReturn?()
        } else {
            super.keyDown(with: event)
        }
    }
}

final class SidebarOutlineView: NSOutlineView, OpensRows {
    var onTrash: (() -> Void)?
    var onReturn: (() -> Void)?
    /// An item (nil: every one) closes with all that's in it, as by ⌥-clicking
    /// its triangle.
    var onCollapseAll: ((Any?) -> Void)?
    var rowOpener: ((Int) -> (@MainActor (PanesController.Destination) -> Void)?)?
    lazy var rowPointer = RowPointer(self)
    override func mouseDown(with event: NSEvent) { rowPointer.click(event) { super.mouseDown(with: $0) } }

    override func collapseItem(_ item: Any?, collapseChildren: Bool) {
        if collapseChildren { onCollapseAll?(item) }
        super.collapseItem(item, collapseChildren: collapseChildren)
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.keyCode == 51 /* delete */ {
            onTrash?()
        } else if isPlainReturn(event) {
            onReturn?()
        } else {
            super.keyDown(with: event)
        }
    }
}

private func isPlainReturn(_ event: NSEvent) -> Bool {
    (event.keyCode == 36 || event.keyCode == 76) && event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
}

/// Title, one or two lines of preview, then date and folder.
final class NoteCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("NoteCell")

    static let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let previewFont = NSFont.systemFont(ofSize: 12)
    static let metaFont = NSFont.systemFont(ofSize: 11)
    static let insets = NSEdgeInsets(top: 6, left: 12, bottom: 7, right: 12)
    static let spacing: CGFloat = 1

    private let title = NSTextField(labelWithString: "")
    private let preview = NSTextField(wrappingLabelWithString: "")
    private let meta = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier

        title.font = Self.titleFont
        title.lineBreakMode = .byTruncatingTail
        preview.font = Self.previewFont
        preview.textColor = .secondaryLabelColor
        // Wrapping labels are selectable, and would take the row's clicks.
        preview.isSelectable = false
        preview.maximumNumberOfLines = 2
        preview.lineBreakMode = .byWordWrapping
        preview.cell?.truncatesLastVisibleLine = true
        meta.font = Self.metaFont
        meta.textColor = .tertiaryLabelColor
        meta.lineBreakMode = .byTruncatingTail

        let stack = NSStackView(views: [title, preview, meta])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Self.spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for field in [title, preview, meta] {
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.insets.left),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.insets.right),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: Self.insets.top),
        ])
        textField = title
    }

    required init?(coder: NSCoder) { fatalError() }

    /// While searching, `snippet` replaces the preview and matches are highlighted.
    func configure(with entry: NoteEntry, place: String, color: FolderColor?, isPinned: Bool = false, snippet: String? = nil, pattern: SearchPattern = .none) {
        shown = (entry, isPinned, snippet, pattern)
        applyText()
        let folder = place
        let date = Self.format(entry.modified)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let text = NSMutableAttributedString(string: folder.isEmpty ? date : "\(date)  ·  \(folder)", attributes: [
            .font: Self.metaFont, .foregroundColor: NSColor.tertiaryLabelColor, .paragraphStyle: paragraph])
        if let color {
            text.insert(NSAttributedString(string: "\u{25CF}  ", attributes: [
                .font: NSFont.systemFont(ofSize: 8), .baselineOffset: 1, .foregroundColor: color.color, .paragraphStyle: paragraph]), at: 0)
        }
        meta.attributedStringValue = text
        toolTip = place.isEmpty ? entry.relativePath : place + "/" + entry.url.lastPathComponent
    }

    private var shown: (entry: NoteEntry, isPinned: Bool, snippet: String?, pattern: SearchPattern)?

    private static let pin: NSAttributedString = {
        let attachment = NSTextAttachment()
        attachment.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pinned")?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .regular).applying(.init(paletteColors: [NSColor(white: 1, alpha: 0.6)])))
        let pin = NSMutableAttributedString(attachment: attachment)
        pin.append(NSAttributedString(string: " "))
        pin.addAttributes([.font: titleFont, .baselineOffset: 1], range: NSRange(location: 0, length: pin.length))
        return pin
    }()

    /// The file's icon, in line with the title.
    private static func icon(for entry: NoteEntry) -> NSAttributedString {
        let attachment = NSTextAttachment()
        attachment.image = FileIcon(kind: entry.kind, name: entry.url.lastPathComponent).image(size: 11)
        let icon = NSMutableAttributedString(attachment: attachment)
        icon.append(NSAttributedString(string: "  "))
        icon.addAttributes([.font: metaFont], range: NSRange(location: 0, length: icon.length))
        return icon
    }

    /// Title and preview, with search terms highlighted; the preview is
    /// brighter on a selected row.
    private func applyText() {
        guard let shown else { return }
        let selected = backgroundStyle == .emphasized
        let name = NSMutableAttributedString(attributedString: Self.highlighted(shown.entry.title, pattern: shown.pattern, font: Self.titleFont,
                                                                                color: Theme.text))
        name.insert(Self.icon(for: shown.entry), at: 0)
        if shown.isPinned { name.insert(Self.pin, at: 0) }
        title.attributedStringValue = name
        preview.attributedStringValue = Self.highlighted(Self.previewText(shown.entry, snippet: shown.snippet), pattern: shown.pattern,
                                                         font: Self.previewFont,
                                                         color: selected ? NSColor.white.withAlphaComponent(0.85) : .secondaryLabelColor,
                                                         wraps: true)
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { if backgroundStyle != oldValue { applyText() } }
    }

    static func previewText(_ entry: NoteEntry, snippet: String? = nil) -> String {
        if let snippet { return snippet }
        if !entry.kind.isNote { return entry.kind == .pdf ? "PDF" : "Picture" }
        return entry.preview.isEmpty ? "No additional text" : entry.preview
    }

    /// Search terms on a find-highlight background, dark text so they stay
    /// readable on a selected (blue) row.
    static func highlighted(_ text: String, pattern: SearchPattern, font: NSFont, color: NSColor, wraps: Bool = false) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
        let out = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
        for (range, term) in pattern.runs(in: text) {
            out.addAttributes([.backgroundColor: SearchHighlight.color(ofTerm: term), .foregroundColor: NSColor.black], range: range)
        }
        return out
    }

    /// Row height at a given row width: the preview takes one
    /// line or two, whichever it needs.
    static func height(forPreview preview: String, width: CGFloat) -> CGFloat {
        let textWidth = max(40, width - insets.left - insets.right)
        let previewLine = ceil(previewFont.ascender - previewFont.descender + previewFont.leading) + 1
        let measured = (preview as NSString).boundingRect(
            with: NSSize(width: textWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: previewFont]).height
        let lines = min(2, max(1, Int((measured / previewLine).rounded(.up))))
        func line(_ font: NSFont) -> CGFloat { ceil(font.ascender - font.descender + font.leading) + 1 }
        return insets.top + line(titleFont) + spacing + CGFloat(lines) * previewLine + spacing + line(metaFont) + insets.bottom
    }

    /// Apple Notes style: time today, "Yesterday", weekday this week, else a date.
    static func format(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: date, to: .now).day, days < 7 {
            return date.formatted(.dateTime.weekday(.wide))
        }
        return date.formatted(date: .numeric, time: .omitted)
    }
}
