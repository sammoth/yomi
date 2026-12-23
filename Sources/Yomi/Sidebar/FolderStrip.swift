import AppKit
import YomiCore

extension FolderColor {
    var color: NSColor {
        let value = Int(hex.dropFirst(), radix: 16) ?? 0
        func channel(_ shift: Int) -> CGFloat { CGFloat(value >> shift & 0xFF) / 255 }
        return NSColor(srgbRed: channel(16), green: channel(8), blue: channel(0), alpha: 1)
    }

    /// A dot, for menus.
    var image: NSImage {
        NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            self.color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
    }
}

/// A menu item that calls back.
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, image: NSImage? = nil, isOn: Bool = false, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        self.image = image
        state = isOn ? .on : .off
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func run() { handler() }
}

extension NSMenu {
    /// Has new notes go in a folder, or not any more.
    @MainActor
    func addNewNotesItem(for folder: URL, title: String = "Use for New Notes", in workspace: Workspace) {
        let isOn = workspace.isForNewNotes(folder)
        addItem(ActionMenuItem(title, isOn: isOn) { [weak workspace] in workspace?.useForNewNotes(isOn ? nil : folder) })
    }

    /// What can be done with a notes folder, wherever it's shown.
    @MainActor
    func addItems(for folder: NotesFolder, in workspace: Workspace, actions: FileActions?) {
        // Colours only tell several apart.
        if workspace.folders.count > 1 {
            let colors = NSMenu()
            for color in FolderColor.allCases {
                colors.addItem(ActionMenuItem(color.rawValue.capitalized, image: color.image, isOn: folder.color == color) { [weak workspace, weak folder] in
                    if let folder { workspace?.setColor(color, of: folder) }
                })
            }
            let item = NSMenuItem(title: "Color", action: nil, keyEquivalent: "")
            item.submenu = colors
            addItem(item)
        }
        addNewNotesItem(for: folder.url, in: workspace)
        addItem(ActionMenuItem("Show in Finder") { [weak actions, weak folder] in if let folder { actions?.reveal(folder.url) } })
        addItem(ActionMenuItem("Remove from Sidebar") { [weak actions, weak folder] in if let folder { actions?.removeNotesFolder(folder) } })
    }
}

/// Above the list of notes when there are several notes folders: a button for
/// each, which limits the list to its notes, and one for all of them. Scrolls
/// sideways when they don't fit.
@MainActor
final class FolderStrip: NSScrollView {
    /// The user picked a folder, or nil for all.
    var onPick: ((NotesFolder?) -> Void)?
    /// The menu for a folder's button.
    var menuForFolder: ((NotesFolder) -> NSMenu)?

    private let stack = NSStackView()

    init() {
        super.init(frame: .zero)
        drawsBackground = false
        hasHorizontalScroller = false
        hasVerticalScroller = false
        verticalScrollElasticity = .none
        automaticallyAdjustsContentInsets = false
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        documentView = stack
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor),
            stack.heightAnchor.constraint(equalToConstant: 22),
            heightAnchor.constraint(equalToConstant: 22),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// What's on the buttons, so they're only made again when it changes.
    private var shown: [String] = []

    func show(_ folders: [NotesFolder], selected: NotesFolder?) {
        let new = folders.map { "\($0.url.path)\n\($0.name)\n\($0.color?.rawValue ?? "")\n\($0.isMissing)\n\($0 === selected)" }
        guard new != shown else { return }
        shown = new
        let all = Chip("All", color: nil, isSelected: selected == nil) { [weak self] in self?.onPick?(nil) }
        all.toolTip = "Notes in all folders"
        let chips = folders.map { folder in
            let isSelected = folder === selected
            // Again goes back to all of them.
            let chip = Chip(folder.name, color: folder.color?.color, isSelected: isSelected) { [weak self, weak folder] in self?.onPick?(isSelected ? nil : folder) }
            chip.toolTip = folder.isMissing ? "\(folder.url.path) isn\u{2019}t available now" : folder.url.path
            chip.alphaValue = folder.isMissing ? 0.45 : 1
            chip.menuProvider = { [weak self, weak folder] in folder.flatMap { self?.menuForFolder?($0) } }
            return chip
        }
        stack.setViews([all] + chips, in: .leading)
        layoutSubtreeIfNeeded()
        if let chip = (chips.first { $0.state == .on }) { chip.scrollToVisible(chip.bounds) }
    }

    private final class Chip: NSButton {
        private static let labelFont = NSFont.systemFont(ofSize: 11, weight: .medium)
        private static let maxLabelWidth: CGFloat = 140
        private let dot: NSColor?
        private let pressed: () -> Void
        var menuProvider: (() -> NSMenu?)?

        init(_ title: String, color: NSColor?, isSelected: Bool, pressed: @escaping () -> Void) {
            dot = color
            self.pressed = pressed
            super.init(frame: .zero)
            self.title = title
            setButtonType(.onOff)
            isBordered = false
            state = isSelected ? .on : .off
            target = self
            action = #selector(press)
            setAccessibilityLabel(title)
            // The keyboard stays where it is.
            refusesFirstResponder = true
        }

        required init?(coder: NSCoder) { fatalError() }

        private var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }

        /// Also when it's made under a pointer that doesn't move.
        func updateHover() {
            isHovered = window.map { $0.isKeyWindow && visibleRect.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if trackingAreas.isEmpty {
                addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
            }
            updateHover()
        }

        override func mouseEntered(with event: NSEvent) { isHovered = true }
        override func mouseExited(with event: NSEvent) { isHovered = false }

        @objc private func press() {
            // Until the strip is drawn again, whatever that shows.
            state = state == .on ? .off : .on
            pressed()
        }

        private var labelX: CGFloat { dot == nil ? 8 : 20 }

        private var label: NSAttributedString {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingMiddle
            return NSAttributedString(string: title, attributes: [
                .font: Self.labelFont, .foregroundColor: state == .on ? Theme.text : Theme.mutedText, .paragraphStyle: paragraph])
        }

        override var intrinsicContentSize: NSSize {
            NSSize(width: labelX + min(ceil(label.size().width) + 1, Self.maxLabelWidth) + 8, height: 22)
        }

        override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }

        override func draw(_ dirtyRect: NSRect) {
            let fills = [state == .on ? Theme.selection : nil, isHighlighted ? Theme.press : isHovered ? Theme.hover : nil]
            for fill in fills.compactMap({ $0 }) {
                fill.setFill()
                NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
            }
            if let dot {
                dot.setFill()
                NSBezierPath(ovalIn: NSRect(x: 8, y: bounds.midY - 3.5, width: 7, height: 7)).fill()
            }
            let height = ceil(label.size().height)
            label.draw(in: NSRect(x: labelX, y: (bounds.height - height) / 2, width: bounds.width - labelX - 7, height: height))
        }
    }
}
