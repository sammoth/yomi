import AppKit

extension NSWindow {
    /// On screen as far as AppKit is concerned, but fully transparent and
    /// ignoring the real mouse, so running the tests doesn't disturb whoever
    /// is using the computer.
    func orderFrontInvisibly() {
        alphaValue = 0
        ignoresMouseEvents = true
        makeKeyAndOrderFront(nil)
    }
}
