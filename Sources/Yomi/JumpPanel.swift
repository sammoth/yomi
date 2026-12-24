import AppKit
import YomiCore

/// ⌘P: type part of a note's name, Return opens it. Covers the panes, with a
/// box near the top; clicking elsewhere or Escape closes it.
@MainActor
final class JumpPanel: NSView, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    var onPick: ((URL, PanesController.Destination) -> Void)?
    /// Closed without picking anything.
    var onCancel: (() -> Void)?

    private let jump: NoteJump
    private var matches: [NoteJump.Match] = []
    private let box = NSView()
    private let field = NSTextField()
    private let table = NSTableView()
    private let empty = NSTextField(labelWithString: "No matching notes")
    private var tableHeight: NSLayoutConstraint!
    private var isClosing = false
    private static let rowHeight: CGFloat = 40

    /// `entries` in the order to offer them before anything is typed. They're
    /// all in the notes folder called `folder`, if that isn't nil.
    init(entries: [NoteEntry], place: (NoteEntry) -> String, folder: String?) {
        jump = NoteJump(entries, place: place)
        super.init(frame: .zero)

        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor(white: 0.09, alpha: 1).cgColor
        box.layer?.borderColor = NSColor(white: 1, alpha: 0.25).cgColor
        box.layer?.borderWidth = 1
        box.translatesAutoresizingMaskIntoConstraints = false
        addSubview(box)

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 17)
        field.placeholderString = folder.map { "Go to note in \($0)" } ?? "Go to note"
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = self

        let line = NSBox()
        line.boxType = .custom
        line.borderWidth = 0
        line.fillColor = Theme.separator

        table.style = .plain
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = .zero
        table.refusesFirstResponder = true
        table.addTableColumn(NSTableColumn(identifier: .init("note")))
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.themeScrollers(track: NSColor(white: 0.09, alpha: 1))
        scroll.automaticallyAdjustsContentInsets = false

        empty.textColor = .secondaryLabelColor
        for view in [field, line, scroll, empty] {
            view.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(view)
        }
        tableHeight = scroll.heightAnchor.constraint(equalToConstant: Self.rowHeight)
        tableHeight.priority = .defaultHigh
        let width = box.widthAnchor.constraint(equalToConstant: 560)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            width, tableHeight,
            box.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -32),
            box.centerXAnchor.constraint(equalTo: centerXAnchor),
            box.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 48),
            box.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -16),
            field.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
            field.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
            field.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
            line.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 12),
            line.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 1),
            line.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -1),
            line.heightAnchor.constraint(equalToConstant: 1),
            scroll.topAnchor.constraint(equalTo: line.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: line.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: line.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -1),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            empty.leadingAnchor.constraint(equalTo: field.leadingAnchor),
        ])
        update()
    }

    required init?(coder: NSCoder) { fatalError() }

    func focus() { window?.makeFirstResponder(field) }

    private func update() {
        matches = jump.matches(field.stringValue)
        table.reloadData()
        empty.isHidden = !matches.isEmpty
        tableHeight.constant = Self.rowHeight * CGFloat(min(max(matches.count, 1), 10))
        if !matches.isEmpty { select(0) }
    }

    private func select(_ row: Int) {
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    private func move(_ by: Int) {
        guard !matches.isEmpty else { return }
        select(min(max(table.selectedRow + by, 0), matches.count - 1))
    }

    private func pick(_ destination: PanesController.Destination) {
        guard matches.indices.contains(table.selectedRow) else { return }
        let url = matches[table.selectedRow].entry.url
        close()
        onPick?(url, destination)
    }

    func cancel() {
        guard !isClosing else { return }
        close()
        onCancel?()
    }

    private func close() {
        isClosing = true
        removeFromSuperview()
    }

    // MARK: Keys and clicks

    func controlTextDidChange(_ notification: Notification) { update() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(moveDown(_:)): move(1)
        case #selector(moveUp(_:)): move(-1)
        case #selector(scrollPageDown(_:)), #selector(pageDown(_:)): move(9)
        case #selector(scrollPageUp(_:)), #selector(pageUp(_:)): move(-9)
        case #selector(insertNewline(_:)): pick(.currentTab)
        case #selector(cancelOperation(_:)): cancel()
        case #selector(insertTab(_:)), #selector(insertBacktab(_:)): break
        default: return false
        }
        return true
    }

    /// Focus went elsewhere, to the sidebar say.
    func controlTextDidEndEditing(_ notification: Notification) {
        guard !isClosing else { return }
        isClosing = true
        // Not now: taking the field away while focus is moving loses the
        // click that moved it.
        DispatchQueue.main.async { self.close() }
    }

    /// ⌘Return opens in a new tab, ⌥⌘Return to the right.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 36 || event.keyCode == 76, flags == .command || flags == [.command, .option] {
            pick(flags == .command ? .newTab : .rightPane)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if !box.frame.contains(convert(event.locationInWindow, from: nil)) { cancel() }
    }

    @objc private func rowClicked() {
        guard table.clickedRow >= 0 else { return }
        select(table.clickedRow)
        pick(NSApp.currentEvent.flatMap { .init($0.modifierFlags) } ?? .currentTab)
    }

    // MARK: Rows

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { Row() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let match = matches[row]
        let name = NSTextField(labelWithAttributedString: Self.text(NoteJump.name(of: match.entry), bold: match.name,
                                                                    size: 13, color: Theme.text))
        // Then its title, if that says something else, and its folder.
        let detail = NSMutableAttributedString()
        if !match.entry.title.isEmpty, match.entry.title != match.entry.stem {
            detail.append(Self.text(match.entry.title, bold: match.title, size: 11, color: Theme.mutedText))
        }
        if !match.place.isEmpty {
            if detail.length > 0 { detail.append(Self.text("  ·  ", bold: [], size: 11, color: Theme.mutedText)) }
            detail.append(Self.text(match.place, bold: match.folder, size: 11, color: Theme.mutedText))
        }
        let stack = NSStackView(views: [name, NSTextField(labelWithAttributedString: detail)])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 1
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 13, bottom: 0, right: 13)
        for label in stack.views {
            (label as? NSTextField)?.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        return stack
    }

    /// The matched letters stand out: bright and bold.
    private static func text(_ string: String, bold offsets: [Int], size: CGFloat, color: NSColor) -> NSAttributedString {
        let out = NSMutableAttributedString(string: string, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: color])
        for offset in offsets {
            let index = string.index(string.startIndex, offsetBy: offset)
            out.addAttributes([.font: NSFont.systemFont(ofSize: size, weight: .bold), .foregroundColor: NSColor.white],
                              range: NSRange(index...index, in: string))
        }
        return out
    }

    /// The selection as in the sidebar, bright though the text field has focus.
    private final class Row: NSTableRowView {
        override func drawSelection(in dirtyRect: NSRect) {
            Theme.selection.setFill()
            bounds.fill(using: .sourceOver)
        }
        override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    }
}
