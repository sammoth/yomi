import AppKit
import Bonsplit
import YomiCore

/// The windows on the notes folders, and what they share: the open notes, the
/// git commits and the Neovims. Each has its own sidebar, tabs and panes.
///
/// They're remembered for each set of notes folders. Closing one forgets it, except
/// the last, which comes back when a window is next wanted.
@MainActor
final class AppWindows {
    let workspace: Workspace
    let git: GitCommitters
    let neovims = NeovimPool()
    /// The tab being dragged, which any window can take.
    let tabDrags = TabDragTransferRegistry()
    /// In the order they were opened.
    private(set) var all: [MainWindowController] = []
    private(set) lazy var files = FileOperations(windows: self)
    /// Makes the windows instead of `MainWindowController` (tests).
    var makeWindow: (() -> NSWindow)?

    init(workspace: Workspace) {
        self.workspace = workspace
        OpenClicks.start()
        git = GitCommitters(workspace: workspace)
        GitSync.saveNotes = { [unowned self] in try await files.save([$0]) }
        NotificationCenter.default.addObserver(self, selector: #selector(foldersDidChange), name: Workspace.didChangeFolders, object: workspace)
    }

    /// The one in front, or last used.
    var front: MainWindowController? {
        NSApp.orderedWindows.lazy.compactMap { window in self.all.first { $0.window === window } }.first ?? all.last
    }

    // MARK: Opening and closing

    /// A window on `url`, or with nothing open, beside `source` and the same
    /// size. In front and with the keyboard's focus, unless something else has it.
    @discardableResult
    func open(_ url: URL? = nil, line: Int? = nil, at place: NotePlace? = nil, link: PanesController.LinkOrigin? = nil,
              from source: MainWindowController?, focuses: Bool = true) -> MainWindowController {
        let controller = add()
        if let source {
            controller.recentPaths = source.recentPaths
            controller.placeBeside(source)
            controller.sidebar.show(source.sidebar.mode, remember: false)
            controller.sidebar.limit(to: source.sidebar.limit)
            controller.sidebar.tree.restore(source.sidebar.tree.state)
        }
        if !focuses, let source = source?.window, source.isKeyWindow {
            controller.window?.order(.below, relativeTo: source.windowNumber)
        } else { controller.showWindow(nil) }
        if let url {
            controller.panes.open(url, line: line, at: place, link: link)
            controller.focusNote()
        } else {
            controller.focusSidebar()
        }
        layoutChanged()
        return controller
    }

    private func add() -> MainWindowController {
        let controller = MainWindowController(windows: self, window: makeWindow?())
        all.append(controller)
        updateTabBars()
        return controller
    }

    private func updateTabBars() { all.forEach { $0.panes.updateTabBar() } }

    // MARK: Moving tabs

    /// Gives a tab a window of its own, like the one it was in: beside it, or
    /// where the tab was dropped.
    func moveToNewWindow(_ tab: TabID, from panes: PanesController, at point: NSPoint? = nil) {
        guard let source = all.first(where: { $0.panes === panes }) else { return }
        let controller = add()
        controller.recentPaths = source.recentPaths
        controller.restoreWindow(source.saved())
        controller.sidebar.tree.restore(source.sidebar.tree.state)
        if let point, let window = controller.window { place(window, under: point) } else { controller.placeBeside(source) }
        controller.showWindow(nil)
        controller.panes.take(tab, from: panes)
        layoutChanged()
    }

    func contains(_ point: NSPoint) -> Bool {
        all.contains { $0.window.map { $0.isVisible && !$0.isMiniaturized && $0.frame.contains(point) } ?? false }
    }

    /// Puts a window's first tab under a point on screen, or as near as the
    /// window fits.
    func place(_ window: NSWindow, under point: NSPoint) {
        var frame = window.frame
        frame.origin = NSPoint(x: point.x - 300, y: point.y + 66 - frame.height)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) })?.visibleFrame {
            frame.origin.x = max(screen.minX, min(frame.minX, screen.maxX - frame.width))
            frame.origin.y = min(max(screen.minY, frame.minY), screen.maxY - frame.height)
        }
        window.setFrameOrigin(frame.origin)
    }

    /// A window is closing.
    func closed(_ controller: MainWindowController) {
        // Without the last there'd be nothing to remember.
        if all.count == 1 { saveLayout() }
        workspace.flushDocuments()
        controller.tearDown()
        // Not released while AppKit is still closing it.
        DispatchQueue.main.async { withExtendedLifetime(controller) {} }
        all.removeAll { $0 === controller }
        updateTabBars()
        git.commitNow()
        saveLayout()
    }

    /// Opens other notes folders instead, with the windows they had.
    func open(folders: [URL], remember: Bool = true) {
        guard mayLose(neovims.unsavedNow(), by: "open another folder") else { return }
        workspace.flushDocuments()
        saveLayout()
        let kept = front
        isReplacing = true
        neovims.stopAll()
        for controller in all where controller !== kept { controller.close() }
        kept?.closeAll()
        workspace.open(folders, remember: remember)
        isReplacing = false
        restoreLayout()
    }

    func mayQuit() -> Bool { mayLose(workspace.unsavedDocuments.map { .note($0.url) } + neovims.unsavedNow(), by: "quit") }

    /// Asks before unsaved edits are lost.
    private func mayLose(_ unsaved: [NeovimPool.Unsaved], by doing: String) -> Bool {
        var paths: Set<String> = [], unnamed: [String] = []
        for one in unsaved {
            switch one {
            case .note(let file): paths.insert(NeovimController.note(for: file).path)
            case .unnamed(nil): unnamed.append("A Neovim that doesn\u{2019}t answer")
            case .unnamed(let line?):
                let line = line.trimmingCharacters(in: .whitespaces)
                unnamed.append("A new note in Neovim (\u{201C}\(line.count > 40 ? line.prefix(40) + "…" : line)\u{201D})")
            }
        }
        let names = paths.map { "\u{201C}\(URL(fileURLWithPath: $0).lastPathComponent)\u{201D}" }.sorted() + unnamed
        guard !names.isEmpty else { return true }
        guard ProcessInfo.processInfo.environment["YOMI_SNAPSHOT"] == nil else {
            NSLog("Yomi do: asks before losing \(names)")
            return false
        }
        let alert = NSAlert()
        alert.messageText = names.count == 1 ? "\(names[0]) has changes that aren\u{2019}t saved" : "\(names.count) notes have changes that aren\u{2019}t saved"
        alert.informativeText = "They\u{2019}re lost if you \(doing) now." + (names.count == 1 ? "" : "\n\n" + names.prefix(10).joined(separator: "\n"))
            + (unnamed.isEmpty ? "" : "\n\nIn Neovim, \u{201C}:w name.md\u{201D} saves what has no name yet.")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Lose Changes").hasDestructiveAction = true
        NSApp.activate()
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// Opens another notes folder besides; the windows stay as they are.
    func add(folder: URL) throws {
        try workspace.add(folder)
    }

    /// Closes a notes folder and the tabs on what's in it.
    func remove(_ folder: NotesFolder) {
        workspace.flushDocuments()
        for controller in all { controller.panes.closeTabs(in: folder) }
        workspace.remove(folder)
    }

    @objc private func foldersDidChange() { layoutChanged() }

    /// Quitting: saves everything and stops the Neovims.
    func stop() {
        // Before Neovim quits, which changes its tabs.
        saveLayout()
        layoutDefaults = nil
        workspace.flushDocuments()
        // Neovim saves its buffers first, so the final commit includes them.
        neovims.stopAll()
        NeovimSetup.remove()
        git.commitBeforeQuit()
    }

    // MARK: Remembering

    /// Where to keep the windows for the next launch; nil doesn't.
    var layoutDefaults: UserDefaults?
    private var layoutTimer: Timer?
    private static let layoutsKey = "layouts"
    /// Set while windows are closed or rebuilt by the app, half done.
    private var isReplacing = false

    /// Saves soon, once for many changes together.
    func layoutChanged() {
        guard layoutDefaults != nil, !isReplacing else { return }
        layoutTimer?.invalidate()
        layoutTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveLayout() }
        }
    }

    /// Each set of notes folders has its own, whatever their order.
    private var layoutKey: String? {
        workspace.folders.isEmpty ? nil : workspace.folders.map(\.url.path).sorted().joined(separator: "\n")
    }

    func saveLayout() {
        layoutTimer?.invalidate()
        guard !isReplacing, !all.isEmpty, let layoutDefaults, let layoutKey else { return }
        // Back to front, so opening them in turn leaves the same one in front.
        let order = NSApp.orderedWindows
        func depth(_ controller: MainWindowController) -> Int { order.firstIndex { $0 === controller.window } ?? .max }
        let saved = all.sorted { depth($0) > depth($1) }.map { $0.saved() }
        var layouts = layoutDefaults.dictionary(forKey: Self.layoutsKey) ?? [:]
        layouts[layoutKey] = try? JSONEncoder().encode(saved)
        layoutDefaults.set(layouts, forKey: Self.layoutsKey)
    }

    /// Opens the windows the folders had, starting with one that's there
    /// already. At least one.
    func restoreLayout() {
        var saved: [SavedWindow] = []
        if let layoutKey, let data = layoutDefaults?.dictionary(forKey: Self.layoutsKey)?[layoutKey] as? Data {
            saved = SavedWindow.decode(data)
        }
        isReplacing = true
        if saved.isEmpty {
            (all.first ?? add()).showWindow(nil)
        }
        for (i, window) in saved.enumerated() {
            let controller = i < all.count ? all[i] : add()
            controller.restoreWindow(window)
            controller.showWindow(nil)
            if let layout = window.layout { controller.panes.restore(layout) }
            // Last: opening the notes shows them in it.
            controller.sidebar.tree.restore(window.folderTree)
        }
        isReplacing = false
    }

    /// A menu command of a window's, chosen when all are closed: brings back the
    /// last one and does it there.
    func restore(andDo action: Selector, _ sender: Any?) {
        guard all.isEmpty else { return }
        restoreLayout()
        guard let front else { return }
        // These take the keyboard, which the active tab would get in a moment.
        let elsewhere = [#selector(MainWindowController.goToNote(_:)), #selector(MainWindowController.searchAllNotes(_:)),
                         #selector(MainWindowController.newFolder(_:))]
        if elsewhere.contains(action) { front.panes.cancelFocus() }
        front.perform(action, with: sender)
    }

    // MARK: Files

    /// Tabs in every window follow a file or folder that moved.
    func followMove(from old: URL, to new: URL) {
        for controller in all {
            controller.panes.followMove(from: old, to: new)
            controller.sidebar.tree.followMove(from: old, to: new)
        }
    }

    func closeTabs(on urls: [URL]) {
        for controller in all { controller.panes.closeTabs(on: urls) }
    }
}
