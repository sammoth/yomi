import AppKit
import SwiftUI

extension NSEvent {
    var isMiddleButton: Bool { buttonNumber == 2 }
}

/// Lies behind a tab and takes middle clicks on it. SwiftUI's views would get
/// them otherwise, and do nothing.
struct TabMiddleClick: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) { view.action = action }
    static func dismantleNSView(_ view: Catcher, coordinator: ()) { view.stop() }

    final class Catcher: NSView {
        var action: (() -> Void)?
        private var monitor: Any?
        private var isPressed = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .otherMouseUp]) { [weak self] event in
                MainActor.assumeIsolated { self?.takes(event) == true } ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func takes(_ event: NSEvent) -> Bool {
            guard event.isMiddleButton, let window, event.window === window else { return false }
            // Not where it's scrolled out of the tab bar. (What's visible can
            // be larger than the view, which doesn't clip.)
            let isInside = !isHiddenOrHasHiddenAncestor && visibleRect.intersection(bounds).contains(convert(event.locationInWindow, from: nil))
            if event.type == .otherMouseDown {
                isPressed = isInside
                return isInside
            }
            guard isPressed else { return false }
            isPressed = false
            // Not while the event is still being handled: this goes with it.
            if isInside { DispatchQueue.main.async { [action] in action?() } }
            return true
        }
    }
}
