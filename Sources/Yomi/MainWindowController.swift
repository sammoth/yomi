import AppKit
import YomiCore

/// The single window: note list on the left, open note on the right.
@MainActor
final class MainWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate, FileActions, NSMenuItemValidation {
    let workspace: Workspace
    let sidebar: SidebarViewController
    let content: ContentViewController
    private let split = NSSplitViewController()
    /// A note to select once the next scan includes it (e.g. a new note).
    private var pendingSelection: URL?

    let git: AutoCommitter
    private var statusTimer: Timer?

    init(workspace: Workspace, window: NSWindow? = nil) {
        self.workspace = workspace
        git = AutoCommitter(workspace: workspace)
        sidebar = SidebarViewController(workspace: workspace)
        content = ContentViewController(workspace: workspace)

        let isNormalWindow = window == nil
        let window = window ?? NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        super.init(window: window)

        // A plain pane rather than a system sidebar, which macOS 26 draws as
        // a floating glass panel: the whole window stays black.
        split.splitView = ThemedSplitView()
        split.splitView.isVertical = true
        split.splitView.dividerStyle = .thin
        let sidebarItem = NSSplitViewItem(viewController: sidebar)
        sidebarItem.canCollapse = true
        sidebarItem.minimumThickness = 220
        sidebarItem.maximumThickness = 420
        sidebarItem.preferredThicknessFraction = 0.26
        sidebarItem.holdingPriority = .defaultLow + 10
        split.addSplitViewItem(sidebarItem)
        let contentItem = NSSplitViewItem(viewController: content)
        contentItem.minimumThickness = 400
        split.addSplitViewItem(contentItem)
        if isNormalWindow { split.splitView.autosaveName = "YomiSplit" }

        window.contentViewController = split
        window.delegate = self
        window.backgroundColor = Theme.background
        window.isOpaque = true
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        // No title text, so the toolbar starts right after the traffic lights
        // (the title is still set, for the Window menu).
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        let toolbar = NSToolbar(identifier: "YomiToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        if isNormalWindow {
            window.setFrameAutosaveName("YomiMain")
            if window.frame.width < 600 { window.setContentSize(NSSize(width: 1100, height: 760)); window.center() }
        }

        sidebar.onSelect = { [weak self] url in self?.show(url) }
        sidebar.actions = self
        sidebar.onSearch = { [weak self] terms, hits in self?.searchChanged(terms, hits) }
        sidebar.onShowAllResults = { [weak self] in self?.showSearchResults(nil) }
        content.results.onOpen = { [weak self] url, line in self?.open(url, line: line) }
        content.onOpenNote = { [weak self] url in self?.open(url) }
        NotificationCenter.default.addObserver(self, selector: #selector(workspaceDidChange),
                                               name: Workspace.didChange, object: workspace)
        NotificationCenter.default.addObserver(self, selector: #selector(gitStateChanged),
                                               name: AutoCommitter.didChange, object: git)
        sidebar.statusButton.target = self
        sidebar.statusButton.action = #selector(statusClicked)
        // Keeps "Committed 2 min. ago" current.
        statusTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.gitStateChanged() }
        }
        updateTitle()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Navigation

    /// Open a file and select it in the sidebar. While searching, the
    /// terms are highlighted and it scrolls to `line` or the first match.
    func open(_ url: URL, line: Int? = nil) {
        show(url, line: line)
        sidebar.select(url)
        if workspace.entry(for: url) == nil { pendingSelection = url }
    }

    private func show(_ url: URL, line: Int? = nil) {
        if content.isShowingNeovim {
            if NeovimController.canEdit(url) {
                editInNeovim(url, line: line)
                return
            }
            // Not a text file: save Neovim's buffers and show it here instead.
            neovim?.session.saveAll {}
        }
        let previous = content.current?.fileURL
        content.open(url)
        // Leaving a note: commit its edits now rather than after the delay.
        if previous != nil, previous != content.current?.fileURL { git.commitNow() }
        if !sidebar.terms.isEmpty || line != nil {
            content.current?.reveal(line: line, terms: sidebar.terms, scroll: true)
        }
        updateTitle()
    }

    // MARK: Search

    /// The search changed: refresh the results view, or the highlights in
    /// the open note. Clearing it returns from the results to the note.
    private func searchChanged(_ terms: [String], _ hits: [NoteSearch.Hit]) {
        if content.isShowingResults {
            if terms.isEmpty {
                if let url = content.fileBeforeResults { open(url) } else { content.close() }
            } else {
                content.showResults(hits: hits, terms: terms)
            }
        } else {
            content.current?.reveal(line: nil, terms: terms, scroll: false)
        }
        updateTitle()
    }

    @objc func showSearchResults(_ sender: Any?) {
        guard !sidebar.terms.isEmpty else { sidebar.focusSearch(); return }
        content.showResults(hits: sidebar.hits, terms: sidebar.terms)
        updateTitle()
    }

    @objc func searchAllNotes(_ sender: Any?) {
        sidebar.focusSearch()
    }

    @objc private func workspaceDidChange() {
        neovimCheckTime()
        if let url = pendingSelection, workspace.entry(for: url) != nil {
            pendingSelection = nil
            sidebar.select(url)
        }
        if content.current == nil { sidebar.select(nil) }
        updateTitle()
    }

    // MARK: Neovim

    /// Created on first use; kept (with its buffers) while the folder stays open.
    private(set) var neovim: NeovimController?
    private var checkTimeScheduled = false

    private func makeNeovim() -> NeovimController {
        if let neovim { return neovim }
        let session = NeovimSession()
        if ProcessInfo.processInfo.environment["YOMI_SNAPSHOT"] != nil {
            // Tests mustn't load the user's config or write swap files.
            // YOMI_NVIM_USER_CONFIG loads the config (still no swap or shada).
            session.extraArguments = ProcessInfo.processInfo.environment["YOMI_NVIM_USER_CONFIG"] != nil
                ? ["-n", "-i", "NONE"] : ["--clean", "-n"]
        }
        let controller = NeovimController(session: session)
        session.onExit = { [weak self] in self?.neovimExited() }
        neovim = controller
        return controller
    }

    /// ⌘E: edit the open note in Neovim, or go back to Yomi's own view.
    @objc func toggleNeovim(_ sender: Any?) {
        if content.isShowingNeovim { leaveNeovim() } else { enterNeovim() }
    }

    private func enterNeovim() {
        guard let root = workspace.root else { return }
        content.flush()
        let url = content.isShowingResults ? content.fileBeforeResults : content.current?.fileURL
        // Read before the editor is swapped out: Neovim opens at the same spot.
        let caret = content.isShowingResults ? nil : content.current?.caret
        let controller = makeNeovim()
        content.showNeovim(controller)
        if let url, NeovimController.canEdit(url) {
            editInNeovim(url, line: nil, caret: caret)
        } else if !controller.session.isRunning {
            controller.session.start(in: root, file: nil)
        }
        controller.focus()
        updateTitle()
    }

    private func editInNeovim(_ url: URL, line: Int?, caret: TextCaret? = nil) {
        guard let root = workspace.root else { return }
        let controller = makeNeovim()
        let previous = controller.fileURL
        controller.fileURL = url
        controller.session.edit(url, in: root, cursor: caret)
        let terms = sidebar.terms
        // With a caret to keep, search terms set Neovim's pattern without jumping.
        if line != nil || !terms.isEmpty {
            controller.reveal(line: line, terms: terms, scroll: caret == nil)
        }
        if previous != nil, previous != url { git.commitNow() }
        updateTitle()
    }

    /// Saves Neovim's buffers, then shows whatever file Neovim was on.
    private func leaveNeovim() {
        guard let controller = neovim else { return }
        NeovimSession.debug("leave: start")
        // If Neovim had keyboard focus, the editor takes it over, so typing
        // carries on at the same place.
        let terminalHadFocus = (window?.firstResponder as? NSView)?.isDescendant(of: controller.view) ?? false
        controller.session.saveAll { [weak self] in
            NeovimSession.debug("leave: saved")
            controller.session.currentFile { file in
                NeovimSession.debug("leaving: nvim file=\(String(describing: file?.path)) last=\(String(describing: controller.fileURL?.path)) showing=\(String(describing: self?.content.isShowingNeovim)) inside=\(String(describing: (file ?? controller.fileURL).map { self?.isInsideRoot($0) }))")
                guard let self, self.content.isShowingNeovim else { return }
                guard let target = file ?? controller.fileURL, self.isInsideRoot(target) else {
                    self.content.close()
                    self.updateTitle()
                    self.git.commitNow()
                    return
                }
                // Same spot as in Neovim: caret on its cursor, line at the
                // same height in the window.
                controller.session.cursor { position in
                    NeovimSession.debug("leave: got cursor")
                    guard self.content.isShowingNeovim else { return }
                    self.openInYomi(target)
                    if let position, file != nil {
                        self.content.current?.placeCaret(position.caret, atFraction: position.fraction)
                    }
                    if terminalHadFocus { self.content.focusCurrentEditor() }
                    self.git.commitNow()
                }
            }
        }
    }

    private func neovimExited() {
        guard content.isShowingNeovim else { return }
        if let target = neovim?.fileURL, FileManager.default.fileExists(atPath: target.path) {
            openInYomi(target)
        } else {
            content.close()
            updateTitle()
        }
        git.commitNow()
    }

    /// Shows a file in Yomi's own view, leaving Neovim mode (plain `open`
    /// would hand it to Neovim while that's showing).
    private func openInYomi(_ url: URL) {
        // Neovim may spell the path differently (/private/tmp vs /tmp).
        let url = workspace.entry(for: url)?.url ?? url
        content.open(url)
        if !sidebar.terms.isEmpty { content.current?.reveal(line: nil, terms: sidebar.terms, scroll: false) }
        sidebar.select(url)
        updateTitle()
    }

    /// Saves and quits Neovim (on quit, or when another folder opens).
    func stopNeovim() {
        neovim?.session.stop()
    }

    /// Files changed on disk (Yomi's saves, git, Finder): Neovim reloads
    /// buffers it hasn't modified.
    private func neovimCheckTime() {
        guard let session = neovim?.session, session.isRunning, !checkTimeScheduled else { return }
        checkTimeScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.checkTimeScheduled = false
            session.checkTime()
        }
    }

    private func isInsideRoot(_ url: URL) -> Bool {
        guard let root = workspace.root else { return false }
        let rootPath = FileWatcher.canonical(root.standardizedFileURL.resolvingSymlinksInPath().path)
        let path = FileWatcher.canonical(url.standardizedFileURL.resolvingSymlinksInPath().path)
        return path.hasPrefix(rootPath + "/")
    }

    func rootDidChange() {
        stopNeovim()
        content.close()
        sidebar.select(nil)
        updateTitle()
    }

    /// File name (with extension) on the first line, then its folder
    /// relative to the notes folder (the notes folder's name at the top
    /// level). The window's own title follows, for the Window menu.
    private func updateTitle() {
        updateNeovimToolbarItem()
        guard let window else { return }
        let rootName = workspace.root?.lastPathComponent ?? "Yomi"
        if content.isShowingResults {
            window.title = "Search results"
            window.subtitle = rootName
        } else if let url = content.current?.fileURL {
            window.title = url.lastPathComponent
            let folder = workspace.entry(for: url)?.folderPath ?? ""
            window.subtitle = folder.isEmpty ? rootName : folder
        } else {
            window.title = rootName
            window.subtitle = ""
        }
        titleView.set(title: window.title, subtitle: window.subtitle)
        if ProcessInfo.processInfo.environment["YOMI_DEBUG"] != nil {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.titleView.window?.layoutIfNeeded()
                let frame = self.titleView.convert(self.titleView.bounds, to: nil)
                NSLog("Yomi: title view x=\(frame.minX) width=\(frame.width) for \(self.window?.subtitle ?? "")")
            }
        }
    }

    /// The window's title and subtitle, as a toolbar item after the sidebar
    /// button (the real title is hidden so the toolbar can start at the
    /// traffic lights).
    private let titleView = TitleView()

    final class TitleView: NSStackView {
        /// Rounds its width up to whole points: a half-point width made the
        /// toolbar place the title half a point over (a pixel on Retina).
        final class Label: NSTextField {
            override var intrinsicContentSize: NSSize {
                let size = super.intrinsicContentSize
                return NSSize(width: ceil(size.width), height: ceil(size.height))
            }
        }

        private let title = Label(labelWithString: "")
        private let subtitle = Label(labelWithString: "")

        init() {
            super.init(frame: .zero)
            orientation = .vertical
            alignment = .leading
            spacing = 0
            edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 0)
            title.font = .systemFont(ofSize: 13, weight: .semibold)
            title.textColor = .labelColor
            subtitle.font = .systemFont(ofSize: 11)
            subtitle.textColor = .secondaryLabelColor
            for label in [title, subtitle] {
                label.lineBreakMode = .byTruncatingMiddle
                label.cell?.usesSingleLineMode = true
                label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                addArrangedSubview(label)
            }
            widthAnchor.constraint(lessThanOrEqualToConstant: 420).isActive = true
        }

        required init?(coder: NSCoder) { fatalError() }

        func set(title: String, subtitle: String) {
            self.title.stringValue = title
            // Always two lines (a blank second one when there's no note), so the
            // item's size, and so its position, doesn't change.
            self.subtitle.stringValue = subtitle.isEmpty ? " " : subtitle
        }
    }

    // MARK: Menu and toolbar actions

    @objc func newNote(_ sender: Any?) { newNote(kind: .markdown) }
    @objc func newPlainTextNote(_ sender: Any?) { newNote(kind: .plainText) }
    @objc func newRichTextNote(_ sender: Any?) { newNote(kind: .richText) }

    private func newNote(kind: Workspace.NewNoteKind) {
        newNote(in: sidebar.folderForNewItems ?? content.current?.fileURL?.deletingLastPathComponent(), kind: kind)
    }

    @objc func newFolder(_ sender: Any?) {
        newFolder(in: sidebar.folderForNewItems)
    }

    @objc func renameCurrent(_ sender: Any?) {
        if let url = content.current?.fileURL { rename(url) }
    }

    @objc func trashCurrent(_ sender: Any?) {
        if let url = content.current?.fileURL { trash([url]) }
    }

    @objc func revealInFinder(_ sender: Any?) {
        if let url = content.current?.fileURL ?? workspace.root { reveal(url) }
    }

    /// Hides or shows the sidebar pane (it isn't a system sidebar, so
    /// NSSplitViewController's toggleSidebar doesn't apply).
    @objc func toggleNotesSidebar(_ sender: Any?) {
        guard let item = split.splitViewItems.first else { return }
        item.animator().isCollapsed.toggle()
    }

    @objc func showAsList(_ sender: Any?) { sidebar.show(.list) }
    @objc func showAsFolders(_ sender: Any?) { sidebar.show(.tree) }

    @objc func toggleRawSource(_ sender: Any?) {
        content.markdownModel.rawSource.toggle()
    }

    /// Zoom applies to whatever is showing: images zoom, notes change text size.
    @objc func makeTextLarger(_ sender: Any?) {
        if content.current === content.image { content.image.zoomIn(); return }
        content.markdownModel.fontSize = min(28, content.markdownModel.fontSize + 1)
    }

    @objc func makeTextSmaller(_ sender: Any?) {
        if content.current === content.image { content.image.zoomOut(); return }
        content.markdownModel.fontSize = max(11, content.markdownModel.fontSize - 1)
    }

    @objc func makeTextStandardSize(_ sender: Any?) {
        if content.current === content.image { content.image.zoomToFit(); return }
        content.markdownModel.fontSize = EdmundTypography.fontSize
    }

    // MARK: Git

    @objc func commitChangesNow(_ sender: Any?) {
        content.flush()
        git.dismissFailure()
        git.commitNow()
    }

    @objc func toggleAutoCommit(_ sender: Any?) {
        content.flush()
        git.isEnabled.toggle()
    }

    @objc private func statusClicked() {
        guard case .failed(let message) = git.state, let window else { return }
        let alert = NSAlert()
        alert.messageText = "Git commit failed"
        alert.informativeText = message
        alert.addButton(withTitle: "Try Again")
        alert.addButton(withTitle: "Close")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.git.dismissFailure() }
        }
    }

    @objc private func gitStateChanged() {
        var isError = false
        if case .failed = git.state { isError = true }
        sidebar.setStatus(git.statusText, detail: git.statusDetail, isError: isError)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleNeovim(_:)):
            item.state = content.isShowingNeovim ? .on : .off
            return workspace.root != nil
        case #selector(commitChangesNow(_:)):
            return git.isRepository && git.isEnabled
        case #selector(toggleAutoCommit(_:)):
            item.state = git.isRepository && git.isEnabled ? .on : .off
            return git.isRepository
        case #selector(showAsList(_:)):
            item.state = sidebar.mode == .list ? .on : .off
        case #selector(showAsFolders(_:)):
            item.state = sidebar.mode == .tree ? .on : .off
        case #selector(toggleRawSource(_:)):
            item.state = content.markdownModel.rawSource ? .on : .off
            return content.current is MarkdownEditorController
        case #selector(showSearchResults(_:)):
            return !sidebar.terms.isEmpty
        case #selector(renameCurrent(_:)), #selector(trashCurrent(_:)):
            return content.current?.fileURL != nil
        default:
            break
        }
        return workspace.root != nil
    }

    // MARK: File actions

    /// Creates the note, opens it, and puts the caret in it.
    func newNote(in folder: URL?, kind: Workspace.NewNoteKind) {
        perform {
            let url = try workspace.createNote(in: folder, kind: kind)
            open(url)
            content.focusCurrentEditor()
        }
    }

    func newFolder(in folder: URL?) {
        askForName(title: "New Folder", message: "Name for the new folder:", initial: "New Folder") { [weak self] name in
            guard let self else { return }
            self.perform {
                let url = try self.workspace.createFolder(in: folder, named: name)
                self.sidebar.show(.tree)
                self.sidebar.tree.select(url)
            }
        }
    }

    func rename(_ url: URL) {
        // Folders show their whole name; files (and .rtfd packages) drop the
        // extension, which the rename keeps.
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        let isFolder = (values?.isDirectory ?? false) && !(values?.isPackage ?? false)
        let initial = isFolder ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        askForName(title: "Rename \u{201C}\(url.lastPathComponent)\u{201D}", message: "New name:", initial: initial) { [weak self] name in
            self?.rename(url, to: name)
        }
    }

    /// Saves the open note first, then renames, then follows it if it moved.
    func rename(_ url: URL, to name: String) {
        perform {
            content.flush()
            let renamed = try workspace.rename(url, to: name)
            followMove(from: url, to: renamed)
        }
    }

    func trash(_ urls: [URL]) {
        perform {
            content.flush()
            let open = content.current?.fileURL?.standardizedFileURL.path
            try workspace.trash(urls)
            if let open, urls.contains(where: { open == $0.standardizedFileURL.path || open.hasPrefix($0.standardizedFileURL.path + "/") }) {
                content.close()
                sidebar.select(nil)
                updateTitle()
            }
        }
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func transfer(_ urls: [URL], into folder: URL, copy: Bool) {
        perform {
            content.flush()
            for url in urls {
                let moved = try workspace.transfer(url, into: folder, copy: copy)
                if !copy { followMove(from: url, to: moved) }
            }
        }
    }

    /// The open file (or the folder holding it) moved: reopen it at its new
    /// path so later saves don't recreate the old file.
    private func followMove(from old: URL, to new: URL) {
        guard let open = content.current?.fileURL?.standardizedFileURL.path else { return }
        let oldPath = old.standardizedFileURL.path
        let target: URL
        if open == oldPath {
            target = new
        } else if open.hasPrefix(oldPath + "/") {
            target = URL(fileURLWithPath: new.standardizedFileURL.path + open.dropFirst(oldPath.count))
        } else {
            return
        }
        content.open(target)
        sidebar.select(target)
        pendingSelection = target
        updateTitle()
    }

    /// Runs a file operation, showing any error as a sheet.
    private func perform(_ body: () throws -> Void) {
        do { try body() } catch {
            if let window { NSAlert(error: error).beginSheetModal(for: window) }
        }
    }

    private func askForName(title: String, message: String, initial: String, completion: @escaping (String) -> Void) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: initial)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { completion(name) }
        }
    }

    func windowDidResignKey(_ notification: Notification) { content.flush() }

    // MARK: Toolbar

    private static let newNoteItem = NSToolbarItem.Identifier("newNote")
    private static let sidebarModeItem = NSToolbarItem.Identifier("sidebarMode")
    private static let sidebarToggleItem = NSToolbarItem.Identifier("sidebarToggle")
    private static let titleItem = NSToolbarItem.Identifier("title")
    private static let dividerItem = NSToolbarItem.Identifier("sidebarDivider")
    private static let neovimItem = NSToolbarItem.Identifier("neovim")
    private weak var neovimToolbarItem: NSToolbarItem?

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // The divider item tracks the sidebar's split divider, so what follows
        // it (the title, then the note buttons) sits over the content pane.
        [Self.sidebarModeItem, Self.sidebarToggleItem, Self.dividerItem, Self.titleItem, .flexibleSpace, Self.neovimItem, Self.newNoteItem]
    }

    /// Filled while Neovim mode is on; the tooltip says what a click does.
    private func updateNeovimToolbarItem() {
        guard let item = neovimToolbarItem else { return }
        let on = content.isShowingNeovim
        let title = on ? "Back to Editor" : "Edit in Neovim"
        item.image = NSImage(systemSymbolName: on ? "terminal.fill" : "terminal", accessibilityDescription: title)
        item.label = title
        item.toolTip = "\(title) (⌘E)"
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id == Self.sidebarModeItem {
            // The notes list / folder tree switch, left of the sidebar button.
            let item = NSToolbarItem(itemIdentifier: id)
            _ = sidebar.view  // configures the control
            item.view = sidebar.modeControl
            item.label = "View"
            item.toolTip = "Notes as a list or as folders"
            return item
        }
        if id == Self.dividerItem {
            return NSTrackingSeparatorToolbarItem(identifier: id, splitView: split.splitView, dividerIndex: 0)
        }
        if id == Self.titleItem {
            let item = NSToolbarItem(itemIdentifier: id)
            item.view = titleView
            item.label = "Title"
            // Plain text, not a button with a background.
            item.isBordered = false
            return item
        }
        if id == Self.sidebarToggleItem {
            let item = NSToolbarItem(itemIdentifier: id)
            item.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: "Toggle Sidebar")
            item.label = "Sidebar"
            item.toolTip = "Hide or show the sidebar (⌃⌘S)"
            item.action = #selector(toggleNotesSidebar(_:))
            item.target = self
            return item
        }
        if id == Self.neovimItem {
            let item = NSToolbarItem(itemIdentifier: id)
            item.action = #selector(toggleNeovim(_:))
            item.target = self
            neovimToolbarItem = item
            updateNeovimToolbarItem()
            return item
        }
        guard id == Self.newNoteItem else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = "New Note"
        item.toolTip = "New Note"
        item.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: "New Note")
        item.action = #selector(newNote(_:))
        item.target = self
        return item
    }
}
