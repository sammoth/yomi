import AppKit
import YomiCore

/// The notes that link to the active tab's file, and under them, dimmer, the
/// ones that mention it without a link.
@MainActor
final class BacklinksController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    /// A line of the panel. The same one has the same `id` when the links are
    /// found again, so it stays selected and open.
    final class Row: NSObject {
        enum Kind {
            case section
            case note(NoteEntry, place: String)
            case mention(Backlinks.Mention)
        }

        let id: String
        let kind: Kind
        let isLinked: Bool
        let title: String
        let children: [Row]
        /// Where it goes.
        let url: URL?
        let line: Int?

        init(id: String, kind: Kind, isLinked: Bool, title: String, children: [Row] = [], url: URL? = nil, line: Int? = nil) {
            self.id = id
            self.kind = kind
            self.isLinked = isLinked
            self.title = title
            self.children = children
            self.url = url
            self.line = line
        }

        override func isEqual(_ object: Any?) -> Bool { (object as? Row)?.id == id }
        override var hash: Int { id.hashValue }
        var isSection: Bool { if case .section = kind { true } else { false } }
    }

    private let workspace: Workspace
    private var file: URL?
    private var rows: [Row] = []
    private var shown: (file: String, links: Backlinks, places: [String])?
    private var task: Task<Void, Never>?
    private var generation = 0
    private var timer: Timer?
    /// Sections the user closed, by id.
    private var closed: Set<String> = []
    private var isReloading = false
    /// A line was clicked.
    var onOpen: ((URL, _ line: Int?, PanesController.Destination) -> Void)?
    /// The mouse is held down on one, at a point in the window.
    var onPreview: ((URL, _ line: Int?, NSPoint) -> LinkPreview?)?

    private let nameLabel = NSTextField(labelWithString: "")
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let outlineView = PanelOutlineView()

    init(workspace: Workspace) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(workspaceDidChange), name: Workspace.didChange, object: workspace)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = ThemedBackgroundView()
        nameLabel.font = .systemFont(ofSize: 11)
        nameLabel.textColor = .secondaryLabelColor
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.alignment = .center
        messageLabel.isSelectable = false
        messageLabel.isHidden = true
        outlineView.setUpForPanel()
        outlineView.indentationPerLevel = 0
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.action = #selector(rowClicked)
        outlineView.onReturn = { [weak self] in self.map { $0.open($0.outlineView.selectedRow) } }
        outlineView.rowOpener = { [weak self] in self?.opener(of: $0) }
        outlineView.rowPreviewer = { [weak self] in
            guard let self, let row = outlineView.item(atRow: $0) as? Row, let url = row.url else { return nil }
            return onPreview?(url, row.line, $1)
        }
        let menu = NSMenu()
        menu.delegate = self
        outlineView.menu = menu
        let scroll = outlineView.inScrollView()
        for view in [nameLabel, scroll, messageLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            nameLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            nameLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            messageLabel.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 40),
            messageLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            messageLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
        ])
        view = root
    }

    // MARK: What to show

    /// Only while it's on screen are links looked for.
    var isShown = false {
        didSet { if isShown, !oldValue { reload() } }
    }

    /// `origin` is the link that was followed to get to the file.
    func show(_ file: URL?, from origin: PanesController.LinkOrigin?) {
        let isNew = file?.path != self.file?.path
        guard isNew || origin != self.origin else { return }
        self.origin = origin
        self.file = file
        if isNew { reload() } else { updateMark(scrolls: true) }
    }

    private var origin: PanesController.LinkOrigin?
    /// The line with that link, or its note if the line isn't known.
    private var marked: String?

    private func updateMark(scrolls: Bool) {
        marked = nil
        if let origin, let linked = rows.first(where: \.isLinked) {
            let path = NotesFolder.resolved(origin.note).path
            let candidates = linked.children.filter { $0.url?.path == path }
            marked = (candidates.first { if case .mention = $0.kind { $0.line == origin.line } else { false } } ?? candidates.first)?.id
        }
        guard isViewLoaded else { return }
        outlineView.enumerateAvailableRowViews { view, index in
            (view as? FlatRowView)?.isMarked = isMarked(outlineView.item(atRow: index))
        }
        if scrolls, marked != nil, let row = (0..<outlineView.numberOfRows).first(where: { isMarked(outlineView.item(atRow: $0)) }) {
            // With its note's name.
            outlineView.scrollRowToVisible(max(0, row - 1))
            outlineView.scrollRowToVisible(row)
        }
    }

    private func isMarked(_ item: Any?) -> Bool { marked != nil && (item as? Row)?.id == marked }

    /// Once for many changes together.
    @objc private func workspaceDidChange() {
        guard isShown, timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    /// Looks for the links again, in the background.
    private func reload() {
        timer?.invalidate()
        timer = nil
        guard isShown else { return }
        _ = view
        generation += 1
        task?.cancel()
        guard let file else { return show(nil, message: "No note selected.") }
        nameLabel.stringValue = file.lastPathComponent
        // A new file is in the snapshot a moment later, which reloads this.
        guard let snapshot = workspace.snapshot, let entry = workspace.entry(for: file) else { return show(nil, message: nil) }
        let generation = generation
        task = Task.detached(priority: .userInitiated) { [weak self] in
            let links = Backlinks.find(to: entry, in: snapshot)
            await self?.found(links, for: entry, in: snapshot, generation)
        }
    }

    private func found(_ links: Backlinks, for entry: NoteEntry, in snapshot: LibrarySnapshot, _ found: Int) {
        guard found == generation else { return }
        let places = (links.linked + links.unlinked).map { snapshot.place(of: $0.entry) }
        if let shown, shown.file == entry.id, shown.links == links, shown.places == places { return }
        show((entry.id, links, places), message: links.linked.isEmpty && links.unlinked.isEmpty ? "No notes link to this one or mention it." : nil)
    }

    private func show(_ new: (file: String, links: Backlinks, places: [String])?, message: String?) {
        if file == nil { nameLabel.stringValue = "" }
        messageLabel.stringValue = message ?? ""
        messageLabel.isHidden = message == nil
        let isSame = new != nil && new?.file == shown?.file
        let selected = isSame ? (outlineView.item(atRow: outlineView.selectedRow) as? Row)?.id : nil
        let top = outlineView.enclosingScrollView?.contentView.bounds.origin ?? .zero
        shown = new
        rows = new.map(Self.rows) ?? []
        isReloading = true
        defer { isReloading = false }
        outlineView.reloadData()
        for row in rows where !closed.contains(row.id) { outlineView.expandItem(row) }
        if let selected, let row = (0..<outlineView.numberOfRows).first(where: { (outlineView.item(atRow: $0) as? Row)?.id == selected }) {
            outlineView.selectRowIndexes([row], byExtendingSelection: false)
        } else {
            outlineView.deselectAll(nil)
        }
        outlineView.scroll(isSame ? top : .zero)
        updateMark(scrolls: !isSame)
    }

    private static func rows(_ shown: (file: String, links: Backlinks, places: [String])) -> [Row] {
        func section(_ sources: [Backlinks.Source], _ places: ArraySlice<String>, isLinked: Bool) -> Row? {
            guard !sources.isEmpty else { return nil }
            let id = isLinked ? "linked" : "unlinked"
            let children = zip(sources, places).flatMap { source, place in
                [Row(id: "\(id) \(source.entry.id)", kind: .note(source.entry, place: place), isLinked: isLinked, title: source.entry.title,
                     url: source.entry.url, line: source.mentions.first?.line)]
                    + source.mentions.map { Row(id: "\(id) \(source.entry.id):\($0.line)", kind: .mention($0), isLinked: isLinked, title: $0.text, url: source.entry.url, line: $0.line) }
            }
            return Row(id: id, kind: .section, isLinked: isLinked, title: (isLinked ? "Links here" : "Mentions without a link") + "  ·  \(sources.count)", children: children)
        }
        let count = shown.links.linked.count
        return [section(shown.links.linked, shown.places.prefix(count), isLinked: true),
                section(shown.links.unlinked, shown.places.dropFirst(count), isLinked: false)].compactMap { $0 }
    }

    // MARK: Rows

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { ((item as? Row)?.children ?? rows).count }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { ((item as? Row)?.children ?? rows)[index] }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? Row)?.isSection == true }
    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { (item as? Row)?.isSection == false }
    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let view = FlatRowView()
        view.isMarked = isMarked(item)
        if case .note = (item as? Row)?.kind { view.topGap = Self.noteGap }
        return view
    }

    func outlineViewItemDidExpand(_ notification: Notification) { sectionToggled(notification, isOpen: true) }
    func outlineViewItemDidCollapse(_ notification: Notification) { sectionToggled(notification, isOpen: false) }
    private func sectionToggled(_ notification: Notification, isOpen: Bool) {
        guard !isReloading, let row = notification.userInfo?["NSObject"] as? Row else { return }
        if isOpen { closed.remove(row.id) } else { closed.insert(row.id) }
    }

    /// What's written in a line, and how: blue links, or a dotted line under
    /// what could be one.
    private static func text(of row: Row) -> NSAttributedString {
        switch row.kind {
        case .section:
            let color = NSColor.secondaryLabelColor
            let text = NSMutableAttributedString()
            let icon = NSTextAttachment()
            icon.image = NSImage(systemSymbolName: row.isLinked ? "link" : "text.magnifyingglass", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold).applying(.init(paletteColors: [row.isLinked ? .controlAccentColor : color])))
            text.append(NSAttributedString(attachment: icon))
            text.append(NSAttributedString(string: "  " + row.title))
            text.addAttributes([.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: color], range: NSRange(location: 0, length: text.length))
            return text
        case .note(_, let place):
            let text = NSMutableAttributedString(string: row.title, attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: row.isLinked ? .semibold : .regular), .foregroundColor: row.isLinked ? Theme.text : Theme.mutedText])
            if !place.isEmpty {
                text.append(NSAttributedString(string: "   " + place, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.tertiaryLabelColor]))
            }
            return text
        case .mention(let mention):
            let text = NSMutableAttributedString(string: mention.text, attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: row.isLinked ? Theme.mutedText : NSColor.tertiaryLabelColor])
            for range in mention.ranges {
                text.addAttributes(row.isLinked ? [.foregroundColor: NSColor.linkColor]
                    : [.foregroundColor: Theme.mutedText, .underlineStyle: NSUnderlineStyle.single.union(.patternDot).rawValue], range: range)
            }
            return text
        }
    }

    private static let maxLines = 3
    /// Above and below the text of a note or a line, inside its highlight.
    private static let padding: CGFloat = 3
    /// Above a note, to the lines of the one before.
    private static let noteGap: CGFloat = 7
    private static func leading(_ row: Row) -> CGFloat { row.isSection ? 15 : 8 }
    private static let trailing: CGFloat = 12

    private static func label(_ row: Row) -> NSTextField {
        let isMention = if case .mention = row.kind { true } else { false }
        let label = isMention ? NSTextField(wrappingLabelWithString: "") : NSTextField(labelWithString: "")
        label.isSelectable = false
        label.attributedStringValue = text(of: row)
        label.maximumNumberOfLines = isMention ? maxLines : 1
        label.lineBreakMode = isMention ? .byWordWrapping : .byTruncatingTail
        label.cell?.truncatesLastVisibleLine = true
        return label
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard let row = item as? Row else { return 24 }
        switch row.kind {
        case .section: return 32
        case .note: return Self.noteGap + ceil(Self.label(row).intrinsicContentSize.height) + 2 * Self.padding
        case .mention:
            let width = outlineView.bounds.width - 16 - Self.leading(row) - Self.trailing
            let label = Self.label(row)
            label.preferredMaxLayoutWidth = max(width, 60)
            return ceil(label.intrinsicContentSize.height) + 2 * Self.padding
        }
    }

    func outlineViewColumnDidResize(_ notification: Notification) {
        let rows = (0..<outlineView.numberOfRows).filter { if case .mention = (outlineView.item(atRow: $0) as? Row)?.kind { true } else { false } }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            outlineView.noteHeightOfRows(withIndexesChanged: IndexSet(rows))
        }
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let row = item as? Row else { return nil }
        let label = Self.label(row)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let cell = NSTableCellView()
        cell.addSubview(label)
        if !row.isSection { cell.toolTip = row.url.map { $0.lastPathComponent } }
        let top: NSLayoutConstraint = if case .mention = row.kind { label.topAnchor.constraint(equalTo: cell.topAnchor, constant: Self.padding) }
            else { label.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: row.isSection ? -7 : -Self.padding) }
        NSLayoutConstraint.activate([
            top,
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Self.leading(row)),
            label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -Self.trailing),
        ])
        return cell
    }

    // MARK: Opening

    /// A click or Return, not the arrow keys: opening a note shows its own
    /// links here instead.
    @objc private func rowClicked() {
        let index = outlineView.clickedRow
        guard let row = outlineView.item(atRow: index) as? Row else { return }
        if row.isSection {
            if outlineView.isItemExpanded(row) { outlineView.collapseItem(row) } else { outlineView.expandItem(row) }
        } else { open(index) }
    }

    private func open(_ index: Int) { opener(of: index)?(.currentTab) }

    private func opener(of index: Int) -> (@MainActor (PanesController.Destination) -> Void)? {
        guard let row = outlineView.item(atRow: index) as? Row, let url = row.url else { return nil }
        return { [weak self] in self?.onOpen?(url, row.line, $0) }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if let open = opener(of: outlineView.clickedRow) { menu.addOpenItems(open) }
    }

    /// For tests.
    func select(_ rows: IndexSet) { outlineView.selectRowIndexes(rows, byExtendingSelection: false) }

    var summary: String {
        "\(nameLabel.stringValue) \(messageLabel.stringValue) marked=\(marked ?? "none") \((0..<outlineView.numberOfRows).map { (outlineView.item(atRow: $0) as? Row).map { "\($0.title)\($0.line.map { ":\($0)" } ?? "")" } ?? "" })"
    }
}
