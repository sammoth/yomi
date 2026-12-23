import AppKit

/// Highlights the row of a table that's under the pointer, and the one the
/// mouse button is down on. Rows that do nothing when clicked are left alone.
final class RowPointer: NSResponder {
    private unowned let table: NSTableView & OpensRows
    private weak var hovered: FlatRowView? {
        didSet {
            guard hovered !== oldValue else { return }
            oldValue?.isHovered = false
            hovered?.isHovered = true
        }
    }
    private weak var pressed: FlatRowView? {
        didSet {
            guard pressed !== oldValue else { return }
            oldValue?.isPressed = false
            pressed?.isPressed = true
        }
    }
    private weak var clipView: NSView?
    private var willUpdate = false

    init(_ table: NSTableView & OpensRows) {
        self.table = table
        super.init()
        table.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowChanged), name: name, object: nil)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) { update() }
    override func mouseMoved(with event: NSEvent) { update() }
    override func mouseExited(with event: NSEvent) { hovered = nil }
    @objc private func windowChanged(_ notification: Notification) {
        if notification.object as? NSWindow === table.window { update() }
    }
    @objc private func scrolled() { update() }

    /// Rows came or went, so another may be under the pointer.
    func rowsChanged() {
        guard !willUpdate else { return }
        willUpdate = true
        // Once they're all in place.
        DispatchQueue.main.async { [weak self] in
            self?.willUpdate = false
            self?.update()
        }
    }

    func update() {
        if clipView !== table.superview {
            NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
            clipView = table.superview
            if let clipView { NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clipView) }
        }
        guard let window = table.window, window.isKeyWindow, let frame = window.contentView?.superview,
              // Something is being dragged.
              NSEvent.pressedMouseButtons & 1 == 0 else { return hovered = nil }
        let point = window.mouseLocationOutsideOfEventStream
        // Not through what may be on top of the list.
        guard frame.hitTest(frame.convert(point, from: nil))?.isDescendant(of: table) == true else { return hovered = nil }
        hovered = rowView(at: point)
    }

    private func rowView(at point: NSPoint) -> FlatRowView? {
        let row = table.row(at: table.convert(point, from: nil))
        guard row >= 0, table.isClickable(row: row) else { return nil }
        return table.rowView(atRow: row, makeIfNecessary: false) as? FlatRowView
    }

    func press(at point: NSPoint) { pressed = rowView(at: point) }
    func letGo() {
        pressed = nil
        rowsChanged()
    }

    /// For the table's own handling of a click, which returns when the button
    /// goes up or a drag starts.
    func click(_ event: NSEvent, _ handle: (NSEvent) -> Void) {
        press(at: event.locationInWindow)
        handle(event)
        letGo()
    }
}
