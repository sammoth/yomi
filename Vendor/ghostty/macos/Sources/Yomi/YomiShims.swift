// Yomi additions to the vendored Ghostty (not part of upstream).
//
// These stand in for pieces of Ghostty's macOS app (AppDelegate, window
// controllers, ...) that the reused `Ghostty/` Swift code refers to, so that
// code compiles inside Yomi with as few edits as possible. Edits made to
// upstream files are marked with `// Yomi:`.
import Foundation
import AppKit

/// Ghostty's main window class. Yomi never creates one; Ghostty's helpers
/// only check `window as? TerminalWindow`.
class TerminalWindow: NSWindow {
    func isTabBar(_ childViewController: NSTitlebarAccessoryViewController) -> Bool { false }
}

class HiddenTitlebarTerminalWindow: TerminalWindow {}

/// Ghostty's window controller (tabs, splits, command palette). Yomi hosts
/// terminals in its own windows, so `as? BaseTerminalController` casts in
/// Ghostty's code always fail; these members exist only so it compiles.
class BaseTerminalController: NSWindowController {
    var surfaceTree = SplitTree<Ghostty.SurfaceView>()
    var focusedSurface: Ghostty.SurfaceView? { nil }
    var commandPaletteIsShowing: Bool { false }
    var focusFollowsMouse: Bool { false }
    var titleOverride: String?
    func promptTabTitle() {}
    func toggleBackgroundOpacity() {}
    @objc func changeTabTitle(_ sender: Any?) {}
}

import os

/// Ghostty's app delegate, as seen by the reused Ghostty code: it reaches
/// the shared Ghostty app and config with `NSApp.delegate as? AppDelegate`.
/// Yomi's own app delegate subclasses this, so those lookups work. The
/// window, tab and quick-terminal hooks do nothing in Yomi.
open class AppDelegate: NSObject, NSApplicationDelegate {
    static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Yomi", category: "ghostty")

    /// Ghostty's app (core plus config, read from the user's Ghostty
    /// config file), created on first use.
    lazy var ghostty = Ghostty.App()
    lazy var undoManager = ExpiringUndoManager()

    public override init() { super.init() }

    func checkForUpdates(_ sender: Any?) {}
    func closeAllWindows(_ sender: Any?) {}
    func toggleVisibility(_ sender: Any?) {}
    func toggleQuickTerminal(_ sender: Any?) {}
    func syncFloatOnTopMenu(_ window: NSWindow) {}
    func setSecureInput(_ mode: Ghostty.SetSecureInput) {}
    /// Ghostty asks this before running one of its own key bindings: if a
    /// menu item has the same shortcut, the menu wins (as in Ghostty's app).
    /// So Yomi's shortcuts (Cmd-E for Neovim mode, which Ghostty binds to
    /// "use selection for find") work while the terminal has focus. Copy and
    /// paste reach the terminal through the menu's responder chain.
    @MainActor func performGhosttyBindingMenuKeyEquivalent(with event: NSEvent) -> Bool {
        let handled = NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
        if ProcessInfo.processInfo.environment["YOMI_DEBUG"] != nil {
            func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) } }
            let key = event.charactersIgnoringModifiers ?? ""
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            let match = NSApp.mainMenu.map(items)?.first { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == flags }
            NSLog("Yomi: Ghostty binding \(key) offered to the menu: handled=\(handled) item=\(match?.title ?? "none")")
        }
        return handled
    }
}

/// Ghostty's normal terminal window controller; see BaseTerminalController.
class TerminalController: BaseTerminalController {
    func resizeWindow(_ surfaceView: Ghostty.SurfaceView, to size: NSSize) -> Bool { false }
}

/// From Ghostty's window restoration (TerminalRestorable.swift), which Yomi
/// doesn't use; the surface's decoder throws it.
enum TerminalRestoreError: Error {
    case delegateInvalid
    case identifierUnknown
    case stateDecodeFailed
    case windowDidNotLoad
}
