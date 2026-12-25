import AppKit
import YomiCore

/// A window: note list on the left, tabs and panes on the right.
@MainActor
final class MainWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate, FileActions, NSMenuItemValidation {
    /// All of them, this one included.
    private let windows: AppWindows
    let workspace: Workspace
    let sidebar: SidebarViewController
    let panes: PanesController
    /// At the right.
    let panel: SidePanelController
    var history: HistoryPanelController { panel.history }
    /// The active tab; menu commands act on it.
    var content: ContentViewController { panes.active }
    private let split = NSSplitViewController()
    /// A note to select once the next scan includes it (e.g. a new note).
    private var pendingSelection: URL?

    let git: GitCommitters
    private var statusTimer: Timer?
    private var panelObservation: NSKeyValueObservation?
    private var panelItem: NSSplitViewItem { split.splitViewItems[2] }

    init(windows: AppWindows, window: NSWindow? = nil) {
        self.windows = windows
        workspace = windows.workspace
        git = windows.git
        sidebar = SidebarViewController(workspace: workspace)
        panes = PanesController(windows: windows)
        panel = SidePanelController(workspace: workspace, git: git)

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
        let contentItem = NSSplitViewItem(viewController: panes)
        contentItem.minimumThickness = 400
        split.addSplitViewItem(contentItem)
        let panelItem = NSSplitViewItem(viewController: panel)
        panelItem.canCollapse = true
        panelItem.isCollapsed = true
        panelItem.minimumThickness = 220
        panelItem.maximumThickness = 480
        panelItem.holdingPriority = .defaultLow + 10
        split.addSplitViewItem(panelItem)
        if isNormalWindow { split.splitView.autosaveName = "YomiSplit3" }

        // This shrinks the window to its content's smallest size.
        let frame = window.frame
        window.contentViewController = split
        window.setFrame(frame, display: false)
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
        window.isReleasedWhenClosed = false
        if isNormalWindow {
            window.center()
            // One window at a time has the name; the others aren't placed by it.
            window.setFrameAutosaveName("YomiMain")
        }

        // Dragging its edge can hide it too.
        panelObservation = panelItem.observe(\.isCollapsed, options: [.initial, .new]) { [weak self] item, _ in
            MainActor.assumeIsolated {
                self?.panel.isShown = !item.isCollapsed
                self?.updatePanelSwitch()
                self?.windows.layoutChanged()
            }
        }

        sidebar.onSelect = { [weak self] url in self?.panes.open(url) }
        sidebar.actions = self
        sidebar.onSearch = { [weak self] pattern in self?.panes.searchChanged(pattern) }
        sidebar.onShowAllResults = { [weak self] in self?.showSearchResults(nil) }
        history.onOpen = { [weak self] comparison, inNewTab in
            guard let self else { return }
            isOpeningDiff = true
            panes.openDiff(comparison, inNewTab: inNewTab)
            isOpeningDiff = false
            showInPanel()
        }
        panel.backlinks.onPreview = { [weak self] in self?.panes.preview($0, line: $1, near: $2) }
        panel.backlinks.onOpen = { [weak self] in self?.open($0, line: $1, in: $2) }
        panel.onModeChange = { [weak self] in
            self?.updatePanelSwitch()
            self?.windows.layoutChanged()
        }
        panelSwitch.onChange = { [weak self] segment in
            guard let self else { return }
            toggle(segment.flatMap(SidePanelController.Mode.init) ?? panel.mode)
        }
        history.onSync = { [weak self] in self?.sync($0, $1) }
        panes.onRestore = { [weak self] in self?.restore($0, in: $1) }
        sidebar.tree.onStateChange = { [weak self] in self?.windows.layoutChanged() }
        sidebar.limitChanged = { [weak self] in self?.windows.layoutChanged() }
        panes.onChange = { [weak self] in self?.activeTabChanged() }
        panes.onTrailChange = { [weak self] in
            self?.updateNavigationButtons()
            self?.showInPanel()
        }
        panes.onLayoutChange = { [weak self] in self?.windows.layoutChanged() }
        panes.onLeftNote = { [weak self] in self?.git.commitNow() }
        NotificationCenter.default.addObserver(self, selector: #selector(workspaceDidChange),
                                               name: Workspace.didChange, object: workspace)
        NotificationCenter.default.addObserver(self, selector: #selector(noteReplaced),
                                               name: Workspace.didReplaceNote, object: workspace)
        NotificationCenter.default.addObserver(self, selector: #selector(gitStateChanged),
                                               name: AutoCommitter.didChange, object: nil)
        sidebar.statusButton.target = self
        sidebar.statusButton.action = #selector(statusClicked)
        // Keeps "Committed 2 min. ago" current.
        statusTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.gitStateChanged()
                // "Today" is yesterday now.
                if self.titleDay != Calendar.current.startOfDay(for: .now) { self.updateTitle() }
            }
        }
        // For a window opened later on, the folder has been read already.
        if workspace.snapshot != nil { sidebar.reload() }
        gitStateChanged()
        updateTitle()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Navigation

    /// Open a file and select it in the sidebar. While searching, the
    /// terms are highlighted and it scrolls to `line` or the first match.
    func open(_ url: URL, line: Int? = nil, in destination: PanesController.Destination = .currentTab) {
        panes.open(url, line: line, in: destination)
    }

    @objc func goBack(_ sender: Any?) { panes.goBack() }
    @objc func goForward(_ sender: Any?) { panes.goForward() }

    /// Another tab is active, or it shows another file: the sidebar's
    /// selection and the title follow.
    private func activeTabChanged() {
        let url = content.fileURL
        if let path = url?.path, recentPaths.first != path {
            recentPaths = Array(([path] + recentPaths.filter { $0 != path }).prefix(100))
        }
        if url?.path != selectedInSidebar?.path {
            selectedInSidebar = url
            sidebar.select(url)
        }
        pendingSelection = url.flatMap { workspace.entry(for: $0) == nil ? $0 : nil }
        if !isOpeningDiff { showInPanel() }
        updateTitle()
        gitStateChanged()
    }
    /// The active tab's: a note's, or the one a difference was picked in.
    private func showInPanel() {
        if let diff = content.diff, let comparison = diff.comparison {
            history.show(comparison, in: diff)
            panel.backlinks.show(comparison.origin.note, from: nil)
        } else {
            history.show(content.fileURL)
            panel.backlinks.show(content.fileURL, from: panes.linkOrigin)
        }
    }

    private var selectedInSidebar: URL?
    /// Its tab is empty at first, which isn't for the history to follow.
    private var isOpeningDiff = false

    // MARK: Search

    /// The sidebar's search, in a tab that keeps it.
    @objc func showSearchResults(_ sender: Any?) {
        let query = sidebar.query
        if query.pattern.isEmpty { sidebar.focusSearch() } else { panes.openSearch(query) }
    }

    @objc func newSearchTab(_ sender: Any?) { panes.openSearch(.init("", folder: sidebar.listedFolder?.url.path)) }

    /// Every match in the active tab's note, in a tab. A few words selected
    /// in the note are what to look for.
    @objc func searchInNote(_ sender: Any?) {
        guard let note = searchableNote else { return }
        var text = ""
        if !content.isShowingNeovim, let textView = content.current.flatMap({ SearchHighlight.findTextView(in: $0.view) }) {
            let selected = (textView.string as NSString).substring(with: textView.selectedRange()).trimmingCharacters(in: .whitespaces)
            if selected.count <= 100, !selected.contains(where: { $0.isNewline || $0 == "\"" }) {
                text = selected.contains(where: \.isWhitespace) || selected.hasPrefix("/") || selected.hasPrefix("~") ? "\"\(selected)\"" : selected
            }
        }
        panes.openSearch(.init(text, note: note))
    }

    /// The active tab's note, if its text can be searched.
    private var searchableNote: String? {
        guard let id = content.fileURL.flatMap({ workspace.entry(for: $0)?.id }), workspace.snapshot?.searchableText(of: id) != nil else { return nil }
        return id
    }

    @objc func searchAllNotes(_ sender: Any?) {
        sidebar.focusSearch()
    }

    @objc private func workspaceDidChange() {
        panes.neovims.checkTime()
        if let url = pendingSelection, workspace.entry(for: url) != nil {
            pendingSelection = nil
            sidebar.select(url)
        }
        if content.isEmpty { sidebar.select(nil) }
        panes.updateLabels()
        updateTitle()
    }

    /// The active tab's Neovim, or the one kept for the next tab (tests).
    var neovim: NeovimController? { content.neovim ?? panes.neovims.idle.last }

    @objc func toggleNeovim(_ sender: Any?) { panes.toggleNeovim() }

    // MARK: Layout

    /// This window, to open again later.
    func saved() -> SavedWindow {
        let isHidden = split.splitViewItems[0].isCollapsed
        return .init(layout: panes.layout(), frame: normalFrame, sidebarWidth: isHidden ? nil : sidebar.view.frame.width,
                     isSidebarHidden: isHidden, showsFolders: sidebar.mode == .tree, listedFolder: sidebar.limit,
                     panelWidth: panelItem.isCollapsed ? nil : panel.view.frame.width, showsBacklinks: panel.mode == .backlinks, folderTree: sidebar.tree.state)
    }

    /// Everything but the panes, which want the window on screen first.
    func restoreWindow(_ saved: SavedWindow) {
        if let frame = saved.frame { window?.setFrame(from: frame) }
        window?.layoutIfNeeded()
        split.splitViewItems[0].isCollapsed = saved.isSidebarHidden
        if let width = saved.sidebarWidth { split.splitView.setPosition(width, ofDividerAt: 0) }
        panel.show(saved.showsBacklinks == true ? .backlinks : .history)
        panelItem.isCollapsed = saved.panelWidth == nil
        if let width = saved.panelWidth { split.splitView.setPosition(split.splitView.bounds.width - width, ofDividerAt: 1) }
        sidebar.show(saved.showsFolders ? .tree : .list, remember: false)
        sidebar.limit(to: saved.listedFolder)
    }

    /// The frame before full screen, while in it.
    private var frameBeforeFullScreen: String?
    private var normalFrame: String? { frameBeforeFullScreen ?? window?.frameDescriptor }

    func windowWillEnterFullScreen(_ notification: Notification) { frameBeforeFullScreen = window?.frameDescriptor }
    func windowDidExitFullScreen(_ notification: Notification) { frameBeforeFullScreen = nil }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { frameBeforeFullScreen = nil }
    func windowDidMove(_ notification: Notification) { windows.layoutChanged() }
    func windowDidResize(_ notification: Notification) { windows.layoutChanged() }

    /// The size of another window, a little down and to the right of it.
    func placeBeside(_ other: MainWindowController) {
        guard let window, let frame = other.normalFrame else { return }
        window.setFrame(from: frame)
        window.setFrameTopLeftPoint(window.cascadeTopLeft(from: .zero))
    }

    func windowWillClose(_ notification: Notification) { windows.closed(self) }

    /// The window is closing for good.
    func tearDown() {
        statusTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
        panes.tearDown()
    }

    /// Other notes folders are about to be opened instead.
    func closeAll() {
        panes.closeAll()
        sidebar.select(nil)
        updateTitle()
    }

    // MARK: Tabs and panes

    @objc func newTab(_ sender: Any?) { panes.newTab() }

    /// ⌘W: the tab; then, with only an empty one left, the window.
    @objc func closeTab(_ sender: Any?) {
        if let key = NSApp.keyWindow, key !== window { key.performClose(sender); return }
        if !panes.closeActiveTab() { window?.performClose(sender) }
    }

    @objc func splitRight(_ sender: Any?) { panes.split(.horizontal) }
    @objc func splitDown(_ sender: Any?) { panes.split(.vertical) }
    @objc func moveTabToNewWindow(_ sender: Any?) {
        if let tab = panes.activeTab { windows.moveToNewWindow(tab, from: panes) }
    }
    @objc func selectNextTab(_ sender: Any?) { panes.selectNextTab() }
    @objc func selectPreviousTab(_ sender: Any?) { panes.selectPreviousTab() }
    @objc func selectNumberedTab(_ sender: NSMenuItem) { panes.selectTab(number: sender.tag) }

    /// The sidebar counts as the pane furthest left.
    @objc func focusPaneLeft(_ sender: Any?) {
        guard !sidebar.hasKeyboardFocus, !panes.focusPane(.left) else { return }
        if split.splitViewItems.first?.isCollapsed == false { sidebar.focusNotes() }
    }
    @objc func focusPaneRight(_ sender: Any?) {
        if sidebar.hasKeyboardFocus { panes.focusActiveTab() } else { panes.focusPane(.right) }
    }
    @objc func focusPaneAbove(_ sender: Any?) { if !sidebar.hasKeyboardFocus { panes.focusPane(.up) } }
    @objc func focusPaneBelow(_ sender: Any?) { if !sidebar.hasKeyboardFocus { panes.focusPane(.down) } }

    func focusNote() { panes.focusActiveTab() }

    func focusSidebar() {
        panes.cancelFocus()
        sidebar.focusNotes()
    }

    /// Files shown lately, newest first; the open one is first.
    var recentPaths: [String] = []

    /// Offers the notes shown lately, then the rest, newest first. The open
    /// one isn't among them, so Return goes back to the one before.
    @objc func goToNote(_ sender: Any?) {
        let current = content.fileURL?.path
        let rank = Dictionary(recentPaths.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let folder = sidebar.listedFolder
        let entries = (workspace.snapshot?.entries(in: folder?.url.path) ?? []).filter { $0.url.path != current }.sorted { a, b in
            let (x, y) = (rank[a.url.path] ?? .max, rank[b.url.path] ?? .max)
            if x != y { return x < y }
            if a.kind.isNote != b.kind.isNote { return a.kind.isNote }
            return a.modified > b.modified
        }
        panes.toggleJumpPanel(entries: entries, in: folder)
    }

    /// File name (with extension) on the first line, then its folder
    /// relative to the notes folder (the notes folder's name at the top
    /// level). The window's own title follows, for the Window menu.
    private func updateTitle() {
        defer { titleDay = Calendar.current.startOfDay(for: .now) }
        updateNeovimToolbarItem()
        guard let window else { return }
        let url = content.fileURL
        let folders = workspace.folders
        let rootName = url.flatMap { workspace.folder(of: $0)?.name } ?? (folders.count == 1 ? folders[0].name : folders.isEmpty ? "Yomi" : "\(folders.count) folders")
        if let search = content.search {
            window.title = search.pattern.isEmpty ? search.searchTitle : "Search: \(search.searchTitle)"
            window.subtitle = rootName
        } else if let diff = content.diff {
            window.title = diff.name
            window.subtitle = [workspace.folder(of: diff.folder)?.name, diff.version].compactMap { $0 }.joined(separator: "  ·  ")
        } else if let url = content.current?.fileURL {
            window.title = url.lastPathComponent
            let entry = workspace.entry(for: url)
            let folder = entry.map(workspace.place(of:)) ?? ""
            window.subtitle = (folder.isEmpty ? rootName : folder) + (entry.map { "  ·  " + Self.dateFormat.string(from: $0.modified) } ?? "")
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

    /// The day the title was set.
    private var titleDay: Date?
    /// "Today at 14:05", "20 Dec 2026 at 15:30".
    private static let dateFormat: DateFormatter = {
        let format = DateFormatter()
        format.dateStyle = .medium
        format.timeStyle = .short
        format.doesRelativeDateFormatting = true
        return format
    }()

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
    /// In the note, or edits the one the caret is in.
    @objc func viewImage(_ sender: Any?) { (content.current as? MarkdownEditorController)?.viewImageAtCaret() }
    @objc func insertDiagram(_ sender: Any?) { (content.current as? MarkdownEditorController)?.insertDiagram() }
    @objc func newDiagram(_ sender: Any?) { newNote(kind: .diagram) }

    private func newNote(kind: Workspace.NewNoteKind) { newNote(in: folderForNewNote, kind: kind) }

    /// Where a new note goes when no folder was asked for.
    private var folderForNewNote: URL? {
        // Beside the active note, unless the list doesn't show that folder's.
        let beside = content.current?.fileURL.flatMap { url in
            sidebar.listedFolder.map { $0.relativePath(of: url) == nil } == true ? nil : url.deletingLastPathComponent()
        }
        return workspace.folderForNewNotes ?? sidebar.folderForNewItems ?? beside
    }

    @objc func newNoteFromClipboard(_ sender: Any?) {
        guard let folder = folderForNewNote ?? folderForNewItems, let copied = ClipboardNote.read() else { return NSSound.beep() }
        perform {
            let name = ClipboardNote.name()
            var plain: String?
            let url: URL
            switch copied {
            case .text(let text, let copied):
                plain = copied
                url = try workspace.createNote(in: folder, named: CopiedText.name(for: text) ?? name, text: text)
            case .image(let data, let type):
                let image = try workspace.attach(data, named: "\(name).\(type)", in: folder)
                url = try workspace.createNote(in: folder, named: name, text: MarkdownLink.image(image, from: folder) + "\n")
            case .files(let files):
                let lines = try files.map { file in
                    let file = workspace.contains(file) ? file : try workspace.attach(file, to: folder.appendingPathComponent(name))
                    return NoteKind(url: file) == .image ? MarkdownLink.image(file, from: folder)
                        : MarkdownLink.link(file.lastPathComponent, path: MarkdownLink.relativePath(of: file, from: folder), place: nil)
                }
                url = try workspace.createNote(in: folder, named: files.count == 1 ? files[0].deletingPathExtension().lastPathComponent : name,
                                               text: lines.joined(separator: "\n\n") + "\n")
            }
            open(url)
            content.focusCurrentEditor()
            if let plain { (content.current as? MarkdownEditorController)?.letUndo(to: plain) }
        }
    }

    @objc func newFolder(_ sender: Any?) {
        newFolder(in: sidebar.folderForNewItems)
    }

    @objc func renameCurrent(_ sender: Any?) {
        content.withCurrentFile { [weak self] in self?.rename($0) }
    }

    @objc func trashCurrent(_ sender: Any?) {
        content.withCurrentFile { [weak self] in self?.trash([$0]) }
    }

    @objc func revealInFinder(_ sender: Any?) {
        if content.current?.fileURL != nil { content.withCurrentFile { [weak self] in self?.reveal($0) } }
        else if let url = workspace.folders.first?.url { reveal(url) }
    }

    /// Hides or shows the sidebar pane (it isn't a system sidebar, so
    /// NSSplitViewController's toggleSidebar doesn't apply).
    @objc func toggleNotesSidebar(_ sender: Any?) {
        guard let item = split.splitViewItems.first else { return }
        item.animator().isCollapsed.toggle()
    }

    @objc func toggleHistory(_ sender: Any?) { toggle(.history) }
    @objc func toggleBacklinks(_ sender: Any?) { toggle(.backlinks) }

    /// Shows it in the panel, or hides the panel if it's there already.
    private func toggle(_ mode: SidePanelController.Mode) {
        if panelItem.isCollapsed || panel.mode == mode { panelItem.animator().isCollapsed.toggle() }
        panel.show(mode)
    }

    @objc func showAsList(_ sender: Any?) { sidebar.show(.list) }
    @objc func showAsFolders(_ sender: Any?) { sidebar.show(.tree) }

    @objc func toggleRawSource(_ sender: Any?) {
        MarkdownDisplay.shared.rawSource.toggle()
    }

    /// Zoom applies to whatever is showing: images zoom, notes change text size.
    @objc func makeTextLarger(_ sender: Any?) {
        if let image = content.imageController { image.zoomIn(); return }
        MarkdownDisplay.shared.fontSize = min(28, MarkdownDisplay.shared.fontSize + 1)
    }

    @objc func makeTextSmaller(_ sender: Any?) {
        if let image = content.imageController { image.zoomOut(); return }
        MarkdownDisplay.shared.fontSize = max(11, MarkdownDisplay.shared.fontSize - 1)
    }

    @objc func makeTextStandardSize(_ sender: Any?) {
        if let image = content.imageController { image.zoomToFit(); return }
        MarkdownDisplay.shared.fontSize = EdmundTypography.fontSize
    }

    // MARK: Links to passages

    @objc func copyLinkToSelection(_ sender: Any?) { copyPassage { $0.link(path: $1) } }
    @objc func copyAsQuote(_ sender: Any?) { copyPassage { $0.quote(path: $1) } }

    private func copyPassage(_ markdown: (Passage, String) -> String) {
        guard let passage = content.passage else { return }
        let path = workspace.snapshot.flatMap { NoteLinks.path(to: passage.url, in: $0) } ?? passage.url.lastPathComponent
        Passage.pasteboard.clearContents()
        Passage.pasteboard.setString(markdown(passage, path), forType: .string)
    }

    // MARK: Git

    @objc func commitChangesNow(_ sender: Any?) {
        panes.flush()
        committer?.dismissFailure()
        committer?.commitAsAsked()
    }

    @objc func toggleAutoCommit(_ sender: Any?) {
        panes.flush()
        committer?.isEnabled.toggle()
    }

    @objc func toggleAutoSync(_ sender: Any?) { committer?.sync.isAutomatic.toggle() }

    @objc func pullChanges(_ sender: Any?) { committer.map { sync($0, .pull) } }
    @objc func pushChanges(_ sender: Any?) { committer.map { sync($0, .push) } }
    @objc func syncChanges(_ sender: Any?) { committer.map { sync($0, .sync) } }

    /// As asked for by the user, who is told if it fails.
    private func sync(_ committer: AutoCommitter, _ action: GitSync.Action) {
        committer.sync.run(action) { [weak self] problem in
            guard let problem, let window = self?.window else { return }
            let alert = NSAlert()
            alert.messageText = switch action {
            case .pull: "\u{201C}\(committer.folder.name)\u{201D} couldn\u{2019}t be pulled"
            case .push: "\u{201C}\(committer.folder.name)\u{201D} couldn\u{2019}t be pushed"
            case .sync: "\u{201C}\(committer.folder.name)\u{201D} couldn\u{2019}t be synced"
            }
            alert.informativeText = problem
            alert.beginSheetModal(for: window)
        }
    }

    /// For the notes folder the active tab is in, or else the first.
    private var committer: AutoCommitter? { (content.fileURL ?? content.diff?.folder).flatMap(git.committer(for:)) ?? git.all.first }

    /// The one the sidebar tells about: one with a problem before all.
    private var shownCommitter: AutoCommitter? { git.all.first(where: \.hasFailed) ?? committer }

    @objc private func statusClicked() {
        guard let committer = shownCommitter, let (title, message) = committer.failure, let window else { return }
        let isSync = committer.sync.problem == message
        let alert = NSAlert()
        alert.messageText = workspace.folders.count > 1 ? "\(title) in \u{201C}\(committer.folder.name)\u{201D}" : title
        alert.informativeText = message
        alert.addButton(withTitle: "Try Again")
        alert.addButton(withTitle: "Close")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            if isSync { self?.sync(committer, committer.sync.lastAction) } else { committer.dismissFailure() }
        }
    }

    /// Puts back a file as it was in a commit, in a commit of its own. What it
    /// is now is committed first, or else the user is asked: `agreed` is what
    /// they said can be lost.
    private func restore(_ file: Comparison.File, in repository: GitRepository, losing agreed: DiskState? = nil) {
        guard let commit = file.new, let committer = git.committer(for: repository.notesRoot) else { return }
        let path = Comparison.shownPath(file.target)
        let target = repository.notesRoot.appendingPathComponent(path)
        performSaved { [weak self] files in
            // Before looking at what's there now, as this can take a while.
            let old = try await Task.detached(priority: .userInitiated) { try Workspace.OldVersion(of: file, at: commit, in: repository) }.value
            while true {
                try await files.save([target])
                let found = try await committer.commitBeforeReplacing(path)
                guard let self else { return }
                guard found.changes.isEmpty || found.state == agreed else {
                    return self.askToReplace(path) { self.restore(file, in: repository, losing: found.state) }
                }
                // Nothing else happens on this thread from here to the write.
                // If something did since the look above, that's not committed
                // and nobody was asked about it.
                self.workspace.flushDocuments()
                guard committer.isCurrent(found, for: target) else { continue }
                try self.workspace.restore(old, to: target)
                return committer.commitRestored(path, to: old.version) { error in
                    if let error { self.perform { throw error } }
                }
            }
        }
    }

    private func askToReplace(_ name: String, then replace: @escaping () -> Void) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Replace \u{201C}\(name)\u{201D}?"
        alert.informativeText = "It has changes that aren\u{2019}t committed. They\u{2019}ll be lost."
        alert.addButton(withTitle: "Replace").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { replace() } }
    }

    @objc private func gitStateChanged() {
        let committer = shownCommitter
        let text = committer?.statusText.map { workspace.folders.count > 1 ? "\(committer!.folder.name): \($0)" : $0 }
        sidebar.setStatus(text, detail: committer?.statusDetail, isError: committer?.hasFailed ?? false)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleNeovim(_:)):
            item.state = content.isShowingNeovim ? .on : .off
            return !workspace.folders.isEmpty && content.search == nil && content.diff == nil
        case #selector(insertDiagram(_:)):
            let editor = content.current as? MarkdownEditorController
            item.title = editor?.isInDiagram == true ? "Edit Diagram" : "Insert Diagram"
            return editor != nil && !MarkdownDisplay.shared.rawSource
        case #selector(viewImage(_:)):
            return (content.current as? MarkdownEditorController)?.isAtImage ?? false
        case #selector(makeTextStandardSize(_:)):
            item.title = content.imageController == nil ? "Actual Size" : "Zoom to Fit"
            return true
        case #selector(newNoteFromClipboard(_:)):
            return !workspace.folders.isEmpty && ClipboardNote.isAvailable
        case #selector(selectNumberedTab(_:)):
            return panes.hasTab(number: item.tag)
        case #selector(copyLinkToSelection(_:)), #selector(copyAsQuote(_:)):
            return content.hasPassage
        case #selector(commitChangesNow(_:)):
            return committer?.isRepository ?? false
        case #selector(pullChanges(_:)), #selector(pushChanges(_:)), #selector(syncChanges(_:)):
            return committer.map { $0.isRepository && $0.sync.activity == nil } ?? false
        case #selector(toggleAutoCommit(_:)):
            let committer = committer
            item.title = workspace.folders.count > 1 ? "Auto-Commit Changes in \u{201C}\(committer?.folder.name ?? "")\u{201D}" : "Auto-Commit Changes"
            item.state = committer.map { $0.isRepository && $0.isEnabled } ?? false ? .on : .off
            return committer?.isRepository ?? false
        case #selector(toggleAutoSync(_:)):
            let committer = committer
            item.title = workspace.folders.count > 1 ? "Sync \u{201C}\(committer?.folder.name ?? "")\u{201D} Automatically" : "Sync Automatically"
            item.state = committer.map { $0.isRepository && $0.sync.isAutomatic } ?? false ? .on : .off
            return committer?.isRepository ?? false
        case #selector(toggleHistory(_:)):
            item.title = panelItem.isCollapsed || panel.mode != .history ? "Show History" : "Hide History"
            return true
        case #selector(toggleBacklinks(_:)):
            item.title = panelItem.isCollapsed || panel.mode != .backlinks ? "Show Backlinks" : "Hide Backlinks"
            return true
        case #selector(showAsList(_:)):
            item.state = sidebar.mode == .list ? .on : .off
        case #selector(showAsFolders(_:)):
            item.state = sidebar.mode == .tree ? .on : .off
        case #selector(goBack(_:)): return panes.canGoBack
        case #selector(goForward(_:)): return panes.canGoForward
        case #selector(toggleRawSource(_:)):
            item.state = MarkdownDisplay.shared.rawSource ? .on : .off
            return content.current is MarkdownEditorController
        case #selector(showSearchResults(_:)):
            return !sidebar.pattern.isEmpty
        case #selector(searchInNote(_:)):
            return searchableNote != nil
        case #selector(selectNextTab(_:)), #selector(selectPreviousTab(_:)), #selector(moveTabToNewWindow(_:)):
            return panes.tabCount > 1
        case #selector(focusPaneLeft(_:)), #selector(focusPaneRight(_:)):
            return true
        case #selector(focusPaneAbove(_:)), #selector(focusPaneBelow(_:)):
            return panes.paneCount > 1
        case #selector(closeTab(_:)):
            return true
        case #selector(renameCurrent(_:)), #selector(trashCurrent(_:)):
            return content.current?.fileURL != nil
        default:
            break
        }
        return !workspace.folders.isEmpty
    }

    // MARK: File actions

    /// Creates the note, opens it, and puts the caret in it.
    func newNote(in folder: URL?, kind: Workspace.NewNoteKind) {
        guard let folder = folder ?? workspace.folderForNewNotes ?? folderForNewItems else { return }
        perform {
            let url = try workspace.createNote(in: folder, kind: kind)
            open(url)
            content.focusCurrentEditor()
        }
    }

    /// At the top of the notes folder that's listed, or else the one the
    /// active tab's note is in.
    private var folderForNewItems: URL? {
        (sidebar.listedFolder ?? content.fileURL.flatMap(workspace.folder(of:)) ?? workspace.folders.first { !$0.isMissing } ?? workspace.folders.first)?.url
    }

    func takeDropped(_ urls: [URL]) {
        let folders = urls.filter(\.hasDirectoryPath).filter { NotesFolder.exists($0) && (try? $0.resourceValues(forKeys: [.isPackageKey]))?.isPackage != true }
        if !folders.isEmpty { addNotesFolders(folders) }
        let files = urls.filter { !folders.contains($0) }
        if !files.isEmpty, let folder = folderForNewItems { transfer(files, into: folder, copy: true) }
    }

    func addNotesFolders(_ urls: [URL]) {
        perform { try urls.forEach(windows.add(folder:)) }
    }

    func removeNotesFolder(_ folder: NotesFolder) { windows.remove(folder) }

    func setPinnedInList(_ isPinned: Bool, _ entry: NoteEntry) { perform { try workspace.setPinnedInList(isPinned, entry) } }
    func setPinnedInFolder(_ isPinned: Bool, _ url: URL) { perform { try workspace.setPinnedInFolder(isPinned, url) } }

    func newFolder(in folder: URL?) {
        guard let folder = folder ?? folderForNewItems else { return }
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

    func rename(_ url: URL, to name: String) { performSaved { _ = try await $0.rename(url, to: name) } }

    @objc private func noteReplaced(_ notification: Notification) {
        guard let old = notification.userInfo?["old"] as? URL, let new = notification.userInfo?["new"] as? URL else { return }
        panes.followMove(from: old, to: new)
    }

    func trash(_ urls: [URL]) { performSaved { try await $0.trash(urls) } }

    func open(_ url: URL, in destination: PanesController.Destination) { open(url, line: nil, in: destination) }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func transfer(_ urls: [URL], into folder: URL, copy: Bool) {
        performSaved { _ = try await $0.transfer(urls, into: folder, copy: copy) }
    }

    /// Something that first waits for Neovim to save.
    private func performSaved(_ body: @escaping @MainActor (FileOperations) async throws -> Void) {
        Task { @MainActor [weak self, files = windows.files] in
            do { try await body(files) } catch { self?.perform { throw error } }
        }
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

    func windowDidResignKey(_ notification: Notification) { panes.flush() }

    // MARK: Toolbar

    private static let newNoteItem = NSToolbarItem.Identifier("newNote")
    private static let sidebarModeItem = NSToolbarItem.Identifier("sidebarMode")
    private static let sidebarToggleItem = NSToolbarItem.Identifier("sidebarToggle")
    private static let titleItem = NSToolbarItem.Identifier("title")
    private static let dividerItem = NSToolbarItem.Identifier("sidebarDivider")
    private static let navigationItem = NSToolbarItem.Identifier("navigation")
    private lazy var backButton = navigationButton("chevron.left", "Back", "Back (⌘[)", #selector(goBack(_:)))
    private lazy var forwardButton = navigationButton("chevron.right", "Forward", "Forward (⌘])", #selector(goForward(_:)))
    private static let neovimItem = NSToolbarItem.Identifier("neovim")
    private static let panelItemID = NSToolbarItem.Identifier("panel")
    private weak var neovimToolbarItem: NSToolbarItem?
    /// None is on while the panel is hidden. In the order of its modes.
    private let panelSwitch = ToolbarSwitch([
        ("clock.arrow.circlepath", "History", "Hide or show the git history (⌘Y)"),
        ("link", "Backlinks", "Hide or show the notes that link here (⇧⌘B)"),
    ], allowsNone: true)

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // The divider item tracks the sidebar's split divider, so what follows
        // it (the title, then the note buttons) sits over the content pane.
        [Self.sidebarModeItem, Self.sidebarToggleItem, Self.dividerItem, Self.navigationItem, Self.titleItem, .flexibleSpace, Self.neovimItem, Self.newNoteItem, Self.panelItemID]
    }

    /// On while Neovim mode is; the tooltip says what a click does.
    private func updateNeovimToolbarItem() {
        guard let item = neovimToolbarItem else { return }
        let on = content.isShowingNeovim
        let title = on ? "Back to Editor" : "Edit in Neovim"
        let button = (item.view as? ToolbarItemView)?.control as? ToolbarButton
        button?.set(symbol: "terminal", label: title)
        button?.isOn = on
        item.label = title
        item.menuFormRepresentation?.title = title
        item.toolTip = "\(title) (⌘E)"
    }

    private func navigationButton(_ symbol: String, _ label: String, _ toolTip: String, _ action: Selector) -> ToolbarButton {
        let button = ToolbarButton(symbol: symbol, label: label, size: NSSize(width: 26, height: 26), target: self, action: action)
        button.toolTip = toolTip
        button.isEnabled = false
        return button
    }

    private func updateNavigationButtons() {
        backButton.isEnabled = panes.canGoBack
        forwardButton.isEnabled = panes.canGoForward
    }

    private func updatePanelSwitch() {
        panelSwitch.selected = panelItem.isCollapsed ? nil : panel.mode.rawValue
    }

    /// A flat button; an item with an image of its own gets a glass one.
    private func buttonItem(_ id: NSToolbarItem.Identifier, _ symbol: String, _ label: String, toolTip: String, _ action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        item.view = ToolbarItemView(ToolbarButton(symbol: symbol, label: label, target: self, action: action))
        item.isBordered = false
        item.label = label
        item.toolTip = toolTip
        // In the » menu, when the window is too narrow for it.
        let menuItem = NSMenuItem(title: label, action: action, keyEquivalent: "")
        menuItem.target = self
        item.menuFormRepresentation = menuItem
        return item
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id == Self.sidebarModeItem {
            // The notes list / folder tree switch, left of the sidebar button.
            let item = NSToolbarItem(itemIdentifier: id)
            _ = sidebar.view  // configures the control
            item.view = ToolbarItemView(sidebar.modeControl)
            item.isBordered = false
            item.label = "View"
            return item
        }
        if id == Self.dividerItem {
            return NSTrackingSeparatorToolbarItem(identifier: id, splitView: split.splitView, dividerIndex: 0)
        }
        if id == Self.navigationItem {
            let item = NSToolbarItem(itemIdentifier: id)
            let stack = NSStackView(views: [backButton, forwardButton])
            stack.spacing = 0
            item.view = ToolbarItemView(stack)
            item.isBordered = false
            item.label = "Back and Forward"
            let menu = NSMenu()
            for (title, action) in [("Back", #selector(goBack(_:))), ("Forward", #selector(goForward(_:)))] {
                menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
            }
            let menuItem = NSMenuItem(title: item.label, action: nil, keyEquivalent: "")
            menuItem.submenu = menu
            item.menuFormRepresentation = menuItem
            return item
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
            return buttonItem(id, "sidebar.left", "Sidebar", toolTip: "Hide or show the sidebar (⌃⌘S)", #selector(toggleNotesSidebar(_:)))
        }
        if id == Self.neovimItem {
            let item = buttonItem(id, "terminal", "Edit in Neovim", toolTip: "", #selector(toggleNeovim(_:)))
            neovimToolbarItem = item
            updateNeovimToolbarItem()
            return item
        }
        if id == Self.panelItemID {
            let item = NSToolbarItem(itemIdentifier: id)
            item.view = ToolbarItemView(panelSwitch, trailing: 5)
            item.isBordered = false
            item.label = "History and Backlinks"
            // In the » menu, when the window is too narrow for it.
            let menu = NSMenu()
            for (title, action) in [("History", #selector(toggleHistory(_:))), ("Backlinks", #selector(toggleBacklinks(_:)))] {
                menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
            }
            let menuItem = NSMenuItem(title: item.label, action: nil, keyEquivalent: "")
            menuItem.submenu = menu
            item.menuFormRepresentation = menuItem
            return item
        }
        guard id == Self.newNoteItem else { return nil }
        return buttonItem(id, "square.and.pencil", "New Note", toolTip: "New Note", #selector(newNote(_:)))
    }
}
