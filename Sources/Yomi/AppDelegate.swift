import AppKit
import GhosttyUI
import YomiCore

@MainActor
/// Subclasses Ghostty's app delegate, so Ghostty's terminal code finds its
/// shared app and config through `NSApp.delegate`.
final class AppDelegate: GhosttyUI.AppDelegate, NSMenuItemValidation {
    let workspace = Workspace()
    private(set) lazy var windows = AppWindows(workspace: workspace)
    private var commands: CommandServer?
    /// Started by the `yomi` command, not by the user: stays behind.
    private let isInBackground = ProcessInfo.processInfo.environment["YOMI_BACKGROUND"] != nil
    /// Folders from the command line, if any: opened besides the last ones.
    var initialFolders: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // An SwiftPM executable isn't an app bundle; ask to be a regular app.
        NSApp.setActivationPolicy(.regular)
        // Always dark: the window is black (see Theme).
        NSApp.appearance = NSAppearance(named: .darkAqua)
        // Yomi has tabs of its own.
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.mainMenu = MainMenu.build()

        windows.layoutDefaults = .standard
        AutoCommitter.keepSettings(for: Workspace.lastFolders)
        let last = Workspace.lastFolders
        if !last.isEmpty { workspace.open(last) }
        var problems: [Error] = []
        for folder in initialFolders {
            do { try workspace.add(folder) } catch { problems.append(error) }
        }
        windows.restoreLayout()
        commands = CommandServer(windows: windows)
        if isInBackground { return }
        NSApp.activate()
        problems.forEach { NSAlert(error: $0).runModal() }
        if workspace.folders.isEmpty { openFolder(nil) }
    }

    /// Stays open, as Notes and Mail do. The Dock icon, a menu command or
    /// `yomi` brings the last window back as it was.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillResignActive(_ notification: Notification) {
        windows.saveLayout()
        workspace.flushDocuments()
    }

    /// Quitting would lose edits that couldn't be saved.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if windows.mayQuit() { return .terminateNow }
        // To see to them in.
        if windows.all.isEmpty { windows.restoreLayout() }
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        commands?.stop()
        windows.stop()
    }

    /// The Dock icon was clicked.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard windows.all.isEmpty else { return true }
        windows.restoreLayout()
        return false
    }

    @objc func newWindow(_ sender: Any?) {
        if windows.all.isEmpty { windows.restoreLayout() } else { windows.open(from: windows.front) }
    }

    @objc func showSettings(_ sender: Any?) {
        SettingsWindowController.shared.showWindow(nil)
    }

    /// ⌘W in a window without tabs (Settings).
    @objc func closeTab(_ sender: Any?) { NSApp.keyWindow?.performClose(sender) }

    // MARK: With no window open

    // These are the window's own, and only come here when it isn't there.
    @objc func newTab(_ sender: Any?) { windows.restore(andDo: #selector(MainWindowController.newTab(_:)), sender) }
    @objc func newNote(_ sender: Any?) { windows.restore(andDo: #selector(MainWindowController.newNote(_:)), sender) }
    @objc func newNoteFromClipboard(_ sender: Any?) { windows.restore(andDo: #selector(MainWindowController.newNoteFromClipboard(_:)), sender) }
    @objc func newPlainTextNote(_ sender: Any?) { windows.restore(andDo: #selector(MainWindowController.newPlainTextNote(_:)), sender) }
    @objc func newRichTextNote(_ sender: Any?) { windows.restore(andDo: #selector(MainWindowController.newRichTextNote(_:)), sender) }
    @objc func newDiagram(_ sender: Any?) { windows.restore(andDo: #selector(MainWindowController.newDiagram(_:)), sender) }
    @objc func newFolder(_ sender: Any?) { windows.restore(andDo: #selector(MainWindowController.newFolder(_:)), sender) }
    @objc func goToNote(_ sender: Any?) { windows.restore(andDo: #selector(MainWindowController.goToNote(_:)), sender) }
    @objc func searchAllNotes(_ sender: Any?) { windows.restore(andDo: #selector(MainWindowController.searchAllNotes(_:)), sender) }
    @objc func newSearchTab(_ sender: Any?) { windows.restore(andDo: #selector(MainWindowController.newSearchTab(_:)), sender) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(closeTab(_:)):
            return NSApp.keyWindow != nil
        case #selector(newNoteFromClipboard(_:)):
            return windows.all.isEmpty && !workspace.folders.isEmpty && ClipboardNote.isAvailable
        case #selector(newTab(_:)),
             #selector(newNote(_:)),
             #selector(newPlainTextNote(_:)),
             #selector(newRichTextNote(_:)),
             #selector(newDiagram(_:)),
             #selector(newFolder(_:)),
             #selector(goToNote(_:)),
             #selector(searchAllNotes(_:)),
             #selector(newSearchTab(_:)):
            // Not with only Settings in front of a window.
            return windows.all.isEmpty && !workspace.folders.isEmpty
        default:
            return true
        }
    }

    // MARK: Folder

    /// In place of those that are open.
    @objc func openFolder(_ sender: Any?) {
        let urls = chooseFolders(prompt: "Open Folder", message: "Choose the folder that holds your notes. It opens instead of any that are open now.")
        if !urls.isEmpty { windows.open(folders: urls) }
    }

    @objc func addFolder(_ sender: Any?) {
        add(chooseFolders(prompt: "Add Folder", message: "Choose another folder of notes to open alongside."))
    }

    private func chooseFolders(prompt: String, message: String) -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = prompt
        panel.message = message
        panel.directoryURL = workspace.folders.first?.url
        return panel.runModal() == .OK ? panel.urls : []
    }

    private func add(_ urls: [URL]) {
        // First: with another folder, it's another set of windows.
        if !urls.isEmpty, windows.all.isEmpty { windows.restoreLayout() }
        do { try urls.forEach(windows.add(folder:)) } catch { NSAlert(error: error).runModal() }
    }

    /// Dropped on the Dock icon, say.
    func application(_ application: NSApplication, open urls: [URL]) {
        let folders = urls.filter(NotesFolder.exists)
        if !folders.isEmpty { add(folders) }
    }
}

/// The menu bar, built in code. Actions with no target go up the responder
/// chain to the focused text view, the window controller, then here.
@MainActor
enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()

        let app = submenu(in: main, title: "Yomi")
        app.addItem(withTitle: "About Yomi", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Settings…", action: #selector(AppDelegate.showSettings(_:)), keyEquivalent: ",")
        app.addItem(.separator())
        let services = NSMenu()
        app.addItem(withTitle: "Services", action: nil, keyEquivalent: "").submenu = services
        NSApp.servicesMenu = services
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Yomi", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Yomi", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = submenu(in: main, title: "File")
        file.addItem(withTitle: "New Tab", action: #selector(MainWindowController.newTab(_:)), keyEquivalent: "t")
        file.addItem(item("New Window", #selector(AppDelegate.newWindow(_:)), "n", [.command, .option]))
        file.addItem(withTitle: "New Note", action: #selector(MainWindowController.newNote(_:)), keyEquivalent: "n")
        file.addItem(item("New Note from Clipboard", #selector(MainWindowController.newNoteFromClipboard(_:)), "n", [.command, .shift]))
        file.addItem(withTitle: "New Plain Text Note", action: #selector(MainWindowController.newPlainTextNote(_:)), keyEquivalent: "")
        file.addItem(withTitle: "New Rich Text Note", action: #selector(MainWindowController.newRichTextNote(_:)), keyEquivalent: "")
        file.addItem(withTitle: "New Diagram", action: #selector(MainWindowController.newDiagram(_:)), keyEquivalent: "")
        file.addItem(withTitle: "New Folder", action: #selector(MainWindowController.newFolder(_:)), keyEquivalent: "")
        file.addItem(withTitle: "Open Folder…", action: #selector(AppDelegate.openFolder(_:)), keyEquivalent: "o")
        file.addItem(item("Add Folder…", #selector(AppDelegate.addFolder(_:)), "o", [.command, .shift]))
        file.addItem(withTitle: "Go to Note…", action: #selector(MainWindowController.goToNote(_:)), keyEquivalent: "p")
        file.addItem(.separator())
        file.addItem(withTitle: "Rename…", action: #selector(MainWindowController.renameCurrent(_:)), keyEquivalent: "")
        file.addItem(withTitle: "Move to Trash", action: #selector(MainWindowController.trashCurrent(_:)), keyEquivalent: "")
        file.addItem(item("Show in Finder", #selector(MainWindowController.revealInFinder(_:)), "r", [.command, .shift]))
        file.addItem(.separator())
        file.addItem(withTitle: "Close Tab", action: #selector(MainWindowController.closeTab(_:)), keyEquivalent: "w")
        file.addItem(item("Close Window", #selector(NSWindow.performClose(_:)), "w", [.command, .shift]))

        let edit = submenu(in: main, title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(item("Redo", Selector(("redo:")), "z", [.command, .shift]))
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(item("Copy Link to Selection", #selector(MainWindowController.copyLinkToSelection(_:)), "c", [.command, .control]))
        edit.addItem(item("Copy as Quote", #selector(MainWindowController.copyAsQuote(_:)), "c", [.command, .shift]))
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: "Insert Diagram", action: #selector(MainWindowController.insertDiagram(_:)), keyEquivalent: "")
        edit.addItem(.separator())
        let find = NSMenu(title: "Find")
        edit.addItem(withTitle: "Find", action: nil, keyEquivalent: "").submenu = find
        find.addItem(findItem("Find…", "f", .showFindInterface))
        find.addItem(findItem("Find Next", "g", .nextMatch))
        find.addItem(findItem("Find Previous", "G", .previousMatch))
        // ⇧⌘F rather than its usual ⌘E, which toggles Neovim mode.
        let useSelection = findItem("Use Selection for Find", "f", .setSearchString)
        useSelection.keyEquivalentModifierMask = [.command, .shift]
        find.addItem(useSelection)
        find.addItem(.separator())
        find.addItem(item("Search All Notes", #selector(MainWindowController.searchAllNotes(_:)), "f", [.command, .option]))
        find.addItem(item("New Search Tab", #selector(MainWindowController.newSearchTab(_:)), "f", [.command, .option, .shift]))
        find.addItem(item("Search in This Note", #selector(MainWindowController.searchInNote(_:)), "g", [.command, .option]))
        // No shortcut: Return in the search field does this.
        find.addItem(withTitle: "Show All Matches in Tab", action: #selector(MainWindowController.showSearchResults(_:)), keyEquivalent: "")
        // The text view handles these and shows their state; the toggles are
        // a setting shared by every text view (Settings.spelling).
        let spelling = NSMenu(title: "Spelling and Grammar")
        edit.addItem(withTitle: "Spelling and Grammar", action: nil, keyEquivalent: "").submenu = spelling
        spelling.addItem(withTitle: "Show Spelling and Grammar", action: #selector(NSText.showGuessPanel(_:)), keyEquivalent: ":")
        spelling.addItem(withTitle: "Check Document Now", action: #selector(NSText.checkSpelling(_:)), keyEquivalent: ";")
        spelling.addItem(.separator())
        spelling.addItem(withTitle: "Check Spelling While Typing", action: #selector(NSTextView.toggleContinuousSpellChecking(_:)), keyEquivalent: "")
        spelling.addItem(withTitle: "Check Grammar With Spelling", action: #selector(NSTextView.toggleGrammarChecking(_:)), keyEquivalent: "")
        spelling.addItem(withTitle: "Correct Spelling Automatically", action: #selector(NSTextView.toggleAutomaticSpellingCorrection(_:)), keyEquivalent: "")

        let view = submenu(in: main, title: "View")
        view.addItem(item("Notes as List", #selector(MainWindowController.showAsList(_:)), "1", [.command, .control]))
        view.addItem(item("Notes as Folders", #selector(MainWindowController.showAsFolders(_:)), "2", [.command, .control]))
        view.addItem(.separator())
        view.addItem(withTitle: "Edit in Neovim", action: #selector(MainWindowController.toggleNeovim(_:)), keyEquivalent: "e")
        view.addItem(item("Show Markdown Source", #selector(MainWindowController.toggleRawSource(_:)), "m", [.command, .shift]))
        view.addItem(.separator())
        view.addItem(withTitle: "Back", action: #selector(MainWindowController.goBack(_:)), keyEquivalent: "[")
        view.addItem(withTitle: "Forward", action: #selector(MainWindowController.goForward(_:)), keyEquivalent: "]")
        view.addItem(.separator())
        view.addItem(withTitle: "Split Right", action: #selector(MainWindowController.splitRight(_:)), keyEquivalent: "d")
        view.addItem(item("Split Down", #selector(MainWindowController.splitDown(_:)), "d", [.command, .shift]))
        let panes = NSMenu(title: "Go to Pane")
        view.addItem(withTitle: "Go to Pane", action: nil, keyEquivalent: "").submenu = panes
        func arrow(_ key: Int) -> String { String(UnicodeScalar(UInt32(key))!) }
        panes.addItem(item("Left", #selector(MainWindowController.focusPaneLeft(_:)), arrow(NSLeftArrowFunctionKey), [.command, .option]))
        panes.addItem(item("Right", #selector(MainWindowController.focusPaneRight(_:)), arrow(NSRightArrowFunctionKey), [.command, .option]))
        panes.addItem(item("Above", #selector(MainWindowController.focusPaneAbove(_:)), arrow(NSUpArrowFunctionKey), [.command, .option]))
        panes.addItem(item("Below", #selector(MainWindowController.focusPaneBelow(_:)), arrow(NSDownArrowFunctionKey), [.command, .option]))
        view.addItem(.separator())
        view.addItem(withTitle: "Actual Size", action: #selector(MainWindowController.makeTextStandardSize(_:)), keyEquivalent: "0")
        view.addItem(withTitle: "Zoom In", action: #selector(MainWindowController.makeTextLarger(_:)), keyEquivalent: "+")
        view.addItem(withTitle: "Zoom Out", action: #selector(MainWindowController.makeTextSmaller(_:)), keyEquivalent: "-")
        view.addItem(item("View Image", #selector(MainWindowController.viewImage(_:)), "i", [.command, .option]))
        view.addItem(.separator())
        view.addItem(item("Show Backlinks", #selector(MainWindowController.toggleBacklinks(_:)), "b", [.command, .shift]))
        view.addItem(item("Toggle Sidebar", #selector(MainWindowController.toggleNotesSidebar(_:)), "s", [.command, .control]))
        view.addItem(item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]))

        let git = submenu(in: main, title: "Git")
        git.addItem(withTitle: "Show History", action: #selector(MainWindowController.toggleHistory(_:)), keyEquivalent: "y")
        git.addItem(.separator())
        git.addItem(withTitle: "Pull", action: #selector(MainWindowController.pullChanges(_:)), keyEquivalent: "")
        git.addItem(withTitle: "Push", action: #selector(MainWindowController.pushChanges(_:)), keyEquivalent: "")
        git.addItem(item("Pull and Push", #selector(MainWindowController.syncChanges(_:)), "y", [.command, .shift]))
        git.addItem(.separator())
        git.addItem(item("Commit Changes Now", #selector(MainWindowController.commitChangesNow(_:)), "s", [.command, .option]))
        git.addItem(withTitle: "Auto-Commit Changes", action: #selector(MainWindowController.toggleAutoCommit(_:)), keyEquivalent: "")
        let automatic = item("Sync Automatically", #selector(MainWindowController.toggleAutoSync(_:)), "", [])
        automatic.toolTip = "Pull and push after commits, every 5 minutes, and when you come back to Yomi"
        git.addItem(automatic)

        let window = submenu(in: main, title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(item("Show Previous Tab", #selector(MainWindowController.selectPreviousTab(_:)), "[", [.command, .shift]))
        window.addItem(item("Show Next Tab", #selector(MainWindowController.selectNextTab(_:)), "]", [.command, .shift]))
        let tabs = NSMenu(title: "Go to Tab")
        window.addItem(withTitle: "Go to Tab", action: nil, keyEquivalent: "").submenu = tabs
        // What the tab bar shows while ⌘ is held.
        for number in 1...9 {
            let tab = item(number == 9 ? "Last Tab" : "Tab \(number)", #selector(MainWindowController.selectNumberedTab(_:)), "\(number)", .command)
            tab.tag = number
            tabs.addItem(tab)
        }
        window.addItem(withTitle: "Move Tab to New Window", action: #selector(MainWindowController.moveTabToNewWindow(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = window

        return main
    }

    private static func submenu(in main: NSMenu, title: String) -> NSMenu {
        let menu = NSMenu(title: title)
        main.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
        return menu
    }

    private static func item(_ title: String, _ action: Selector, _ key: String, _ mask: NSEvent.ModifierFlags) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = mask
        return item
    }

    private static func findItem(_ title: String, _ key: String, _ action: NSTextFinder.Action) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(NSTextView.performFindPanelAction(_:)), keyEquivalent: key)
        item.tag = action.rawValue
        return item
    }
}
