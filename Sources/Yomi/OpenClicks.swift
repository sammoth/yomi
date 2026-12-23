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
    /// Shows what it opens, near a point in the window. Nil if it can't.
    var preview: (@MainActor (NSPoint) -> LinkPreview?)?
    /// Shows that the mouse button is down on it, or no longer is. Views do
    /// that themselves for the clicks they get.
    var showPress: (@MainActor (Bool) -> Void)?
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
    var rowPreviewer: ((Int, NSPoint) -> LinkPreview?)? { get }
    /// Whether clicking a row does something.
    func isClickable(row: Int) -> Bool
    var rowPointer: RowPointer { get }
}

extension OpensRows {
    var rowPreviewer: ((Int, NSPoint) -> LinkPreview?)? { nil }
    func isClickable(row: Int) -> Bool { true }

    func openTarget(at event: NSEvent) -> OpenTarget? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0, let open = rowOpener?(row) else { return nil }
        return OpenTarget(id: [ObjectIdentifier(self), row] as [AnyHashable], open: open,
                          preview: rowPreviewer.map { previewer in { previewer(row, $0) } },
                          showPress: { [weak self] in
                              if $0 { self?.rowPointer.press(at: event.locationInWindow) } else { self?.rowPointer.letGo() }
                          })
    }
}

/// Clicks that open something elsewhere than in the current tab. They're
/// taken before the views get them, which would select text or rows, or show
/// a menu for ⌃. It counts when the button is let go where it was pressed.
///
/// Holding the button down on a link shows what it goes to. The view only gets
/// the click once it's clear that it isn't that.
@MainActor
enum OpenClicks {
    private static var monitor: Any?
    private static var pressed: (id: AnyHashable, button: Int, destination: PanesController.Destination)?
    /// Ends the look of what the button is down on.
    private static var endPress: (@MainActor () -> Void)?

    private static func showPress(on target: OpenTarget) {
        endPress?()
        endPress = nil
        guard let show = target.showPress else { return }
        show(true)
        endPress = { show(false) }
    }

    private static func letGo() {
        endPress?()
        endPress = nil
    }

    static func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .otherMouseDown, .otherMouseUp]) { event in
            MainActor.assumeIsolated { holds(event) || takes(event) } ? nil : event
        }
        // The button may be let go in another app.
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                endHold()
                pressed = nil
                letGo()
            }
        }
    }

    // MARK: Holding

    private static let holdTime: TimeInterval = 0.45
    /// The button is down on a link, and what's shown for it.
    private static var held: (down: NSEvent, timer: Timer, preview: LinkPreview?)?
    private static var isPassingOn = false

    private static func endHold() {
        guard held != nil else { return }
        letGo()
        held?.timer.invalidate()
        held?.preview?.close()
        held = nil
    }

    private static func holds(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown:
            endHold()
            guard !isPassingOn, event.clickCount == 1, event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
                  let target = target(at: event), let preview = target.preview else { return false }
            let timer = Timer(timeInterval: holdTime, repeats: false) { _ in
                MainActor.assumeIsolated { held?.preview = preview(event.locationInWindow) }
            }
            RunLoop.main.add(timer, forMode: .common)
            held = (event, timer, nil)
            showPress(on: target)
            return true
        case .leftMouseDragged, .leftMouseUp:
            guard let held else { return false }
            if held.preview != nil {
                if event.type == .leftMouseUp { endHold() }
                return true
            }
            let (from, to) = (held.down.locationInWindow, event.locationInWindow)
            // Hands shake a little.
            if event.type == .leftMouseDragged, hypot(to.x - from.x, to.y - from.y) < 4 { return true }
            endHold()
            // Views follow the mouse from the press on, taking the next
            // events themselves.
            NSApp.postEvent(event, atStart: true)
            isPassingOn = true
            NSApp.sendEvent(held.down)
            isPassingOn = false
            return true
        default:
            return false
        }
    }

    // MARK: Opening elsewhere

    private static func takes(_ event: NSEvent) -> Bool {
        if event.type == .leftMouseDown || event.type == .otherMouseDown {
            pressed = nil
            guard event.type == .leftMouseDown || event.isMiddleButton,
                  let destination = PanesController.Destination(event.modifierFlags, isMiddle: event.isMiddleButton),
                  let target = target(at: event) else { return false }
            pressed = (target.id, event.buttonNumber, destination)
            showPress(on: target)
            return true
        }
        guard let pressed, pressed.button == event.buttonNumber else { return false }
        self.pressed = nil
        letGo()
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
