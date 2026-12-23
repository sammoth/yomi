import AppKit

extension PanesController.Destination {
    /// Where a click with these keys held opens a note: ⌘ in a new tab, ⇧⌘ in
    /// a new window, ⌃⌘ to the right. The middle button is for a new tab too.
    /// Nil for an ordinary click.
    init?(_ flags: NSEvent.ModifierFlags, isMiddle: Bool = false) {
        switch flags.intersection([.command, .option, .control, .shift]) {
        case _ where isMiddle: self = .newTab
        case .command: self = .newTab
        case [.command, .shift]: self = .newWindow
        case [.command, .control]: self = .rightPane
        default: return nil
        }
    }
}

/// A row or a link under the mouse that can open somewhere else.
struct OpenTarget {
    /// Tells it from others, between pressing the button and letting go.
    let id: AnyHashable
    let open: @MainActor (PanesController.Destination) -> Void
}

/// A view with some in it.
@MainActor
protocol HasOpenTargets: NSView {
    func openTarget(at event: NSEvent) -> OpenTarget?
}

/// A table whose rows can.
@MainActor
protocol OpensRows: NSTableView, HasOpenTargets {
    /// Opens a row, if it's of the kind that does.
    var rowOpener: ((Int) -> (@MainActor (PanesController.Destination) -> Void)?)? { get }
}

extension OpensRows {
    func openTarget(at event: NSEvent) -> OpenTarget? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0, let open = rowOpener?(row) else { return nil }
        return OpenTarget(id: [ObjectIdentifier(self), row] as [AnyHashable], open: open)
    }
}

/// Clicks that open something elsewhere than in the current tab. They're
/// taken before the views get them, which would select text or rows, or show
/// a menu for ⌃. It counts when the button is let go where it was pressed.
@MainActor
enum OpenClicks {
    private static var monitor: Any?
    private static var pressed: (id: AnyHashable, button: Int, destination: PanesController.Destination)?

    static func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .otherMouseDown, .otherMouseUp]) { event in
            MainActor.assumeIsolated { takes(event) } ? nil : event
        }
    }

    private static func takes(_ event: NSEvent) -> Bool {
        if event.type == .leftMouseDown || event.type == .otherMouseDown {
            pressed = nil
            guard event.type == .leftMouseDown || event.isMiddleButton,
                  let destination = PanesController.Destination(event.modifierFlags, isMiddle: event.isMiddleButton),
                  let target = target(at: event) else { return false }
            pressed = (target.id, event.buttonNumber, destination)
            return true
        }
        guard let pressed, pressed.button == event.buttonNumber else { return false }
        self.pressed = nil
        if let target = target(at: event), target.id == pressed.id {
            let window = event.window
            // Not while the event is still being handled.
            DispatchQueue.main.async {
                // As any click would have.
                if NSApp.isActive, let window, !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
                target.open(pressed.destination)
            }
        }
        return true
    }

    private static func target(at event: NSEvent) -> OpenTarget? {
        guard let content = event.window?.contentView, let frame = content.superview else { return nil }
        var view = frame.hitTest(frame.convert(event.locationInWindow, from: nil))
        while let current = view {
            if let textView = current as? NSTextView { return PathLinks.openTarget(at: event, in: textView) }
            if let current = current as? HasOpenTargets { return current.openTarget(at: event) }
            view = current.superview
        }
        return nil
    }
}

extension NSMenu {
    /// The same as those clicks.
    @MainActor
    func addOpenItems(at index: Int? = nil, _ open: @escaping @MainActor (PanesController.Destination) -> Void) {
        let items = [("Open in New Tab", PanesController.Destination.newTab), ("Open in New Window", .newWindow), ("Open to the Right", .rightPane)]
        for (i, (title, destination)) in items.enumerated() {
            insertItem(ActionMenuItem(title) { MainActor.assumeIsolated { open(destination) } }, at: (index ?? numberOfItems - i) + i)
        }
    }
}
