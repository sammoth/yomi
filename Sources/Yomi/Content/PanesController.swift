import AppKit
import Bonsplit
import SwiftUI
import YomiCore

/// The window's main area: panes side by side or stacked, each with tabs.
/// Bonsplit has the layout and draws the tab bars; this has what's in each
/// tab. There's always at least one tab, empty if nothing is open.
///
/// Nearly everything acts on the active tab: the selected one in the
/// focused pane. Focus follows clicks and the keyboard focus.
@MainActor
final class PanesController: NSViewController, BonsplitDelegate, ContentHost {
    private let workspace: Workspace
    private let bonsplit: BonsplitController
    private var contents: [TabID: ContentViewController] = [:]
    /// Where the views of tabs that aren't selected wait (see TabHostView).
    private let parking = NSView()
    private unowned let windows: AppWindows
    var neovims: NeovimPool { windows.neovims }

    var searchPattern = SearchPattern.none
    /// The active tab changed, or what it shows did.
    var onChange: (() -> Void)?
    var onLeftNote: (() -> Void)?
    /// Something `layout` saves changed: tabs, panes or their sizes.
    var onLayoutChange: (() -> Void)?

    private var reportedActive: ContentViewController?
    /// Set while the change comes from the app, so keyboard focus stays put.
    private var keepsKeyboardFocus = false
    private var focusGeneration = 0
    private var linkDrag: LinkDrag?
    private var mouseMonitor: Any?
    private var responderObservation: NSKeyValueObservation?
    private var keyMonitor: Any?
    private var hadKeyboardFocus = false
    /// When nothing had keyboard focus any more after something here did.
    private var lostKeyboardFocus: Date?
    private var heldKeys: [NSEvent] = []

    init(windows: AppWindows) {
        self.windows = windows
        workspace = windows.workspace
        bonsplit = BonsplitController(configuration: Self.configuration, tabDragTransferRegistry: windows.tabDrags)
        super.init(nibName: nil, bundle: nil)
        bonsplit.delegate = self
        bonsplit.tabMiddleClickCapture = { AnyView(TabMiddleClick(action: $0)) }
        bonsplit.onExternalFileDrop = { [weak self] request in self?.drop(request) ?? false }
        bonsplit.onExternalTabDrop = { [weak self] request in self?.drop(request) ?? false }
        bonsplit.onTabDragEnd = { [weak self] tab, point in self?.tabDragEnded(tab, at: point) }
        bonsplit.canOpenDroppedFiles = { [weak self] urls in self.map { !$0.notes(in: urls).isEmpty } ?? false }
        bonsplit.fileDropTarget = { [weak self] pane, drag in self?.noteTaking(drag, in: pane) }
        sync()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { [mouseMonitor, keyMonitor].compactMap { $0 }.forEach(NSEvent.removeMonitor) }

    private static var configuration: BonsplitConfiguration {
        var configuration = BonsplitConfiguration()
        configuration.tabContextMenuActions = [.close, .closeToLeft, .closeToRight, .closeOthers, .moveToLeftPane, .moveToRightPane, .moveToNewWindow]
        configuration.contentViewLifecycle = .recreateOnSwitch
        configuration.appearance = .init(
            minimumPaneWidth: 200,
            minimumPaneHeight: 120,
            splitButtons: [
                .init(id: "newTab", systemImage: "plus", tooltip: "New Tab (⌘T)", action: .custom("newTab"), offersNewTerminal: true),
                .init(id: "splitRight", systemImage: "square.split.2x1", tooltip: "Split Right (⌘D)", action: .splitRight),
                .init(id: "splitDown", systemImage: "square.split.1x2", tooltip: "Split Down (⇧⌘D)", action: .splitDown),
            ],
            // Tab titles fade out just before the buttons.
            splitButtonBackdropEffect: .init(fadeWidth: 16, contentFadeWidth: 12, solidWidth: 0),
            enableAnimations: false,
            chromeColors: .init(backgroundHex: "#000000", borderHex: "#FFFFFF1F", accentHex: "#FFFFFFB3"))
        return configuration
    }

    override func loadView() {
        let root = ThemedBackgroundView()
        let hosting = NSHostingView(rootView: BonsplitView(controller: bonsplit) { [weak self] tab, _ in
            if let self { TabContentView(content: self.content(for: tab.id), parking: self.parking) }
        } emptyPane: { _ in
            Color.black
        })
        hosting.sizingOptions = []
        // Laid out below the title bar here, so nothing in it scrolls under
        // the bar.
        hosting.safeAreaRegions = []
        hosting.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(hosting)
        parking.isHidden = true
        root.addSubview(parking)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
    }

    // MARK: Tabs

    var active: ContentViewController {
        let pane = bonsplit.focusedPaneId ?? bonsplit.allPaneIds[0]
        if let tab = selectedTab(in: pane) { return content(for: tab) }
        // Only between a pane emptying and `sync` filling it.
        return reportedActive ?? contents.values.first ?? ContentViewController(workspace: workspace, host: self)
    }

    var all: [ContentViewController] { bonsplit.allTabIds.map(content(for:)) }
    var tabCount: Int { bonsplit.allTabIds.count }
    var paneCount: Int { bonsplit.allPaneIds.count }

    private func selectedTab(in pane: PaneID) -> TabID? {
        bonsplit.selectedTabId(inPane: pane) ?? bonsplit.tabIds(inPane: pane).first
    }

    private func content(for tab: TabID) -> ContentViewController {
        if let content = contents[tab] { return content }
        let content = arriving ?? ContentViewController(workspace: workspace, host: self)
        arriving = nil
        contents[tab] = content
        return content
    }

    private func tab(of content: ContentViewController) -> TabID? {
        contents.first { $0.value === content }?.key
    }

    enum Destination { case currentTab, newTab, rightPane, paneBelow, newWindow }

    /// Opens a file and returns the tab it's in. In the current tab, unless
    /// the focused pane already has a tab on it. `isFromPane` if what was
    /// clicked is in that pane, not beside the panes. `share` is how much of
    /// the space a new pane gets.
    @discardableResult
    func open(_ url: URL, line: Int? = nil, at place: NotePlace? = nil, in destination: Destination = .currentTab, share: Double? = nil,
              from search: SearchResultsController? = nil, link: LinkOrigin? = nil, isFromPane: Bool = false, returningTo spot: SearchHighlight.Spot? = nil) -> ContentViewController {
        if destination == .newWindow {
            return windows.open(url, line: line, at: place, link: link, from: windows.all.first { $0.panes === self }).panes.active
        }
        leavePlace()
        let wasMoving = isMoving
        isMoving = true
        defer {
            isMoving = wasMoving
            arrive(line != nil || place != nil || link != nil ? .jumped : .opened, link: link)
        }
        keepingKeyboardFocus {
            switch destination {
            case .currentTab:
                if let search = active.search {
                    selectNoteTab(search.noteTab, for: url)
                    search.noteTab = active
                } else if let diff = active.diff {
                    selectNoteTab(diff.noteTab, for: url)
                    diff.noteTab = active
                }
                if !active.isShowing(url), let pane = bonsplit.focusedPaneId,
                   let tab = bonsplit.tabIds(inPane: pane).first(where: { content(for: $0).isShowing(url) }) {
                    bonsplit.selectTab(tab)
                } else if active.isShowingNeovim, !active.isShowing(url) {
                    let content = active
                    takeNeovim(to: content, for: url) { content.open(url, line: line, at: place, returningTo: spot, from: search) }
                    return
                }
            case .newTab:
                if !active.isEmpty { newTab() }
            case .rightPane:
                if let pane = paneToTheRight(isFromPane: isFromPane) {
                    bonsplit.focusPane(pane)
                    if let tab = bonsplit.tabIds(inPane: pane).first(where: { content(for: $0).isShowing(url) }) {
                        bonsplit.selectTab(tab)
                    } else if !active.isEmpty { newTab() }
                } else { split(.horizontal, share: share, showing: nil) }
            case .paneBelow: if !active.isEmpty { split(.vertical, share: share, showing: nil) }
            case .newWindow: break
            }
            active.open(url, line: line, at: place, returningTo: spot, from: search)
        }
        return active
    }

    /// The pane that's there already for what opens to the right. Nil to split.
    private func paneToTheRight(isFromPane: Bool) -> PaneID? {
        guard let pane = bonsplit.focusedPaneId else { return nil }
        if let right = bonsplit.adjacentPane(to: pane, direction: .right) { return right }
        // For the sidebar and the panel, the last one opened may itself be it.
        return !isFromPane && bonsplit.adjacentPane(to: pane, direction: .left) != nil ? pane : nil
    }

    // MARK: Back and forward

    /// The note with the link that was followed, and its line if known.
    struct LinkOrigin: Equatable {
        var note: URL
        var line: Int?
    }

    /// Something that was the active tab's.
    private struct Step {
        weak var content: ContentViewController?
        /// Nil for a search, a difference or a note's diagram, which only its tab has.
        var url: URL?
        var link: LinkOrigin?
        var spot: SearchHighlight.Spot?
        let cause: Cause
        let date = Date()

        func isSame(as other: Step) -> Bool { content === other.content && url == other.url }
    }

    private enum Cause {
        /// Another tab or pane was selected.
        case switched
        case opened
        /// To a place in a note: a link, a search result.
        case jumped
    }

    private var trail = Trail<Step>()
    /// While a note opens, the tabs go through states that aren't steps.
    private var isMoving = false
    /// Where one can go changed, or the link that led to the active note.
    var onTrailChange: (() -> Void)?

    var canGoBack: Bool { trail.neighbour(-1) != nil }
    var canGoForward: Bool { trail.neighbour(1) != nil }

    /// The link the active note was reached by.
    var linkOrigin: LinkOrigin? {
        guard let step = trail.current, step.content === active, step.url == active.fileURL, active.noteDiagram == nil else { return nil }
        return step.link
    }

    /// A note shown for less than this was on the way to another.
    private static let passing: TimeInterval = 1

    /// Remembers how the current step's note looks, for coming back to it.
    private func leavePlace() {
        guard !isMoving, let step = trail.current, let content = step.content, step.url != nil, content.noteURL == step.url,
              let spot = content.spot else { return }
        trail.current?.spot = spot
    }

    private func arrive(_ cause: Cause, link: LinkOrigin? = nil) {
        let active = active
        guard !isMoving, !isRestoring, active.fileURL != nil || active.search != nil || active.diff != nil else { return }
        let step = Step(content: active, url: active.noteURL, link: link, cause: cause)
        if let current = trail.current {
            if step.isSame(as: current), cause != .jumped { return }
            if cause == .switched {
                leavePlace()
                // To and fro between two tabs is no trail.
                for offset in [-1, 1] where trail.neighbour(offset)?.isSame(as: step) == true {
                    trail.move(by: offset)
                    onTrailChange?()
                    return
                }
            }
            let isPassing = cause != .jumped && current.cause != .jumped && Date().timeIntervalSince(current.date) < Self.passing
            trail.add(step, replacing: isPassing) { $0.isSame(as: $1) }
        } else {
            trail.add(step)
        }
        onTrailChange?()
    }

    func goBack() { go(-1) }
    func goForward() { go(1) }

    private func go(_ offset: Int) {
        leavePlace()
        defer { onTrailChange?() }
        while let step = trail.neighbour(offset) {
            let tab = step.content.flatMap { content in
                // It may be a search's by now.
                (content.noteURL == nil) == (step.url == nil) && !content.isEmpty ? tab(of: content) : nil
            }
            // Closed searches, and files that are gone, are left out.
            let isThere = step.url.map { FileManager.default.fileExists(atPath: $0.path) && workspace.folder(of: $0) != nil } ?? (tab != nil)
            guard isThere else { trail.removeNeighbour(offset); continue }
            trail.move(by: offset)
            isMoving = true
            defer { isMoving = false }
            if let tab { bonsplit.selectTab(tab) }
            if let url = step.url {
                if tab != nil, active.isShowing(url) {
                    if let spot = step.spot { active.go(to: spot, in: url) }
                } else {
                    open(url, returningTo: step.spot)
                }
            }
            trail.current?.content = active
            return
        }
    }

    func toggleNeovim() {
        let content = active
        guard !content.isShowingNeovim, let url = content.fileURL else { content.toggleNeovim(); return }
        takeNeovim(to: content, for: url) {
            if !content.isShowingNeovim, content.fileURL == url { content.toggleNeovim() }
        }
    }

    /// The active tab's note in Neovim, once no other tab has it there.
    func editInNeovim(at line: Int?, focus: Bool) {
        let content = active
        guard let url = content.fileURL else { return }
        takeNeovim(to: content, for: url) {
            if content.fileURL == url { content.edit(inNeovimAt: line, focus: focus) }
        }
    }

    /// Two Neovims on one file would each have their own unsaved version, so
    /// a note is only ever shown in one. Before `content` opens it in Neovim,
    /// another tab showing it there, in any window, saves it and goes back to Yomi's view.
    /// If it can't be saved, or that Neovim doesn't answer (it's waiting at
    /// a prompt), that tab is selected instead.
    private func takeNeovim(to content: ContentViewController, for url: URL, then open: @escaping @MainActor () -> Void) {
        neovims.request += 1
        let request = neovims.request
        let others = windows.all.flatMap(\.panes.contents.values).filter { $0 !== content && $0.isShowingNeovim && $0.neovim != nil }
        guard !others.isEmpty else { open(); return }

        let wasShowing = content.current
        var unanswered = others
        var showing: [ContentViewController] = []
        func finish() {
            guard request == neovims.request else { return }
            // Closed, or showing something else by now.
            guard tab(of: content) != nil, content.current === wasShowing else { return }
            keepingKeyboardFocus(open)
        }
        func goTo(_ other: ContentViewController) {
            guard request == neovims.request else { return }
            neovims.request += 1
            for controller in windows.all where controller.panes.show(other) { controller.window?.makeKeyAndOrderFront(nil) }
        }
        for other in others {
            other.neovim?.session.saveAndFind(NeovimController.editableFile(for: url)) { [weak self] holding in
                guard let self, request == self.neovims.request else { return }
                unanswered.removeAll { $0 === other }
                switch holding {
                case .unsaved: goTo(other); return
                case .shown: showing.append(other)
                case .hidden: break
                }
                guard unanswered.isEmpty else { return }
                // The rest have saved, and nothing more can go wrong.
                var leaving = showing.count
                if leaving == 0 { finish() }
                for tab in showing {
                    tab.giveUpNeovim {
                        leaving -= 1
                        if leaving == 0 { finish() }
                    }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            MainActor.assumeIsolated { if let other = unanswered.first { goTo(other) } }
        }
    }

    /// Selects a tab. False if it isn't in this window.
    @discardableResult
    func show(_ content: ContentViewController) -> Bool {
        guard let tab = tab(of: content) else { return false }
        bonsplit.selectTab(tab)
        focusPane(of: content)
        return true
    }

    func newTab() {
        bonsplit.createTab(title: "", inPane: bonsplit.focusedPaneId)
    }

    /// Closes the active tab. False if there was nothing left to close: the
    /// only tab, and empty.
    func closeActiveTab() -> Bool {
        close(active)
    }

    @discardableResult
    private func close(_ content: ContentViewController) -> Bool {
        if tabCount > 1, let tab = tab(of: content) { return bonsplit.closeTab(tab) }
        guard !content.isEmpty else { return false }
        content.clear()
        onLeftNote?()
        return true
    }

    /// The window is closing: every tab saves and gives up its Neovim.
    func tearDown() {
        isRestoring = true
        [mouseMonitor, keyMonitor].compactMap { $0 }.forEach(NSEvent.removeMonitor)
        (mouseMonitor, keyMonitor) = (nil, nil)
        responderObservation = nil
        let closing = contents.values
        contents = [:]
        closing.forEach { $0.close() }
    }

    /// Closes everything but one empty tab (another folder is opening).
    func closeAll() {
        keepingKeyboardFocus {
            for tab in bonsplit.allTabIds.dropFirst() { bonsplit.closeTab(tab) }
            active.clear()
        }
        trail.removeAll()
        onTrailChange?()
    }

    func selectNextTab() { bonsplit.selectNextTab() }
    func selectPreviousTab() { bonsplit.selectPreviousTab() }

    /// A tab of the focused pane, counted from 1; 9 is the last, as in browsers.
    func selectTab(number: Int) { numberedTab(number).map(bonsplit.selectTab) }
    func hasTab(number: Int) -> Bool { numberedTab(number) != nil }
    private func numberedTab(_ number: Int) -> TabID? {
        guard let tabs = bonsplit.focusedPaneId.map(bonsplit.tabIds(inPane:)) else { return nil }
        return number == 9 ? tabs.last : tabs.indices.contains(number - 1) ? tabs[number - 1] : nil
    }
    /// Focuses the pane in that direction; false if there's none.
    @discardableResult
    func focusPane(_ direction: NavigationDirection) -> Bool {
        guard let pane = bonsplit.focusedPaneId, bonsplit.adjacentPane(to: pane, direction: direction) != nil else { return false }
        bonsplit.navigateFocus(direction: direction)
        return true
    }
    func split(_ orientation: SplitOrientation) { bonsplit.splitPane(orientation: orientation) }

    /// What dragging the active tab to its pane's edge does (for tests).
    func moveActiveTabToNewPane(_ orientation: SplitOrientation) {
        if let tab = tab(of: active) { bonsplit.splitPane(orientation: orientation, movingTab: tab, insertFirst: false) }
    }

    // MARK: Saving the layout

    /// Set while the panes are being rebuilt, half done, or closed for good.
    private var isRestoring = false

    func isActive(_ content: ContentViewController) -> Bool { content === active }

    /// The panes and tabs, to open again later. Nil with no files open.
    func layout() -> SavedLayout? {
        func saved(_ node: ExternalTreeNode) -> SavedLayout? {
            switch node {
            case .split(let split):
                guard let first = saved(split.first) else { return saved(split.second) }
                guard let second = saved(split.second) else { return first }
                return .split(.init(isStacked: split.orientation == "vertical", position: split.dividerPosition, first: first, second: second))
            case .pane(let node):
                guard let pane = bonsplit.allPaneIds.first(where: { $0.id.uuidString == node.id }) else { return nil }
                var tabs: [SavedLayout.Tab] = []
                var selected = 0
                for id in bonsplit.tabIds(inPane: pane) {
                    if id == selectedTab(in: pane) { selected = tabs.count }
                    if let tab = content(for: id).saved() { tabs.append(tab) }
                }
                guard !tabs.isEmpty else { return nil }
                return .pane(.init(tabs: tabs, selected: min(selected, tabs.count - 1), isFocused: pane == bonsplit.focusedPaneId))
            }
        }
        return saved(bonsplit.treeSnapshot())
    }

    /// Opens the panes and tabs of `layout` in place of a single empty tab.
    func restore(_ layout: SavedLayout, takesFocus: Bool = true) {
        let existing = { (tab: SavedLayout.Tab) in
            guard let path = tab.search == nil ? tab.path : tab.searchNote else { return true }
            guard let folder = self.workspace.folder(of: tab) else { return false }
            // One that's missing may be back later.
            return folder.isMissing || FileManager.default.fileExists(atPath: folder.url.appendingPathComponent(path).path)
        }
        guard tabCount == 1, active.isEmpty, let layout = layout.filtered(existing) else { return }
        isRestoring = true
        var focused: PaneID?
        func build(_ node: SavedLayout, in pane: PaneID) {
            switch node {
            case .split(let split):
                guard let second = bonsplit.splitPane(pane, orientation: split.isStacked ? .vertical : .horizontal,
                                                      initialDividerPosition: split.position) else { return build(split.first, in: pane) }
                build(split.first, in: pane)
                build(split.second, in: second)
            case .pane(let saved):
                let empty = bonsplit.tabIds(inPane: pane)
                let tabs = saved.tabs.compactMap { tab -> TabID? in
                    guard let id = bonsplit.createTab(title: "", inPane: pane) else { return nil }
                    content(for: id).restore(tab)
                    return id
                }
                for tab in empty {
                    bonsplit.closeTab(tab)
                    contents.removeValue(forKey: tab)?.viewIfLoaded?.removeFromSuperview()
                }
                if tabs.indices.contains(saved.selected) { bonsplit.selectTab(tabs[saved.selected]) }
                if saved.isFocused { focused = pane }
            }
        }
        build(layout, in: bonsplit.allPaneIds[0])
        bonsplit.focusPane(focused ?? bonsplit.allPaneIds[0])
        isRestoring = false
        if takesFocus {
            sync()
            focusActiveTab()
        } else { keepingKeyboardFocus { sync() } }
    }

    func splitTabBar(_ controller: BonsplitController, didChangeGeometry snapshot: LayoutSnapshot) { onLayoutChange?() }

    // MARK: Files

    func flush() { workspace.flushDocuments() }

    func followMove(from old: URL, to new: URL) {
        trail.updateAll { step in
            if let url = step.url { step.url = ContentViewController.moved(url, from: old, to: new) ?? url }
            if let note = step.link?.note { step.link?.note = ContentViewController.moved(note, from: old, to: new) ?? note }
        }
        all.forEach { $0.followMove(from: old, to: new) }
    }

    /// Closes the tabs on files (or in folders) that were just deleted.
    func closeTabs(on urls: [URL]) {
        let paths = urls.map(\.standardizedFileURL.path)
        for content in all {
            guard let path = content.fileURL?.standardizedFileURL.path,
                  paths.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) else { continue }
            contentFileVanished(content)
        }
    }

    /// Closes the tabs on what's in a notes folder.
    func closeTabs(in folder: NotesFolder) {
        for content in all {
            let url = content.fileURL ?? content.search?.query.note.map { URL(fileURLWithPath: $0) }
            if url.flatMap(folder.relativePath(of:)) != nil || content.search?.query.folder == folder.url.path || content.diff?.folder.path == folder.url.path
                || content.missing.flatMap(workspace.folder(of:)) === folder { contentFileVanished(content) }
        }
    }

    private func notes(in urls: [URL]) -> [URL] { urls.compactMap { workspace.entry(for: $0)?.url } }

    /// The view that takes a file dragged over a pane, and the drag it gets.
    /// Files from other apps go into the note there, if it takes files. Those
    /// from the sidebar do too in a markdown note, as links or images, except
    /// close to its edges. Otherwise they open, in tabs and splits.
    private func noteTaking(_ drag: any NSDraggingInfo, in pane: PaneID) -> (view: NSView, drag: any NSDraggingInfo)? {
        guard let tab = bonsplit.selectedTab(inPane: pane) else { return nil }
        let content = content(for: tab.id)
        switch content.current {
        case let markdown as MarkdownEditorController where drag.draggingSource != nil:
            let dragged = (drag.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
            let files = notes(in: dragged)
            let middle = content.view.bounds.insetBy(dx: Self.splitEdge, dy: Self.splitEdge)
            guard middle.contains(content.view.convert(drag.draggingLocation, from: nil)), !files.isEmpty, files.count == dragged.count else { return nil }
            if files.contains(where: { NoteKind(url: $0) == .image }) { return view(taking: drag, in: content.view).map { ($0, drag) } }
            // Over an image or table, the editor puts files above or below it.
            let textView = SearchHighlight.findTextView(in: content.view)
            let index = textView.map { $0.characterIndexForInsertion(at: $0.convert(drag.draggingLocation, from: nil)) }
            if let storage = textView?.textStorage, let index, index < storage.length,
               storage.attribute(Self.drawnBlock, at: index, effectiveRange: nil) != nil {
                return view(taking: drag, in: content.view).map { ($0, drag) }
            }
            // Elsewhere links go in as text where the pointer is, but not
            // inside another link.
            if linkDrag?.draggingSequenceNumber != drag.draggingSequenceNumber || linkDrag?.files != files {
                linkDrag = LinkDrag(drag, files: files)
            }
            guard let linkDrag else { return nil }
            linkDrag.drag = drag
            linkDrag.draggingLocation = drag.draggingLocation
            if let textView, let window = textView.window, let index,
               let end = MarkdownLink.end(ofSpanAround: index, in: textView.string as NSString) {
                let caret = window.convertFromScreen(textView.firstRect(forCharacterRange: NSRange(location: end, length: 0), actualRange: nil))
                linkDrag.draggingLocation = NSPoint(x: caret.minX, y: caret.midY)
            }
            linkDrag.text = files.map(markdown.model.link(to:)).joined(separator: "\n")
            return view(taking: linkDrag, in: content.view).map { ($0, linkDrag) }
        case is MarkdownEditorController, is PlainTextController, is RichTextController, is NeovimController:
            guard drag.draggingSource == nil else { return nil }
            return view(taking: drag, in: content.view).map { ($0, drag) }
        default: return nil  // viewers
        }
    }

    /// How close to a markdown note's edge a drop splits the pane.
    private static let splitEdge: CGFloat = 40

    /// The markdown engine's mark on the source of what it draws as a block.
    private static let drawnBlock = NSAttributedString.Key("RenderedBlockRange")

    /// The frontmost view that takes a drag, as AppKit would find it.
    private func view(taking drag: any NSDraggingInfo, in view: NSView) -> NSView? {
        guard !view.isHidden, view.visibleRect.contains(view.convert(drag.draggingLocation, from: nil)) else { return nil }
        for subview in view.subviews.reversed() {
            if let found = self.view(taking: drag, in: subview) { return found }
        }
        return Set(view.registeredDraggedTypes).isDisjoint(with: drag.draggingPasteboard.types ?? []) ? nil : view
    }

    /// Notes dropped on a pane or tab bar open there.
    private func drop(_ request: BonsplitController.ExternalFileDropRequest) -> Bool {
        let files = notes(in: request.urls)
        guard !files.isEmpty else { return false }
        for (i, file) in files.enumerated() {
            switch request.destination {
            case .insert(let pane, _):
                bonsplit.focusPane(pane)
                open(file, in: .newTab)
            case .split(let pane, let orientation, let first) where i == 0:
                bonsplit.focusPane(pane)
                split(orientation, first: first, showing: file)
            case .split:
                open(file, in: .newTab)
            }
        }
        return true
    }

    /// Splits the focused pane; the new one shows `url`, or nothing.
    private func split(_ orientation: SplitOrientation, first: Bool = false, share: Double? = nil, showing url: URL?) {
        let tab = Bonsplit.Tab(title: "")
        bonsplit.splitPane(orientation: orientation, withTab: tab, insertFirst: first, initialDividerPosition: share.map { first ? $0 : 1 - $0 })
        if let url { content(for: tab.id).open(url) }
    }

    // MARK: Search

    /// The sidebar's search changed. It takes over the highlights.
    func searchChanged(_ pattern: SearchPattern) {
        // Also called with the same search, when notes have changed.
        let isNew = pattern != searchPattern
        searchPattern = pattern
        for content in all {
            if isNew { content.prefersSidebarSearch = !pattern.isEmpty }
            content.updateHighlights()
        }
    }

    /// Opens a search in a tab of its own, or goes to the one there is. For
    /// the active note, without text, that's any search in it.
    func openSearch(_ query: SearchQuery) {
        let note = query.note == nil ? nil : active
        let same = all.first {
            guard let other = $0.search?.query else { return false }
            return query.text.isEmpty ? query.note != nil && other.note == query.note : other == query
        }
        if let same, let tab = tab(of: same) {
            bonsplit.selectTab(tab)
        } else {
            if !active.isEmpty { newTab() }
            active.showSearch(query)
            active.search?.noteTab = note
        }
        focusActiveTab()
    }

    /// Shows a difference from the history: in place of the one in the active
    /// tab, or else in a new tab. The keyboard stays in the history.
    func openDiff(_ comparison: Comparison, inNewTab: Bool = false) {
        let note = active.diff?.noteTab ?? active.search?.noteTab ?? (active.fileURL == nil ? nil : active)
        keepingKeyboardFocus {
            if !active.isEmpty, inNewTab || active.diff == nil { newTab() }
            if active.diff?.comparison != comparison { active.showDiff(comparison) }
            if let note { active.diff?.noteTab = note }
        }
    }

    var onRestore: ((Comparison.File, GitRepository) -> Void)?
    func content(_ content: ContentViewController, restore file: Comparison.File, in repository: GitRepository) { onRestore?(file, repository) }

    /// Selects the tab for a note picked in a search or a difference, or while
    /// one is active: never its own, which stays. That's `last`, the tab its
    /// last note went to, wherever in the window that's been moved since; else
    /// one with the note open; else an empty one on screen; else a new one.
    private func selectNoteTab(_ last: ContentViewController?, for url: URL) {
        let target = all.first { $0 === last && !$0.isShowingResults && $0.diff == nil } ?? all.first { $0.isShowing(url) }
            ?? visibleContents().first(where: \.isEmpty)
        if let target, let tab = tab(of: target) { bonsplit.selectTab(tab) } else { newTab() }
    }

    // MARK: ContentHost

    func contentChanged(_ content: ContentViewController) { sync() }
    func contentLeftNote(_ content: ContentViewController) { onLeftNote?() }

    func contentFileVanished(_ content: ContentViewController) {
        keepingKeyboardFocus { close(content) }
    }

    func content(_ content: ContentViewController, openResult url: URL, line: Int, in destination: Destination) {
        guard let tab = tab(of: content) else { return }
        bonsplit.selectTab(tab)
        open(url, line: line, in: destination, from: content.search, isFromPane: true)
        if destination != .newWindow { focusActiveTab() }
    }

    func contentSearchChanged(_ content: ContentViewController) {
        for note in contents.values where note.foundBy === content.results { note.updateHighlights() }
        // Not while its tab is closing.
        if tab(of: content) != nil { sync() }
    }

    func content(_ content: ContentViewController, open url: URL, at place: NotePlace?, from line: Int?, in destination: Destination) {
        if let tab = tab(of: content), content !== active { bonsplit.selectTab(tab) }
        open(url, at: place, in: destination, link: content.fileURL.map { LinkOrigin(note: $0, line: line) }, isFromPane: true)
        // Where the link was is out of sight, or in another pane.
        if destination == .newTab || destination == .rightPane { focusActiveTab() }
    }

    /// In a tab of its own, or the one it's in already.
    func content(_ content: ContentViewController, editDiagram index: Int, in note: URL) {
        guard let diagram = DiagramBlockTracker(note: workspace.textDocuments.document(for: note).text, index: index) else { return NSSound.beep() }
        let same = all.first { $0.fileURL?.path == note.path && $0.noteDiagram?.block == diagram.block && $0.noteDiagram != nil }
        if let same { show(same) } else {
            leavePlace()
            let wasMoving = isMoving
            isMoving = true
            defer {
                isMoving = wasMoving
                arrive(.opened)
            }
            newTab()
            active.openDiagram(diagram, in: note)
        }
        focusActiveTab()
    }

    func content(_ content: ContentViewController, preview url: URL, at place: NotePlace?, near point: NSPoint) -> LinkPreview? {
        preview(url, at: place, near: point)
    }

    func preview(_ url: URL, line: Int? = nil, at place: NotePlace? = nil, near point: NSPoint) -> LinkPreview {
        LinkPreview(url, line: line, at: place, workspace: workspace, in: view, near: view.convert(point, from: nil))
    }

    // MARK: Keeping up with Bonsplit

    /// Brings everything else in line with Bonsplit's tabs and panes: drops
    /// closed tabs' contents, titles tabs, and reports the active tab.
    private func sync() {
        if isRestoring { return }
        let tabs = Set(bonsplit.allTabIds)
        guard !tabs.isEmpty else {
            // The last tab was closed from its own close button.
            newTab()
            return
        }
        for (tab, content) in contents where !tabs.contains(tab) {
            contents[tab] = nil
            content.close()
            content.viewIfLoaded?.removeFromSuperview()
            onLeftNote?()
        }
        for tab in tabs {
            updateLabel(of: tab)
        }
        updateTabBar()

        let active = active
        arrive(.switched)
        if active !== reportedActive {
            reportedActive = active
            // Always when another tab had it, which may be out of sight now.
            let focus = viewIfLoaded?.window?.firstResponder as? NSView
            if !keepsKeyboardFocus || focus.map { $0.isDescendant(of: view) } == true { focusActiveTab() }
        }
        updateFocusBorder()
        onLayoutChange?()
        onChange?()
    }

    /// One note alone needs no tab bar: its name is in the title bar. With
    /// other windows it does, to be dragged to them by.
    func updateTabBar() {
        let visibility: TabBarVisibility = paneCount > 1 || windows.all.count > 1 ? .always : .multipleTabs
        if bonsplit.configuration.tabBarVisibility != visibility { bonsplit.configuration.tabBarVisibility = visibility }
    }

    private func updateLabel(of tab: TabID) {
        let content = content(for: tab)
        let (title, icon) = Self.label(for: content)
        let color: FolderColor?
        if let search = content.search, search.query.note == nil {
            color = workspace.folders.count > 1 ? workspace.folder(at: search.query.folder)?.color : nil
        } else {
            color = (content.fileURL ?? content.diff?.folder ?? content.search?.query.note.map { URL(fileURLWithPath: $0) }).flatMap(workspace.color(of:))
        }
        bonsplit.updateTab(tab, title: title, icon: .some(icon), iconColorHex: .some(color?.hex))
    }

    /// The notes folders' names or colours may have changed.
    func updateLabels() {
        if !isRestoring { bonsplit.allTabIds.forEach(updateLabel(of:)) }
    }

    private static func label(for content: ContentViewController) -> (String, String?) {
        if let search = content.search { return (search.searchTitle, "magnifyingglass") }
        if let diff = content.diff { return (diff.tabTitle, "clock.arrow.circlepath") }
        if let missing = content.missing { return (SearchQuery.name(ofNote: missing.searchNote ?? missing.path), "questionmark.folder") }
        guard let url = content.fileURL else { return (content.isShowingNeovim ? "Neovim" : "No note", content.isShowingNeovim ? "terminal" : nil) }
        let kind = NoteKind(url: url)
        if let diagram = content.noteDiagram { return ("\(url.deletingPathExtension().lastPathComponent): diagram \(diagram.index + 1)", "point.3.connected.trianglepath.dotted") }
        let title = kind == .markdown ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
        if content.isShowingNeovim { return (title, "terminal") }
        switch kind {
        case .markdown: return (title, "doc.text")
        case .plainText: return (title, "doc.plaintext")
        case .richText: return (title, "doc.richtext")
        case .html: return (title, "globe")
        case .diagram: return (url.deletingPathExtension().lastPathComponent, "point.3.connected.trianglepath.dotted")
        case .image: return (title, "photo")
        case .pdf, .other: return (title, "doc")
        }
    }

    func splitTabBar(_ controller: BonsplitController, didCreateTab tab: Bonsplit.Tab, inPane pane: PaneID) { sync() }
    func splitTabBar(_ controller: BonsplitController, didCloseTab tabId: TabID, fromPane pane: PaneID) { sync() }
    func splitTabBar(_ controller: BonsplitController, didSelectTab tab: Bonsplit.Tab, inPane pane: PaneID) { sync() }
    func splitTabBar(_ controller: BonsplitController, didMoveTab tab: Bonsplit.Tab, fromPane source: PaneID, toPane destination: PaneID) {
        sync()
        // Its view left the window on the way, losing keyboard focus.
        focusActiveTab()
    }
    func splitTabBar(_ controller: BonsplitController, didClosePane paneId: PaneID) { sync() }
    func splitTabBar(_ controller: BonsplitController, didFocusPane pane: PaneID) { sync() }

    func splitTabBar(_ controller: BonsplitController, didSplitPane originalPane: PaneID, newPane: PaneID, orientation: SplitOrientation) {
        if isRestoring { return }
        // A new pane starts on the note it was split from. So does the old
        // one when its only tab was dragged out to make the new pane.
        func fill(_ pane: PaneID, from other: PaneID) {
            guard let source = selectedTab(in: other).map(content(for:)), let url = source.fileURL else { return }
            // At the same place, if that's where the reader was.
            let editor = source.current.flatMap { SearchHighlight.findTextView(in: $0.view) }
            let place = editor.flatMap { editor in SearchHighlight.visibleCaretFraction(in: editor).map { (TextCaret.of(editor), $0) } }
            guard let tab = selectedTab(in: pane) else { return }
            content(for: tab).open(url)
            if let place { content(for: tab).current?.placeCaret(place.0, atFraction: place.1) }
        }
        if bonsplit.tabIds(inPane: newPane).isEmpty {
            bonsplit.createTab(title: "", inPane: newPane)
            fill(newPane, from: originalPane)
        } else if let left = selectedTab(in: originalPane), contents[left] == nil {
            fill(originalPane, from: newPane)
        }
        sync()
        if !keepsKeyboardFocus { focusActiveTab() }
    }

    func splitTabBar(_ controller: BonsplitController, didRequestNewTab kind: String, inPane pane: PaneID) {
        bonsplit.createTab(title: "", inPane: pane)
        bonsplit.focusPane(pane)
    }

    func splitTabBar(_ controller: BonsplitController, didRequestCustomAction identifier: String, inPane pane: PaneID) {
        if identifier == "newTab" { splitTabBar(controller, didRequestNewTab: identifier, inPane: pane) }
    }

    func splitTabBar(_ controller: BonsplitController, didRequestTabContextAction action: TabContextAction, for tab: Bonsplit.Tab, inPane pane: PaneID) {
        let tabs = bonsplit.tabIds(inPane: pane)
        guard let index = tabs.firstIndex(of: tab.id) else { return }
        switch action {
        case .close: bonsplit.closeTab(tab.id)
        case .closeToLeft: tabs[..<index].forEach { bonsplit.closeTab($0) }
        case .closeToRight: tabs[(index + 1)...].forEach { bonsplit.closeTab($0) }
        case .closeOthers: tabs.filter { $0 != tab.id }.forEach { bonsplit.closeTab($0) }
        case .moveToLeftPane, .moveToRightPane:
            if let target = bonsplit.adjacentPane(to: pane, direction: action == .moveToLeftPane ? .left : .right) {
                bonsplit.moveTab(tab.id, toPane: target)
            }
        case .moveToNewWindow: windows.moveToNewWindow(tab.id, from: self)
        default: break
        }
    }

    // MARK: Tabs moving between windows

    /// A tab's content on its way in, for the next tab that's created.
    private var arriving: ContentViewController?
    /// Its last tab was dragged to another window: closes when the drag ends.
    private var isLeftEmpty = false

    var activeTab: TabID? { tab(of: active) }

    /// Moves a tab here from another window as it is: the same views, so the
    /// caret, scrolling, undo and Neovim come along. The window it leaves
    /// closes if that was its only tab.
    func take(_ moving: TabID, from source: PanesController, to destination: BonsplitController.ExternalTabDropRequest.Destination? = nil,
              whileDragging: Bool = false) {
        guard source !== self, let content = source.contents[moving] else { return }
        if source.holdsKeyboardFocus(content) { source.view.window?.makeFirstResponder(nil) }
        // Straight from one window to the other (see TabHostView).
        _ = view
        park(content.view, in: parking)
        source.contents[moving] = nil
        content.host = self
        if source.tabCount > 1 {
            source.bonsplit.closeTab(moving)
        } else {
            // Nothing in it matters any more.
            source.isRestoring = true
            source.isLeftEmpty = true
        }

        let empty = tabCount == 1 && active.isEmpty ? tab(of: active) : nil
        keepingKeyboardFocus {
            arriving = content
            switch destination {
            case .split(let pane, let orientation, let first):
                bonsplit.splitPane(pane, orientation: orientation, withTab: Bonsplit.Tab(title: ""), insertFirst: first)
            case .insert(let pane, let index):
                if let new = bonsplit.createTab(title: "", inPane: pane) {
                    // Counted without the new tab; reordering counts it.
                    if let index, let now = bonsplit.tabIds(inPane: pane).firstIndex(of: new) {
                        bonsplit.reorderTab(new, toIndex: index > now ? index + 1 : index)
                    }
                    bonsplit.focusPane(pane)
                }
            case nil:
                bonsplit.createTab(title: "", inPane: bonsplit.focusedPaneId)
            }
            arriving = nil
            // An empty tab was only there for want of another.
            if let empty { bonsplit.closeTab(empty) }
            if let tab = tab(of: content) { bonsplit.selectTab(tab) }
            content.updateHighlights()
        }
        sync()
        view.window?.makeKeyAndOrderFront(nil)
        focusActiveTab()
        if source.isLeftEmpty, !whileDragging { source.view.window?.close() }
    }

    /// A tab dragged here from another window.
    private func drop(_ request: BonsplitController.ExternalTabDropRequest) -> Bool {
        guard let source = windows.all.map(\.panes).first(where: { $0.contents[request.tabId] != nil }) else { return false }
        take(request.tabId, from: source, to: request.destination, whileDragging: true)
        return true
    }

    /// Dropped outside the windows, a tab gets one of its own there. A
    /// window's only tab takes the window along.
    func tabDragEnded(_ tab: TabID, at point: NSPoint?) {
        // Once AppKit is done with the drag.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let window = self.viewIfLoaded?.window else { return }
                if self.isLeftEmpty { window.close(); return }
                guard let point, self.contents[tab] != nil, !self.windows.contains(point) else { return }
                if self.tabCount > 1 {
                    self.windows.moveToNewWindow(tab, from: self, at: point)
                } else {
                    self.windows.place(window, under: point)
                }
            }
        }
    }

    /// The drag Bonsplit starts for the active tab (tests).
    func dragOfActiveTab() -> TabDragTransferRegistration? {
        guard let id = activeTab, let tab = bonsplit.tab(id), let pane = bonsplit.paneId(containing: id) else { return nil }
        return windows.tabDrags.register(.init(tab: tab, sourcePaneId: pane))
    }

    // MARK: Jump to a note

    private weak var jumpPanel: JumpPanel?

    /// ⌘P, over the panes; again closes it. `entries` in the order to offer.
    /// Offers `entries`, all in `folder` if there is one.
    func toggleJumpPanel(entries: [NoteEntry], in folder: NotesFolder?) {
        if let jumpPanel { jumpPanel.cancel(); return }
        // The search field's text is edited by a shared text view.
        let responder = view.window?.firstResponder
        let before = (responder as? NSTextView)?.isFieldEditor == true ? (responder as? NSTextView)?.delegate as? NSView : responder as? NSView
        let panel = JumpPanel(entries: entries, place: folder == nil ? workspace.place(of:) : \.folderPath, folder: folder?.name)
        panel.onPick = { [weak self] url, destination in
            self?.open(url, in: destination)
            self?.focusActiveTab()
        }
        panel.onCancel = { [weak self, weak before] in
            if let before, before.window != nil { before.window?.makeFirstResponder(before) } else { self?.focusActiveTab() }
        }
        pin(panel, to: view)
        jumpPanel = panel
        panel.focus()
    }

    // MARK: Focus

    private func keepingKeyboardFocus(_ body: () -> Void) {
        let before = keepsKeyboardFocus
        keepsKeyboardFocus = true
        body()
        keepsKeyboardFocus = before
    }

    /// Puts keyboard focus in the active tab once it's in the window (a
    /// newly selected tab arrives with SwiftUI's next update).
    func focusActiveTab() {
        focusGeneration += 1
        let generation = focusGeneration
        func attempt(_ tries: Int) {
            guard generation == focusGeneration, let window = viewIfLoaded?.window else { return }
            let content = active
            if content.view.window === window, !content.view.isHiddenOrHasHiddenAncestor {
                if !holdsKeyboardFocus(content) {
                    window.makeFirstResponder(nil)
                    content.focusCurrentEditor()
                }
            } else if tries < 25 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { MainActor.assumeIsolated { attempt(tries + 1) } }
            }
        }
        DispatchQueue.main.async { MainActor.assumeIsolated { attempt(0) } }
    }

    /// Keyboard focus is going elsewhere after all.
    func cancelFocus() { focusGeneration += 1 }

    /// Marks the pane that typing and menu commands go to, unless keyboard
    /// focus is in the sidebar. One pane alone needs no mark.
    private func updateFocusBorder() {
        guard isViewLoaded else { return }
        let responder = view.window?.firstResponder as? NSView
        let isHere = responder.map { $0.isDescendant(of: view) } ?? true  // nil: an image, or an empty tab
        let active = active
        for content in contents.values where content.isViewLoaded {
            content.showsFocus = isHere && paneCount > 1 && content === active
        }
    }

    /// Typing goes to the active tab now.
    var isTyping: Bool { view.window?.isKeyWindow == true && holdsKeyboardFocus(active) }

    private func holdsKeyboardFocus(_ content: ContentViewController) -> Bool {
        guard let responder = view.window?.firstResponder as? NSView else { return false }
        return content.isViewLoaded && responder.isDescendant(of: content.view)
    }

    private func focusPane(of content: ContentViewController) {
        guard let tab = tab(of: content), let pane = bonsplit.paneId(containing: tab), pane != bonsplit.focusedPaneId else { return }
        keepingKeyboardFocus { bonsplit.focusPane(pane) }
    }

    private func visibleContents() -> [ContentViewController] {
        bonsplit.allPaneIds.compactMap { selectedTab(in: $0).map(content(for:)) }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        guard let window = view.window, responderObservation == nil else { return }
        // Focus moved into another pane's editor (a click, Tab, find).
        responderObservation = window.observe(\.firstResponder) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let content = self.visibleContents().first(where: self.holdsKeyboardFocus) { self.focusPane(of: content) }
                self.updateFocusBorder()
                self.keyboardFocusMoved(in: window)
            }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.holdsKey(event) == true ? nil : event }
        }
        // Clicks in panes that take no keyboard focus: images, PDFs, nothing.
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.takesButton(event) == true ? nil : event }
        }
    }

    // Selecting a tab or splitting a pane takes notes' views out of the window
    // for a moment, and keyboard focus with them. What's typed then is kept
    // until a note has focus again.

    private func keyboardFocusMoved(in window: NSWindow) {
        if window.firstResponder === window {
            if hadKeyboardFocus { lostKeyboardFocus = Date() }
            hadKeyboardFocus = false
        } else {
            lostKeyboardFocus = nil
            hadKeyboardFocus = (window.firstResponder as? NSView)?.isDescendant(of: view) == true
            if !heldKeys.isEmpty { DispatchQueue.main.async { MainActor.assumeIsolated { self.typeHeldKeys() } } }
        }
    }

    private static let longestHold: TimeInterval = 0.5

    func holdsKey(_ event: NSEvent) -> Bool {
        guard let window = viewIfLoaded?.window, event.window === window else { return false }
        guard event.modifierFlags.isDisjoint(with: [.command, .control]), window.firstResponder === window,
              let lost = lostKeyboardFocus, Date().timeIntervalSince(lost) < Self.longestHold else {
            // Those before it go first.
            typeHeldKeys()
            return false
        }
        if heldKeys.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.longestHold) { [weak self] in MainActor.assumeIsolated { self?.typeHeldKeys() } }
        }
        heldKeys.append(event)
        return true
    }

    private func typeHeldKeys() {
        let keys = heldKeys
        heldKeys = []
        keys.forEach { viewIfLoaded?.window?.sendEvent($0) }
    }

    /// A mouse's own back and forward buttons go there. Others only focus.
    private func takesButton(_ event: NSEvent) -> Bool {
        if event.type == .otherMouseDown, event.buttonNumber == 3 || event.buttonNumber == 4 {
            guard event.window === viewIfLoaded?.window else { return false }
            if event.buttonNumber == 3 { goBack() } else { goForward() }
            return true
        }
        clicked(event)
        return false
    }

    private func clicked(_ event: NSEvent) {
        guard jumpPanel?.superview == nil, let window = view.window, event.window === window,
              let content = visibleContents().first(where: {
                  $0.isViewLoaded && $0.view.window === window && $0.view.bounds.contains($0.view.convert(event.locationInWindow, from: nil))
              }), content !== active else { return }
        focusPane(of: content)
        // If the click gave focus to nothing, typing mustn't go on in the
        // pane that had it.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let old = self.visibleContents().first(where: self.holdsKeyboardFocus), old !== self.active else { return }
                window.makeFirstResponder(nil)
            }
        }
    }
}

/// Puts a tab's view in its pane.
private struct TabContentView: NSViewRepresentable {
    let content: ContentViewController
    let parking: NSView

    func makeNSView(context: Context) -> TabHostView { TabHostView(parking: parking) }
    func updateNSView(_ host: TabHostView, context: Context) { host.content = content }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TabHostView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

/// Puts a tab's view out of sight, at the size it had, so nothing is laid out
/// again for nothing.
@MainActor
private func park(_ view: NSView, in parking: NSView) {
    let frame = view.frame
    parking.addSubview(view)
    view.translatesAutoresizingMaskIntoConstraints = true
    view.autoresizingMask = []
    view.frame = frame
}

/// Holds whichever tab's view is selected in a pane. A tab moving to another
/// pane is taken over by that pane's host.
///
/// Tabs' views never leave the window: SwiftUI would rebuild the markdown
/// editor (losing its caret and undo history), and Quick Look would close.
/// So a host takes a view only once it's in the window itself, and moves it
/// to a hidden parking view when another tab is selected or the pane goes.
private final class TabHostView: NSView {
    private let parking: NSView
    var content: ContentViewController? { didSet { if content !== oldValue { park(oldValue) }; take() } }

    init(parking: NSView) {
        self.parking = parking
        super.init(frame: .zero)
        clipsToBounds = true  // never over the next pane
    }

    required init?(coder: NSCoder) { fatalError() }

    private func take() {
        guard window != nil, let content, content.view.superview !== self else { return }
        pin(content.view, to: self)
        content.returnedToScreen()
    }

    private func park(_ content: ContentViewController?) {
        guard let view = content?.viewIfLoaded, view.superview === self else { return }
        // Typing mustn't go to a note that's out of sight.
        if let window, let focus = window.firstResponder as? NSView, focus.isDescendant(of: view) { window.makeFirstResponder(nil) }
        content?.leavesScreen()
        Yomi.park(view, in: parking)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { park(content) }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        take()
    }
}

/// A drag of notes from the sidebar, as the text view under it sees it: a
/// drag of the text of their links.
private final class LinkDrag: NSObject, NSDraggingInfo {
    var drag: any NSDraggingInfo
    let files: [URL]
    let draggingPasteboard = NSPasteboard.withUniqueName()
    var text = "" {
        didSet {
            guard text != oldValue else { return }
            draggingPasteboard.clearContents()
            draggingPasteboard.setString(text, forType: .string)
        }
    }

    init(_ drag: any NSDraggingInfo, files: [URL]) {
        self.drag = drag
        self.files = files
    }

    deinit { draggingPasteboard.releaseGlobally() }

    var draggingSourceOperationMask: NSDragOperation { .copy }
    /// Not the sidebar: to the text, this is text from elsewhere.
    var draggingSource: Any? { nil }
    var draggingDestinationWindow: NSWindow? { drag.draggingDestinationWindow }
    var draggingLocation = NSPoint.zero
    var draggedImageLocation: NSPoint { drag.draggedImageLocation }
    var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { drag.draggingSequenceNumber }
    var draggingFormation: NSDraggingFormation {
        get { drag.draggingFormation }
        set { drag.draggingFormation = newValue }
    }
    var animatesToDestination: Bool {
        get { drag.animatesToDestination }
        set { drag.animatesToDestination = newValue }
    }
    var numberOfValidItemsForDrop: Int {
        get { drag.numberOfValidItemsForDrop }
        set { drag.numberOfValidItemsForDrop = newValue }
    }
    var springLoadingHighlight: NSSpringLoadingHighlight { drag.springLoadingHighlight }
    func slideDraggedImage(to screenPoint: NSPoint) { drag.slideDraggedImage(to: screenPoint) }
    func resetSpringLoading() { drag.resetSpringLoading() }
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}

    /// AppKit's drags also answer messages of its own.
    override func forwardingTarget(for selector: Selector!) -> Any? { drag }
}
