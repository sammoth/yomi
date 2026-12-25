import AppKit
import WebKit
import YomiCore
import GhosttyUI

// Normal launch: `Yomi [folder…]`, with those besides the ones open last time.
//
// Snapshot mode, for checking rendering without a window on screen:
//   YOMI_SNAPSHOT=out.png Yomi <folder>
//   optional: YOMI_SELECT=<relative path>[#<zero-based line>][|<relative path>…]  YOMI_WIDTH  YOMI_HEIGHT  YOMI_DARK=1
//             YOMI_SIDEBAR=list|tree
//             YOMI_SEARCH=<query>  (typed into the search field before selecting)
//             YOMI_EARLY_SEARCH=<query>  (the same, before the notes are read)
//             YOMI_RESULTS=1       (then show all matches)
//             YOMI_RESULTS_CLICK=<CSS selector>  (then click that element in the results)
//             YOMI_FOCUS=<n>       (focus the editor after the n-th selection, 1-based)
//             YOMI_CLICK=<tooltip>:<chars>  (select the first <chars> characters, then click the button with that tooltip)
//             YOMI_CARET=<line>:<column>  (zero-based, UTF-16; set in the editor first)
//             YOMI_NVIM=1          (after selecting: switch to Neovim mode, with --clean)
//             YOMI_NVIM_KEYS=<keys> (then type these; \e is Escape, \r is Return)
//             YOMI_NVIM_OPEN=<relative path> (then pick this file in the sidebar)
//             YOMI_NVIM_EXIT=1     (then switch back to Yomi's view)
//             YOMI_NVIM_CMD_E=1    (then press ⌘E with the terminal focused, as AppKit routes it)
//             YOMI_NVIM_REENTER=<line>:<column> (then set the caret there and switch to Neovim again)
//             YOMI_WAIT=<seconds>  (extra wait before capture, e.g. for a timed commit)
//             YOMI_RENAME=<relative path>|<new name>  (after the append, before capture)
//             YOMI_APPEND=<text>  (appended to the open note, to exercise autosave)
//             YOMI_NEW=md|txt|rtfd  (after selecting: create a new note of that kind)
//             YOMI_TYPE=<text>     (then type this into whatever has focus)
//             YOMI_SPELL_TEST=<a>|<b>  (open a, toggle grammar checking, open b and check it
//                                   follows, toggle back there, then check a)
//             YOMI_DO=<step>;<step>…  (tabs and panes, 0.7 s apart; see PaneScript)
// It renders the main window off-screen (no Dock icon, never activates),
// writes a PNG and exits.

MainActor.assumeIsolated {
    let app = NSApplication.shared
    DiagramController.typeAsIs()
    let arguments = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
    let folders = arguments.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }

    if let output = ProcessInfo.processInfo.environment["YOMI_SNAPSHOT"] {
        Snapshot.run(folders: folders, output: URL(fileURLWithPath: output))
    } else {
        Settings.takeOver()
        let delegate = AppDelegate()
        delegate.initialFolders = folders
        app.delegate = delegate
        app.run()
    }
}

@MainActor
enum Snapshot {
    static func run(folders: [URL], output: URL) {
        if folders.isEmpty { fatalError("snapshot mode needs a folder argument") }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        // Ghostty's terminal code finds its app and config through the delegate.
        let ghosttyDelegate = GhosttyUI.AppDelegate()
        app.delegate = ghosttyDelegate
        app.mainMenu = MainMenu.build()

        let env = ProcessInfo.processInfo.environment
        let width = Double(env["YOMI_WIDTH"] ?? "") ?? 1100
        let height = Double(env["YOMI_HEIGHT"] ?? "") ?? 760
        let frame = NSRect(x: -30000, y: -30000, width: width, height: height)

        // Borderless by default: the macOS 26 sidebar material and toolbar are
        // composited outside the view tree, so a titled window's sidebar
        // captures blank. YOMI_TITLED=1 shows the title bar and toolbar instead.
        let style: NSWindow.StyleMask = env["YOMI_TITLED"] != nil
            ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView] : [.borderless]
        // The app is always dark (as AppDelegate sets it).
        app.appearance = NSAppearance(named: .darkAqua)
        let workspace = Workspace()
        let windows = AppWindows(workspace: workspace)
        windows.makeWindow = {
            let window = OffscreenWindow(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
            window.appearance = app.appearance
            window.setFrame(frame, display: true)
            return window
        }
        workspace.open(folders, remember: false)
        windows.restoreLayout()
        let controller = windows.all[0]
        let window = controller.window!
        // Only where the test says.
        let commands = env["YOMI_SOCKET"] == nil ? nil : CommandServer(windows: windows)
        defer { commands?.stop() }
        if let mode = env["YOMI_SIDEBAR"] {
            controller.sidebar.show(mode == "tree" ? .tree : .list, remember: false)
        }

        if let query = env["YOMI_EARLY_SEARCH"] {
            NSLog("Yomi do: searches early, read=\(workspace.snapshot != nil)")
            controller.sidebar.setSearch(query)
        }

        /// Appends to the open markdown note, as an edit made in its editor.
        @MainActor func typeAtEnd(_ text: String) {
            (controller.content.current as? MarkdownEditorController)?.model.text += text
        }

        after(1.0) {
            if let steps = env["YOMI_DO"] { PaneScript(windows: windows).run(steps) }
            if let query = env["YOMI_SEARCH"] { controller.sidebar.setSearch(query) }
            if env["YOMI_RESULTS"] != nil {
                after(0.3) { controller.showSearchResults(nil) }
                // YOMI_RESULTS_CLICK=<CSS selector>: then click that element in the results.
                if let selector = env["YOMI_RESULTS_CLICK"] {
                    after(1.5) {
                        func views(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(views) }
                        let webView = views(controller.content.results.view).compactMap { $0 as? WKWebView }.first
                        let quoted = String(data: try! JSONSerialization.data(withJSONObject: selector, options: .fragmentsAllowed), encoding: .utf8)!
                        webView?.evaluateJavaScript("document.querySelector(\(quoted)).click()") { _, error in
                            NSLog("Yomi: clicked \(selector) error=\(String(describing: error))")
                        }
                    }
                }
            }
            // Several paths separated by | are opened in turn, 0.5 s apart.
            let paths = (env["YOMI_SELECT"] ?? "").split(separator: "|").map(String.init)
            if let click = env["YOMI_CLICK"]?.split(separator: ":"), click.count == 2, let chars = Int(click[1]) {
                after(Double(paths.count) * 0.5 + 0.6) {
                    guard let view = controller.content.current?.view, let textView = SearchHighlight.findTextView(in: view) else { return }
                    window.makeFirstResponder(textView)
                    textView.setSelectedRange(NSRange(location: 0, length: chars))
                    func views(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(views) }
                    let button = views(view).compactMap { $0 as? NSButton }.first { $0.toolTip == String(click[0]) }
                    button?.performClick(nil)
                    NSLog("Yomi: clicked \(click[0]): \(button != nil)")
                }
            }
            if let kind = env["YOMI_NEW"] {
                after(Double(paths.count) * 0.5 + 0.3) {
                    switch kind {
                    case "txt": controller.newPlainTextNote(nil)
                    case "rtfd": controller.newRichTextNote(nil)
                    default: controller.newNote(nil)
                    }
                }
                if let typed = env["YOMI_TYPE"] {
                    after(Double(paths.count) * 0.5 + 1.0) {
                        NSLog("Yomi: typing into \(String(describing: window.firstResponder.map { type(of: $0) }))")
                        (window.firstResponder as? NSTextInputClient)?.insertText(typed, replacementRange: NSRange(location: NSNotFound, length: 0))
                    }
                }
            }
            if let spellPaths = env["YOMI_SPELL_TEST"]?.split(separator: "|").map(String.init), spellPaths.count == 2 {
                @MainActor func textView() -> NSTextView? {
                    controller.content.current.flatMap { SearchHighlight.findTextView(in: $0.view) }
                }
                @MainActor func log(_ step: String) {
                    let s = Settings.spelling
                    let tv = textView()
                    NSLog("Yomi spell \(step): setting=\(s.checkSpelling)/\(s.checkGrammar)/\(s.correctSpelling) view=\(tv.map { "\(type(of: $0)) \($0.isContinuousSpellCheckingEnabled)/\($0.isGrammarCheckingEnabled)/\($0.isAutomaticSpellingCorrectionEnabled)" } ?? "none")")
                }
                @MainActor func toggleGrammar() {
                    guard let tv = textView() else { return }
                    window.makeFirstResponder(tv)
                    // What the menu item calls (sendAction needs a key window).
                    tv.toggleGrammarChecking(nil)
                }
                let t = 0.8
                after(0.1) { controller.open(workspace.folders[0].url.appendingPathComponent(spellPaths[0])) }
                after(t) { log("1 first") }
                after(t + 0.3) { toggleGrammar(); log("2 toggled in first") }
                after(t + 1.0) { controller.open(workspace.folders[0].url.appendingPathComponent(spellPaths[1])) }
                after(t + 1.6) { log("3 second") }
                after(t + 1.9) { toggleGrammar(); log("4 toggled back in second") }
                after(t + 2.4) { controller.open(workspace.folders[0].url.appendingPathComponent(spellPaths[0])) }
                after(t + 3.4) { log("5 first again") }
            }
            if env["YOMI_HIDE_SIDEBAR"] != nil {
                after(Double(paths.count) * 0.5 + 0.3) { controller.toggleNotesSidebar(nil) }
            }
            if env["YOMI_CMD_E"] != nil {
                // ⌘E with the editor focused, routed as AppKit does: the window's views, then the menu.
                after(Double(paths.count) * 0.5 + 0.6) {
                    if let view = controller.content.current?.view, let textView = SearchHighlight.findTextView(in: view) {
                        window.makeFirstResponder(textView)
                    }
                    guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                       context: nil, characters: "e", charactersIgnoringModifiers: "e",
                                                       isARepeat: false, keyCode: 14) else { return }
                    let byViews = window.performKeyEquivalent(with: event)
                    let byMenu = byViews ? false : (NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false)
                    NSLog("Yomi: editor ⌘E handled by views=\(byViews) menu=\(byMenu) neovim=\(controller.content.isShowingNeovim)")
                    // Shortcuts used by more than one menu item.
                    func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) } }
                    var seen: [String: String] = [:]
                    for item in items(NSApp.mainMenu!) where !item.keyEquivalent.isEmpty {
                        let key = "\(item.keyEquivalentModifierMask.rawValue)-\(item.keyEquivalent)"
                        if let other = seen[key] { NSLog("Yomi: duplicate shortcut \(item.keyEquivalent) on \(other) and \(item.title)") }
                        seen[key] = item.title
                    }
                    NSLog("Yomi: menu shortcuts checked: \(seen.count)")
                    let owners = items(NSApp.mainMenu!).filter { $0.keyEquivalent == "e" && $0.keyEquivalentModifierMask == .command }
                    NSLog("Yomi: ⌘E belongs to \(owners.map(\.title))")
                    // Deliver that item's action the way the responder chain would reach the window controller.
                    if let item = owners.first, let action = item.action {
                        let enabled = controller.validateMenuItem(item)
                        _ = controller.perform(action, with: item)
                        NSLog("Yomi: after sending \(item.title) (enabled=\(enabled)): neovim=\(controller.content.isShowingNeovim)")
                    }
                }
            }
            if let caret = env["YOMI_CARET"]?.split(separator: ":").compactMap({ Int($0) }), caret.count == 2 {
                after(Double(paths.count) * 0.5 + 0.3) {
                    guard let view = controller.content.current?.view,
                          let textView = SearchHighlight.findTextView(in: view) else { return }
                    let text = textView.string as NSString
                    let start = Lines.start(of: caret[0], in: text)
                    textView.setSelectedRange(NSRange(location: min(start + caret[1], text.length), length: 0))
                }
            }
            if env["YOMI_NVIM"] != nil {
                let start = Double(paths.count) * 0.5 + 0.5
                after(start) { controller.toggleNeovim(nil) }
                if let keys = env["YOMI_NVIM_KEYS"] {
                    let text = keys.replacingOccurrences(of: "\\e", with: "\u{1b}").replacingOccurrences(of: "\\r", with: "\r")
                    // Once Neovim listens (the login shell can take a moment), plus a beat.
                    @MainActor func sendWhenReady(_ tries: Int) {
                        guard let session = controller.neovim?.session else { return }
                        if FileManager.default.fileExists(atPath: session.socketPath) || tries > 60 {
                            after(0.5) { session.sendText(text) }
                        } else {
                            after(0.1) { sendWhenReady(tries + 1) }
                        }
                    }
                    after(start + 0.2) { sendWhenReady(0) }
                }
                if let other = env["YOMI_NVIM_OPEN"] {
                    after(start + 3) { controller.open(workspace.folders[0].url.appendingPathComponent(other)) }
                }
                if env["YOMI_NVIM_EXIT"] != nil {
                    after(start + 3.5) { controller.toggleNeovim(nil) }
                }
                if env["YOMI_NVIM_CMD_E"] != nil {
                    after(start + 3.5) {
                        controller.neovim?.focus()
                        NSLog("Yomi: before ⌘E first responder=\(String(describing: window.firstResponder.map { type(of: $0) })) neovim=\(controller.content.isShowingNeovim)")
                        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                           context: nil, characters: "e", charactersIgnoringModifiers: "e",
                                                           isARepeat: false, keyCode: 14) else { return }
                        // AppKit's order for key equivalents: the window's views, then the menu.
                        let byViews = window.performKeyEquivalent(with: event)
                        let byMenu = byViews ? false : (NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false)
                        NSLog("Yomi: ⌘E handled by views=\(byViews) menu=\(byMenu)")
                    }
                }
                if let again = env["YOMI_NVIM_REENTER"]?.split(separator: ":").compactMap({ Int($0) }), again.count == 2 {
                    after(start + 5.5) {
                        if let view = controller.content.current?.view, let textView = SearchHighlight.findTextView(in: view) {
                            let text = textView.string as NSString
                            let lineStart = Lines.start(of: again[0], in: text)
                            textView.setSelectedRange(NSRange(location: min(lineStart + again[1], text.length), length: 0))
                        }
                        controller.toggleNeovim(nil)
                    }
                }
            }
            for (i, path) in paths.enumerated() {
                let parts = path.split(separator: "#", maxSplits: 1).map(String.init)
                let line = parts.count > 1 ? Int(parts[1]) : nil
                after(Double(i) * 0.5) { controller.open(workspace.folders[0].url.appendingPathComponent(parts[0]), line: line) }
                if env["YOMI_FOCUS"].flatMap({ Int($0) }) == i + 1 {
                    after(Double(i) * 0.5 + 0.3) {
                        if let view = controller.content.current?.view, let textView = SearchHighlight.findTextView(in: view) {
                            window.makeFirstResponder(textView)
                        }
                    }
                }
            }
            after(2.0 + Double(max(0, paths.count - 1)) * 0.5) {
                if let extra = env["YOMI_APPEND"] {
                    typeAtEnd(extra)
                }
                if let rename = env["YOMI_RENAME"]?.split(separator: "|").map(String.init), rename.count == 2 {
                    controller.rename(workspace.folders[0].url.appendingPathComponent(rename[0]), to: rename[1])
                    if let extra = env["YOMI_APPEND"] {
                        typeAtEnd(" (after rename)" + extra)
                    }
                }
                after(2.0 + (Double(env["YOMI_WAIT"] ?? "") ?? 0)) {
                    // The one in front by now.
                    let controller = windows.all.first { $0.window === OffscreenWindow.key } ?? windows.all.last ?? controller
                    let window = controller.window!
                    if env["YOMI_DEBUG"] != nil {
                        let textView = controller.content.current.flatMap { SearchHighlight.findTextView(in: $0.view) }
                        if let session = controller.neovim?.session {
                            NSLog("Yomi: nvim running=\(session.isRunning) socket=\(FileManager.default.fileExists(atPath: session.socketPath)) file=\(NeovimSession.remote("expand('%:p')", socket: session.socketPath) ?? "nil") lines=\(NeovimSession.remote("line('$')", socket: session.socketPath) ?? "nil") cursor=\(NeovimSession.remote("line('.')", socket: session.socketPath) ?? "nil"):\(NeovimSession.remote("col('.')", socket: session.socketPath) ?? "nil") at=\(NeovimSession.remote("getline('.')[col('.')-1:]", socket: session.socketPath) ?? "nil") search=\(NeovimSession.remote("@/", socket: session.socketPath) ?? "nil") term=\(NeovimSession.remote("$TERM", socket: session.socketPath) ?? "nil") buffers=\(NeovimSession.remote("len(getbufinfo({'buflisted':1}))", socket: session.socketPath) ?? "nil")")
                        }
                        func views(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(views) }
                        let bars = views(window.contentView!.superview!).filter { (String(describing: type(of: $0)).contains("Inspector") || String(describing: type(of: $0)).contains("TextFormatting")) && !$0.isHiddenOrHasHiddenAncestor }
                        NSLog("Yomi: inspector bars visible=\(bars.count) firstResponder=\(String(describing: window.firstResponder.map { type(of: $0) }))")
                        if env["YOMI_LIST_VIEWS"] != nil {
                            let names = Set(views(window.contentView!.superview!).filter { !$0.isHiddenOrHasHiddenAncestor }.map { String(describing: type(of: $0)) })
                            NSLog("Yomi: views \(names.sorted())")
                            NSLog("Yomi: accessories \(window.titlebarAccessoryViewControllers.map { "\(type(of: $0)) hidden=\($0.isHidden)" })")
                        }
                        if let scroll = controller.content.current.flatMap({ c in views(c.view).compactMap { $0 as? NSScrollView }.first }) {
                            NSLog("Yomi: scroll inset.top=\(scroll.contentInsets.top) origin.y=\(scroll.contentView.bounds.origin.y)")
                        }
                        if let tv = controller.content.current.flatMap({ SearchHighlight.findTextView(in: $0.view) }), let scroll = tv.enclosingScrollView {
                            let caret = TextCaret.of(tv)
                            NSLog("Yomi: editor caret line=\(caret.line + 1) byteCol=\(caret.byteColumn + 1) capture origin.y=\(scroll.contentView.bounds.origin.y)")
                        }
                        NSLog("Yomi: at capture: \(String(describing: controller.content.current.map { type(of: $0) })) highlights=\(textView.map { SearchHighlight.countHighlights(in: $0) } ?? -2)")
                    }
                    let view = window.contentView!.superview ?? window.contentView!
                    view.layoutSubtreeIfNeeded()
                    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                    view.cacheDisplay(in: view.bounds, to: rep)
                    // Web views draw out of process, so cacheDisplay leaves
                    // them blank: draw each one's own snapshot over its frame.
                    func views(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(views) }
                    let webViews = views(view).compactMap { $0 as? WKWebView }.filter { !$0.isHiddenOrHasHiddenAncestor }
                    @MainActor func finish() {
                        try? rep.representation(using: .png, properties: [:])?.write(to: output)
                        workspace.flushDocuments()
                        windows.neovims.stopAll()
                        windows.git.commitBeforeQuit()
                        exit(0)
                    }
                    var remaining = webViews.count
                    if remaining == 0 { finish() }
                    for webView in webViews {
                        if env["YOMI_DEBUG"] != nil {
                            var chain: [String] = [], next: NSView? = webView
                            while let v = next, chain.count < 14 { chain.append("\(type(of: v)) \(v.frame)"); next = v.superview }
                            NSLog("Yomi do: web view in " + chain.joined(separator: " < "))
                        }
                        webView.takeSnapshot(with: nil) { image, _ in
                            MainActor.assumeIsolated {
                                if let image {
                                    let frame = webView.convert(webView.bounds, to: view)
                                    NSGraphicsContext.saveGraphicsState()
                                    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                                    image.draw(in: view.isFlipped ? NSRect(x: frame.minX, y: view.bounds.height - frame.maxY, width: frame.width, height: frame.height) : frame)
                                    // What lies over the page.
                                    let above = webView.superview?.subviews.drop { $0 !== webView }.dropFirst().filter { !$0.isHidden && $0.frame.width > 0 } ?? []
                                    for over in above {
                                        guard let picture = over.bitmapImageRepForCachingDisplay(in: over.bounds) else { continue }
                                        over.cacheDisplay(in: over.bounds, to: picture)
                                        let frame = over.convert(over.bounds, to: view)
                                        picture.draw(in: view.isFlipped ? NSRect(x: frame.minX, y: view.bounds.height - frame.maxY, width: frame.width, height: frame.height) : frame)
                                    }
                                    NSGraphicsContext.restoreGraphicsState()
                                }
                                remaining -= 1
                                if remaining == 0 { finish() }
                            }
                        }
                    }
                }
            }
        }
        app.run()
    }

    private static func after(_ seconds: Double, _ body: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated(body) }
    }
}

extension WKWebView {
    /// As when macOS ends the page's process: WebKit's own way isn't reported.
    func endProcess() {
        if let process = value(forKey: "_webProcessIdentifier") as? pid_t, process > 0 { NSLog("Yomi do: ended page process \(process): \(kill(process, SIGKILL) == 0)") }
    }
}

/// A titled window that stays where it's put, even off every screen.
final class OffscreenWindow: NSWindow {
    /// The last one brought to the front.
    static weak var key: NSWindow?

    /// Where the pointer is said to be.
    var pointer: NSPoint?
    override var mouseLocationOutsideOfEventStream: NSPoint { pointer ?? super.mouseLocationOutsideOfEventStream }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    /// Simulated clicks act as in the active app, instead of only activating it.
    override var isKeyWindow: Bool { ProcessInfo.processInfo.environment["YOMI_DO"] != nil && Self.key === self }
    override func makeKeyAndOrderFront(_ sender: Any?) {
        let old = Self.key
        Self.key = self
        if old !== self, let old { NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: old) }
        orderFront(sender)
        if old !== self { NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: self) }
    }
    // AppKit's own would move it onto a screen.
    override func setFrame(from descriptor: NSWindow.PersistableFrameDescriptor) {
        let numbers = descriptor.split(separator: " ").compactMap { Double($0) }
        setFrame(NSRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]), display: true)
    }
    override func cascadeTopLeft(from point: NSPoint) -> NSPoint { NSPoint(x: frame.minX + 28, y: frame.maxY - 28) }
}


/// Drives tabs and panes for a snapshot, one step every 0.7 s:
///   open|newtab|right <path>   open a file here, in a new tab, in a pane to the right
///   split right|down, tab next|previous, pane left|right|above|below
///   dragout right|down (the tab, to its pane's edge), close, blank (new empty tab), focus (the editor), nvim (⌘E)
///   caret <line>:<column>, scrollby <points>, type <text>, undo, redo, keys <text> (into Neovim)
///   savelayout                 what's done a second after each change of the tabs
///   relaunch [layout]          save the layout, close everything, restore it (or the JSON given)
///   newwindow [path], window <n> (to the front), closewindow
///   lastwindow [menu title]    closes them all, then that command (or the Dock icon) brings the last back
///   detach [x,y]               the tab to a new window, or let go at a point on screen
///   movetab <n> <x>,<y>        the tab, dragged to window n and dropped there
///   query [/|~]<text>          in the search tab, as a regular expression or allowing typos (search too);
///   innote, select <at>,<len>|<text>  ⌥⌘G, and what's selected for it; result <n> [cmd]  click its n-th link
///   press <key>                such as cmd+opt+left, return, cmd+p
///   click <x>,<y>              what's at a point (from the top left), and a click there
///   finder|side <x>,<y>|<path> a file dropped at a point, from Finder or from the sidebar
///   addfolder <absolute path>, removefolder <name>, movefolder <name>|<index>, mv <from>|<to> (absolute)
///   transfer <path>|<folder>, newnote, link <path>|<link text>; `Name:path` is in that notes folder
///   write <path>|<text>, rename <path>|<name>, trash or delete <path>, search <query>, results
///   image                      which is shown, and its zoom; cmddoubleclick <x>,<y>; paste <as for clip>
///   newdiagram, insertdiagram, doubleclick <x>,<y>, pageawake (so a diagram's page draws), pagejs <JavaScript without semicolons>, pagetyping
///   typeopen <path>|<text>, pagecrash, drawcrash <Mermaid>  a note opened right after typing; the end of the pages' processes
///   sidebar list|tree, tree [open|close|closeall <path>, scroll <y>]  the rows of the folder tree
///   answer <button>            what's asked in a sheet, and its button (or one in the window) clicked
///   quit                       what's asked about then, without quitting
///   wait, log
@MainActor
struct PaneScript {
    let windows: AppWindows
    /// The window in front, which the steps are done in.
    private var controller: MainWindowController { windows.all.first { $0.window === OffscreenWindow.key } ?? windows.all.last! }
    private var window: NSWindow { controller.window! }

    func run(_ script: String) {
        for (i, step) in script.split(separator: ";").enumerated() {
            let parts = step.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1).map(String.init)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7 * Double(i + 1)) {
                MainActor.assumeIsolated { if !windows.all.isEmpty { perform(parts[0], parts.count > 1 ? parts[1] : "") } }
            }
        }
    }

    private var textView: NSTextView? { controller.content.current.flatMap { SearchHighlight.findTextView(in: $0.view) } }

    /// `Folder:path` is in the notes folder of that name; others are in the first.
    private func url(_ path: String) -> URL {
        let parts = path.split(separator: ":", maxSplits: 1).map(String.init)
        let folders = controller.workspace.folders
        if parts.count == 2, let folder = folders.first(where: { $0.name == parts[0] }) { return folder.url.appendingPathComponent(parts[1]) }
        return folders[0].url.appendingPathComponent(path)
    }

    private func perform(_ step: String, _ argument: String) {
        let pair = argument.split(separator: "|", maxSplits: 1).map(String.init)
        switch step {
        case "open": controller.open(url(argument))
        case "newtab": controller.open(url(argument), in: .newTab)
        case "right": controller.open(url(argument), in: .rightPane)
        case "split": argument == "down" ? controller.splitDown(nil) : controller.splitRight(nil)
        case "tab": argument == "next" ? controller.selectNextTab(nil) : controller.selectPreviousTab(nil)
        case "pane":
            switch argument {
            case "left": controller.focusPaneLeft(nil)
            case "right": controller.focusPaneRight(nil)
            case "above": controller.focusPaneAbove(nil)
            default: controller.focusPaneBelow(nil)
            }
        case "close": controller.closeTab(nil)
        case "dragout": controller.panes.moveActiveTabToNewPane(argument == "down" ? .vertical : .horizontal)
        case "newwindow": windows.open(argument.isEmpty ? nil : url(argument), from: controller)
        case "detach":
            let numbers = argument.split(separator: ",").compactMap { Double($0) }
            if numbers.count == 2, let tab = controller.panes.activeTab { controller.panes.tabDragEnded(tab, at: NSPoint(x: numbers[0], y: numbers[1])) }
            else { controller.moveTabToNewWindow(nil) }
        case "movetab":
            let words = argument.split(separator: " ")
            let numbers = words[1].split(separator: ",").compactMap { Double($0) }
            let (source, target) = (controller, windows.all[Int(words[0])! - 1].window!)
            guard let tab = source.panes.activeTab, let registration = source.panes.dragOfActiveTab() else { break }
            let drag = FakeDrag(registration.pasteboardItem, at: NSPoint(x: numbers[0], y: target.contentView!.bounds.height - numbers[1]), in: target)
            let view = drag.destination
            drag.lastOperation = view?.draggingEntered(drag) ?? []
            let operation = view?.draggingUpdated(drag) ?? []
            drag.lastOperation = operation
            let done = operation != [] && view!.prepareForDragOperation(drag) && view!.performDragOperation(drag)
            if done { view?.concludeDragOperation(drag) } else { view?.draggingExited(drag) }
            withExtendedLifetime(registration) { NSLog("Yomi do: over \(view.map { String(describing: type(of: $0)) } ?? "nothing") operation=\(operation.rawValue) done=\(done)") }
            source.panes.tabDragEnded(tab, at: nil)
        case "window": windows.all[Int(argument)! - 1].window?.makeKeyAndOrderFront(nil)
        case "closewindow":
            let (closing, count) = (controller, windows.all.count)
            closing.close()
            OffscreenWindow.key = windows.front?.window
            let name = "window \(count)"
            weak let (released, panes) = (closing, closing.panes)
            for delay in [0.5, 3] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    MainActor.assumeIsolated { NSLog("Yomi do: closed \(name) after \(delay) s: released=\(released == nil) panes released=\(panes == nil)") }
                }
            }
        case "lastwindow":
            windows.layoutDefaults = MemoryDefaults()
            for controller in windows.all { controller.close() }
            NSLog("Yomi do: closed all, windows=\(windows.all.count)")
            func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) } }
            if let item = NSApp.mainMenu.map(items)?.first(where: { $0.title == argument }), let action = item.action {
                windows.restore(andDo: action, item)
            } else { windows.restoreLayout() }
            windows.layoutDefaults = nil
        case "press":
            // Such as cmd+opt+left: to the window, then the menus.
            var names = argument.split(separator: "+").map(String.init)
            let key = names.removeLast()
            let flags = names.reduce(into: NSEvent.ModifierFlags()) { $0.insert(["cmd": .command, "opt": .option, "shift": .shift, "ctrl": .control][$1] ?? []) }
            let special: [String: (UInt16, Int)] = ["return": (36, 13), "esc": (53, 27), "tab": (48, 9), "left": (123, NSLeftArrowFunctionKey),
                                                    "right": (124, NSRightArrowFunctionKey), "down": (125, NSDownArrowFunctionKey), "up": (126, NSUpArrowFunctionKey)]
            let characters = special[key].map { String(UnicodeScalar($0.1)!) } ?? key
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: characters,
                                               charactersIgnoringModifiers: characters, isARepeat: false, keyCode: special[key]?.0 ?? 0) else { break }
            if flags.isDisjoint(with: [.command, .control]) { window.sendEvent(event) }
            else {
                // The menu item's action goes straight to the window's
                // controller: AppKit only looks for it in the key window.
                // (Before the views, as Neovim's asks the menu itself.)
                func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) } }
                let item = NSApp.mainMenu.map(items)?.first { $0.keyEquivalent == characters && $0.keyEquivalentModifierMask == flags }
                if let item, let action = item.action, controller.responds(to: action), controller.validateMenuItem(item) {
                    controller.perform(action, with: item)
                } else if !window.performKeyEquivalent(with: event) {
                    if flags.contains(.command) { NSLog("Yomi do: \(argument) not taken") } else { window.sendEvent(event) }
                }
            }
        case "relaunch":
            // Closes everything and puts it back, as quitting and opening does.
            let defaults = MemoryDefaults()
            windows.layoutDefaults = defaults
            windows.saveLayout()
            let folders = controller.workspace.folders.map(\.url)
            let key = folders.map(\.path).sorted().joined(separator: "\n")
            let saved = (defaults.values["layouts"] as? [String: Data])?[key]
            NSLog("Yomi do: layout \(saved.flatMap { String(data: $0, encoding: .utf8) } ?? "none")")
            if !argument.isEmpty { defaults.values["layouts"] = [key: Data(argument.utf8)]; defaults.isLocked = true }
            let start = Date()
            windows.open(folders: folders, remember: false)
            NSLog("Yomi do: restored in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
            windows.layoutDefaults = nil
        case "blank": controller.newTab(nil)
        case "focus": controller.content.focusCurrentEditor()
        case "nvim": controller.toggleNeovim(nil)
        case "savelayout": _ = controller.saved()
        case "scrollby":
            // The note, as a trackpad does, in steps of 100 points.
            guard let clip = textView?.enclosingScrollView?.contentView else { break }
            for _ in 0..<(abs(Int(argument)!) / 100) {
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + (argument.hasPrefix("-") ? -100 : 100)))
                clip.enclosingScrollView?.reflectScrolledClipView(clip)
                clip.window?.displayIfNeeded()
            }
        case "caret":
            guard let textView else { break }
            let numbers = argument.split(separator: ":").compactMap { Int($0) }
            let text = textView.string as NSString
            textView.setSelectedRange(NSRange(location: min(Lines.start(of: numbers[0], in: text) + numbers[1], text.length), length: 0))
            textView.scrollRangeToVisible(textView.selectedRange())
        case "type": (window.firstResponder as? NSTextInputClient)?.insertText(argument, replacementRange: NSRange(location: NSNotFound, length: 0))
        case "typeopen":
            // <path>|<text>: typed in this note, and that one opened before the editor has passed it on.
            (window.firstResponder as? NSTextInputClient)?.insertText(pair[1], replacementRange: NSRange(location: NSNotFound, length: 0))
            controller.open(url(pair[0]))
        case "typeslowly":
            // <text>, a character every 50 ms, each to whatever has the keyboard's focus then.
            for (i, character) in argument.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05 * Double(i)) {
                    MainActor.assumeIsolated {
                        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                           windowNumber: window.windowNumber, context: nil, characters: String(character),
                                                           charactersIgnoringModifiers: String(character), isARepeat: false, keyCode: 0) else { return }
                        // As events that arrive do.
                        if controller.panes.holdsKey(event) { return NSLog("Yomi do: \(character) held") }
                        if !(window.firstResponder is NSTextInputClient) { NSLog("Yomi do: \(character) went to \(window.firstResponder.map { String(describing: type(of: $0)) } ?? "nothing")") }
                        window.sendEvent(event)
                    }
                }
            }
        case "undo": (window.firstResponder as? NSTextView)?.undoManager?.undo()
        case "redo": (window.firstResponder as? NSTextView)?.undoManager?.redo()
        case "keys": controller.content.neovim?.session.sendText(argument.replacingOccurrences(of: "\\e", with: "\u{1b}").replacingOccurrences(of: "\\r", with: "\r"))
        case "insertdiagram": controller.insertDiagram(nil)
        case "doubleclick", "cmddoubleclick":
            // <x>,<y>, with the first click's changes on screen before the second.
            let numbers = argument.split(separator: ",").compactMap { Double($0) }
            let point = NSPoint(x: numbers[0], y: window.contentView!.bounds.height - numbers[1])
            for count in 1...2 {
                func event(_ type: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: point, modifierFlags: step == "doubleclick" ? [] : .command, timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
                }
                NSApp.postEvent(event(.leftMouseUp), atStart: true)
                NSApp.sendEvent(event(.leftMouseDown))
                window.contentView!.layoutSubtreeIfNeeded()
            }
        case "click", "cmdclick", "winclick", "rightclick":
            let keys: NSEvent.ModifierFlags = ["cmdclick": .command, "winclick": [.command, .shift], "rightclick": [.command, .control]][step] ?? []
            // <x>,<y>, and for a slower one |<points it moves meanwhile>.
            let numbers = pair[0].split(separator: ",").compactMap { Double($0) }
            let content = window.contentView!
            let point = NSPoint(x: numbers[0], y: content.bounds.height - numbers[1])
            let hit = (content.superview ?? content).hitTest(point)
            NSLog("Yomi do: at \(argument): \(hit.map { String(describing: type(of: $0)) } ?? "nothing")")
            var down: NSEvent?
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: keys, timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                // The mouse up is queued, where a view tracking the mouse looks.
                if type == .leftMouseDown { down = event }
                else if pair.count > 1, let moved = Double(pair[1]) {
                    let to = NSPoint(x: point.x + moved, y: point.y)
                    for (type, delay) in [(NSEvent.EventType.leftMouseDragged, 0.05), (.leftMouseUp, 0.12)] where type == .leftMouseUp || moved != 0 {
                        guard let event = NSEvent.mouseEvent(with: type, location: to, modifierFlags: keys, timestamp: ProcessInfo.processInfo.systemUptime + delay,
                                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { NSApp.postEvent(event, atStart: false) }
                    }
                } else { NSApp.postEvent(event, atStart: true) }
            }
            if let down { NSApp.sendEvent(down) }
        case "hold", "drag", "letgo":
            // <x>,<y>: the mouse button goes down, moves, or up.
            let numbers = argument.split(separator: ",").compactMap { Double($0) }
            let type: NSEvent.EventType = step == "hold" ? .leftMouseDown : step == "drag" ? .leftMouseDragged : .leftMouseUp
            func event(_ type: NSEvent.EventType) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: NSPoint(x: numbers[0], y: window.contentView!.bounds.height - numbers[1]), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            // A view that got it may wait for the button to go up, and the next steps with it.
            let up = event(.leftMouseUp)!
            let release = DispatchWorkItem { NSLog("Yomi do: \(argument) wasn't held on a link"); NSApp.postEvent(up, atStart: false) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 1, execute: release)
            event(type).map(NSApp.sendEvent)
            release.cancel()
        case "point", "pushdown":
            // <x>,<y>: the pointer goes there, and the button down without
            // the view under it knowing, which could wait for it to go up.
            let numbers = argument.split(separator: ",").compactMap { Double($0) }
            let point = NSPoint(x: numbers[0], y: window.contentView!.bounds.height - numbers[1])
            (window as? OffscreenWindow)?.pointer = point
            guard let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { break }
            func tell(_ view: NSView) {
                if let table = view as? OpensRows { table.rowPointer.update() }
                view.subviews.forEach(tell)
            }
            tell(window.contentView!)
            var hit = window.contentView!.superview!.hitTest(point)
            if let button = hit as? NSButton {
                button.updateTrackingAreas()
                if step == "pushdown" { button.highlight(true) }
            }
            while let view = hit, !(view is OpensRows), !(view is WKWebView) { hit = view.superview }
            if let web = hit as? WKWebView { web.mouseMoved(with: event) }
            if step == "pushdown", let table = hit as? OpensRows { table.rowPointer.press(at: point) }
        case "webmenu":
            // <x>,<y>|<title>: the same in a web view.
            let numbers = pair[0].split(separator: ",").compactMap { Double($0) }
            LinkWebView.choice = pair[1]
            for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
                NSEvent.mouseEvent(with: type, location: NSPoint(x: numbers[0], y: window.contentView!.bounds.height - numbers[1]), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1).map(NSApp.sendEvent)
            }
        case "menu":
            // <x>,<y>, and |<title> to choose that: the menu for a right click, which isn't shown.
            let numbers = pair[0].split(separator: ",").compactMap { Double($0) }
            let content = window.contentView!
            let point = NSPoint(x: numbers[0], y: content.bounds.height - numbers[1])
            guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { break }
            PathLinks.menuEvent = event
            var view = (content.superview ?? content).hitTest(point)
            var menu = view?.menu(for: event)
            while menu == nil, let next = view?.superview { view = next; menu = next.menu(for: event) }
            if let menu { menu.delegate?.menuNeedsUpdate?(menu) }
            NSLog("%@", "Yomi do: menu \(menu?.items.map { "\($0.title)\($0.action.map { " \($0)" } ?? "")" } ?? [])")
            // In a submenu too, by the start of its title.
            for menu in [menu].compactMap({ $0 }) + (menu?.items.compactMap(\.submenu) ?? []) where pair.count > 1 {
                guard let index = menu.items.firstIndex(where: { $0.title.hasPrefix(pair[1]) }) else { continue }
                menu.performActionForItem(at: index)
                break
            }
        case "top":
            // What's at the top of the view, and how large the images are.
            guard let textView = controller.content.current.flatMap({ SearchHighlight.findTextView(in: $0.view) }), let scroll = textView.enclosingScrollView else { break }
            if let y = Double(argument) { scroll.contentView.scroll(to: NSPoint(x: 0, y: y)); scroll.reflectScrolledClipView(scroll.contentView) }
            let index = textView.characterIndexForInsertion(at: NSPoint(x: textView.textContainerOrigin.x + 1, y: textView.convert(scroll.contentView.bounds.origin, from: scroll.documentView).y + 1))
            var images = Set<String>()
            textView.textStorage?.enumerateAttributes(in: NSRange(location: 0, length: textView.textStorage!.length)) { attributes, _, _ in
                for (key, value) in attributes where key.rawValue.lowercased().contains("bounds") { images.insert("\(value)") }
            }
            NSLog("Yomi do: img top=\(index) y=\(Int(scroll.contentView.bounds.minY)) of \(Int(scroll.documentView!.frame.height)) wrap=\(Int(textView.textContainer!.size.width)) pane=\(Int(scroll.frame.width)) images=\(images)")
        case "column":
            // The text width setting, for this run only.
            var defaults = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
            defaults["editor.columnWidth"] = Double(argument)
            UserDefaults.standard.setVolatileDomain(defaults, forName: UserDefaults.argumentDomain)
            NotificationCenter.default.post(name: Settings.didChange, object: nil)
        case "resize":
            // <from>,<to>[,<step>]: the window's width, as by dragging its
            // edge; logs how long the steps take.
            let numbers = argument.split(separator: ",").compactMap { Double($0) }
            var times: [Double] = [], tops = Set<Int>()
            MarkdownEditorController.isDraggingInTest = true
            defer { MarkdownEditorController.isDraggingInTest = false }
            let by = numbers.count > 2 ? numbers[2] : 5
            for width in stride(from: numbers[0], through: numbers[1], by: numbers[0] < numbers[1] ? by : -by) {
                let start = CACurrentMediaTime()
                window.setFrame(NSRect(x: window.frame.minX, y: window.frame.minY, width: width, height: window.frame.height), display: true)
                CATransaction.flush()
                // What's put off until the next turn counts too.
                RunLoop.main.run(mode: .eventTracking, before: Date())
                times.append((CACurrentMediaTime() - start) * 1000)
                if let textView = controller.content.current.flatMap({ SearchHighlight.findTextView(in: $0.view) }), let scroll = textView.enclosingScrollView {
                    tops.insert(textView.characterIndexForInsertion(at: NSPoint(x: textView.textContainerOrigin.x + 1, y: textView.convert(scroll.contentView.bounds.origin, from: scroll.documentView).y + 1)))
                }
            }
            let sorted = times.sorted()
            NSLog("Yomi do: resize \(argument): \(times.count) steps, ms median=\(String(format: "%.1f", sorted[sorted.count / 2])) worst=\(String(format: "%.1f", sorted.last!)) mean=\(String(format: "%.1f", times.reduce(0, +) / Double(times.count))) tops=\(tops.sorted().prefix(8))")
        case "middle":
            // <x>,<y>, and |<x>,<y> to let go elsewhere.
            for (type, place) in [(CGEventType.otherMouseDown, pair[0]), (.otherMouseUp, pair.last!)] {
                let numbers = place.split(separator: ",").compactMap { Double($0) }
                let point = NSPoint(x: numbers[0], y: window.contentView!.bounds.height - numbers[1])
                guard let plain = NSEvent.mouseEvent(with: type == .otherMouseDown ? .otherMouseDown : .otherMouseUp, location: point, modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: 1, pressure: 1), let cg = plain.cgEvent else { continue }
                // Which button can only be set there.
                cg.setIntegerValueField(.mouseEventButtonNumber, value: 2)
                guard let event = NSEvent(cgEvent: cg) else { continue }
                NSLog("Yomi do: middle button=\(event.buttonNumber) at \(event.locationInWindow) in window=\(event.window === window)")
                NSApp.sendEvent(event)
            }
        case "finder", "side":
            // <x>,<y>|<path>: a file dragged from Finder or the sidebar, dropped there.
            let numbers = pair[0].split(separator: ",").compactMap { Double($0) }
            let drag = FakeDrag(url(pair[1]), at: NSPoint(x: numbers[0], y: window.contentView!.bounds.height - numbers[1]), in: window,
                                source: step == "side" ? controller.sidebar : nil)
            let view = drag.destination
            drag.lastOperation = view?.draggingEntered(drag) ?? []
            let operation = view?.draggingUpdated(drag) ?? []
            drag.lastOperation = operation
            let done = operation != [] && view!.prepareForDragOperation(drag) && view!.performDragOperation(drag)
            if done { view?.concludeDragOperation(drag) } else { view?.draggingExited(drag) }
            if view?.responds(to: #selector(NSDraggingDestination.draggingEnded(_:))) == true { view?.draggingEnded(drag) }
            NSLog("Yomi do: over \(view.map { String(describing: type(of: $0)) } ?? "nothing") operation=\(operation.rawValue) done=\(done)")
        case "notice": // The title of its button to click, if any.
            let notices = window.contentView!.descendants(of: DocumentNotice.self)
            NSLog("Yomi do: notices \(notices.map(\.problem))")
            notices.flatMap { $0.descendants(of: NSButton.self) }.first { $0.title == argument }?.performClick(nil)
        case "write": try? pair[1].write(to: url(pair[0]), atomically: true, encoding: .utf8); controller.workspace.rescan()
        case "delete": try? FileManager.default.removeItem(at: url(argument)); controller.workspace.rescan()
        case "rename": controller.rename(url(pair[0]), to: pair[1])
        case "addfolder": controller.addNotesFolders([URL(fileURLWithPath: argument)])
        case "removefolder": if let folder = controller.workspace.folders.first(where: { $0.name == argument }) { controller.removeNotesFolder(folder) }
        case "movefolder": if let folder = controller.workspace.folders.first(where: { $0.name == pair[0] }) { controller.workspace.move(folder, to: Int(pair[1])!) }
        case "limit": controller.sidebar.limit(to: controller.workspace.folders.first { $0.name == argument }?.url.path)
        case "iconcolors": Settings.iconColors = .init(rawValue: argument)!
        case "color": if let folder = controller.workspace.folders.first(where: { $0.name == pair[0] }) { controller.workspace.setColor(FolderColor(rawValue: pair[1])!, of: folder) }
        case "history":
            // Nothing, note or folder.
            if argument.isEmpty { controller.toggleHistory(nil) } else { controller.history.show(argument == "folder" ? .folder : .note) }
        case "backlinks": controller.toggleBacklinks(nil)
        case "pull": controller.pullChanges(nil)
        case "push": controller.pushChanges(nil)
        case "sync": controller.syncChanges(nil)
        case "commit": controller.commitChangesNow(nil)
        case "autocommit": controller.workspace.folders.forEach { windows.git.committer(for: $0.url)?.isEnabled = true }
        case "nocommit": controller.workspace.folders.forEach { windows.git.committer(for: $0.url)?.isEnabled = false }
        case "autosync": controller.workspace.folders.forEach { windows.git.committer(for: $0.url)?.sync.isAutomatic = true }
        case "backlink": controller.panel.backlinks.select([Int(argument)!])
        case "pick": controller.history.pick(Int(argument)!)
        case "restore": controller.content.diff.map { $0.restore(Int(argument)!) }
        case "source": controller.content.diff?.showsSource.toggle()
        case "expand": controller.history.expand(Int(argument)!)
        case "goto": controller.goToNote(nil)
        case "mv": try? FileManager.default.moveItem(atPath: pair[0], toPath: pair[1]); controller.workspace.folders.forEach { $0.checkAvailable() }
        case "transfer": controller.transfer([url(pair[0])], into: url(pair[1]), copy: false)
        case "newnote": controller.newNote(nil)
        case "newdiagram": controller.newDiagram(nil)
        // WebKit takes the offscreen window for a covered one, and pauses the page.
        case "pageawake":
            func views(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(views) }
            views(controller.panes.view).compactMap { $0 as? WKWebView }.forEach { $0.setValue(false, forKey: "windowOcclusionDetectionEnabled") }
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        // What WebKit does to what's typed, by its menu items' check marks.
        case "pagetyping":
            func views(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(views) }
            guard let page = controller.content.current.flatMap({ views($0.view).lazy.compactMap { $0 as? WKWebView }.first }) else { return }
            for name in ["toggleAutomaticSpellingCorrection:", "toggleAutomaticDashSubstitution:", "toggleAutomaticQuoteSubstitution:", "toggleAutomaticTextReplacement:"] {
                let item = NSMenuItem(title: name, action: NSSelectorFromString(name), keyEquivalent: "")
                _ = (page as NSUserInterfaceValidations).validateUserInterfaceItem(item)
                NSLog("%@", "Yomi do: page \(name) \(item.state == .on)")
            }
        // Runs in the tab's web page, and logs what it returns.
        case "pagecrash":
            func views(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(views) }
            views(controller.panes.view).compactMap { $0 as? WKWebView }.forEach { $0.endProcess() }
        case "drawcrash":
            // <Mermaid, with \n for line breaks>: drawn, and the page's process ended while at it.
            let code = argument.replacingOccurrences(of: "\\n", with: "\n")
            _ = DiagramDrawings.shared.drawing(of: code)
            DiagramDrawings.shared.endPageProcess()
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                MainActor.assumeIsolated { NSLog("Yomi do: drew \(DiagramDrawings.shared.drawing(of: code).map { "\($0)" } ?? "nothing yet")") }
            }
        case "pagejs":
            func views(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(views) }
            guard let page = controller.content.current.flatMap({ views($0.view).lazy.compactMap { $0 as? WKWebView }.first }) else { return }
            page.callAsyncJavaScript(argument, arguments: [:], in: nil, in: .page) { NSLog("%@", "Yomi do: page \($0)") }
        case "clip", "paste":
            // <type>|<text>, more after |||; type is string, html, rtf or a file's path (as file, png or tiff). With its shortcut.
            let board = NSPasteboard(name: .init("yomi-test-clip-\(getpid())"))
            ClipboardNote.pasteboard = board
            board.clearContents()
            for part in argument.components(separatedBy: "|||") {
                let pair = part.split(separator: "|", maxSplits: 1).map { $0.replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\s", with: ";") }
                switch pair[0] {
                case "string": board.setString(pair[1], forType: .string)
                case "html": board.setString(pair[1], forType: .html)
                case "png", "tiff", "rtf":
                    if let data = FileManager.default.contents(atPath: pair[1]) { board.setData(data, forType: ["png": .png, "tiff": .tiff][pair[0]] ?? .rtf) }
                case "files": board.writeObjects(pair[1].split(separator: ",").map { NSURL(fileURLWithPath: String($0)) })
                default: break
                }
            }
            if step == "clip" { perform("press", "shift+cmd+n") } else { textView?.paste(nil) }
        case "link": NSLog("Yomi do: \((controller.content.current as? MarkdownEditorController).map { "\($0.model.link(to: url(pair[0]))) → \($0.model.target(ofLink: pair[1])?.url.path ?? "nothing")" } ?? "no note")")
        case "select":
            // <at>,<len>, or text: the last place that has it.
            guard let textView else { break }
            let numbers = argument.split(separator: ",", omittingEmptySubsequences: false).map { Int($0) }
            if numbers.count == 2, let at = numbers[0], let length = numbers[1] {
                let all = NSRange(location: 0, length: (textView.string as NSString).length)
                textView.setSelectedRange(NSIntersectionRange(NSRange(location: at, length: length), all))
            } else { textView.setSelectedRange((textView.string as NSString).range(of: argument, options: .backwards)) }
        case "copylink", "copyquote":
            // With its shortcut, but not to the user's clipboard.
            Passage.pasteboard = NSPasteboard(name: .init("yomi-test-copy-\(getpid())"))
            perform("press", step == "copylink" ? "ctrl+cmd+c" : "shift+cmd+c")
            NSLog("%@", "Yomi do: \(Passage.pasteboard.string(forType: .string) ?? "nothing copied")")
        case "dragtext":
            // <x>,<y>|<link, quote, text or nothing>: what's selected in the active tab, dropped there.
            let numbers = pair[0].split(separator: ",").compactMap { Double($0) }
            guard let textView else { break }
            PassageDrop.choose = { choices, _, _, done in
                NSLog("Yomi do: choices \(choices.map(\.title))")
                if let kind = pair.count > 1 ? PassageDrop.Kind(rawValue: pair[1]) : nil { done(kind) }
            }
            let text = (textView.string as NSString).substring(with: textView.selectedRange())
            let drag = FakeDrag(text as NSString, at: NSPoint(x: numbers[0], y: window.contentView!.bounds.height - numbers[1]), in: window, source: textView)
            drag.mask = [.copy, .link, .generic, .move]
            let view = drag.destination
            drag.lastOperation = view?.draggingEntered(drag) ?? []
            let operation = view?.draggingUpdated(drag) ?? []
            drag.lastOperation = operation
            let done = operation != [] && view!.prepareForDragOperation(drag) && view!.performDragOperation(drag)
            if done { view?.concludeDragOperation(drag) } else { view?.draggingExited(drag) }
            if view?.responds(to: #selector(NSDraggingDestination.draggingEnded(_:))) == true { view?.draggingEnded(drag) }
            NSLog("Yomi do: over \(view.map { String(describing: type(of: $0)) } ?? "nothing") operation=\(operation.rawValue) done=\(done)")
        case "back": controller.goBack(nil)
        case "forward": controller.goForward(nil)
        case "where":
            NSLog("%@", "Yomi do: at \(controller.content.fileURL?.lastPathComponent ?? controller.content.search.map { "search \($0.searchTitle)" } ?? "nothing") y=\(Int(textView?.enclosingScrollView?.contentView.bounds.minY ?? -1)) selected=\(textView?.selectedRange().description ?? "-") tabs=\(controller.panes.tabCount) panes=\(controller.panes.paneCount) back=\(controller.panes.canGoBack) forward=\(controller.panes.canGoForward) windows=\(windows.all.count)")
        case "flash": NSLog("Yomi do: marked=\(textView.map { SearchHighlight.countHighlights(in: $0) } ?? -1) y=\(textView?.enclosingScrollView?.contentView.bounds.minY ?? -1)")
        case "text": NSLog("%@", "Yomi do: text \(textView?.string.debugDescription ?? "none")")
        case "follow": (controller.content.current as? MarkdownEditorController)?.model.onOpenLink?(argument, .currentTab, nil)
        case "trash": controller.trash([url(argument)])
        case "search":
            let mode: SearchQuery.Mode = argument.hasPrefix("/") ? .regex : argument.hasPrefix("~") ? .fuzzy : .words
            controller.sidebar.setSearch(mode == .words ? argument : String(argument.dropFirst()), mode: mode)
        case "results": controller.showSearchResults(nil)
        case "query":
            // query [/ or ~]<text>: a regular expression, or with typos.
            let mode: SearchQuery.Mode = argument.hasPrefix("/") ? .regex : argument.hasPrefix("~") ? .fuzzy : .words
            controller.content.search?.search(.init(mode == .words ? argument : String(argument.dropFirst()), mode: mode, note: controller.content.search?.query.note, folder: controller.content.search?.query.folder))
        case "innote": controller.searchInNote(nil)
        case "result":
            let words = argument.split(separator: " ")
            if let search = controller.content.search, let n = Int(words[0]), search.targets.indices.contains(n) {
                search.onOpen?(search.targets[n].0, search.targets[n].1, words.count > 1 ? .newTab : .currentTab)
            } else { NSLog("Yomi do: no result \(argument)") }
        case "sidebar": controller.sidebar.show(argument == "tree" ? .tree : .list, remember: false)
        case "tree":
            // open|close|closeall <path>, scroll <y>, or nothing: logs the rows.
            let tree = controller.sidebar.tree, view = tree.outlineView!
            let words = argument.split(separator: " ", maxSplits: 1).map(String.init)
            let row = words.count > 1 ? (0..<view.numberOfRows).first { (view.item(atRow: $0) as? TreeNode)?.path == url(words[1]).path } : nil
            switch words.first {
            case "open": view.expandItem(row.flatMap(view.item(atRow:)))
            case "close": view.collapseItem(row.flatMap(view.item(atRow:)))
            case "closeall": view.collapseItem(row.flatMap(view.item(atRow:)), collapseChildren: true)
            case "scroll": view.enclosingScrollView!.contentView.scroll(to: NSPoint(x: 0, y: Double(words[1])!))
            default: break
            }
            let rows = (0..<view.numberOfRows).compactMap { view.item(atRow: $0) as? TreeNode }
            NSLog("Yomi do:   tree y=\(view.enclosingScrollView!.contentView.bounds.minY) rows=\(rows.count) selected=\(view.selectedRowIndexes.map { rows[$0].name }) open=\(rows.filter(view.isItemExpanded).map(\.name)) saved=\(tree.state.map { "\($0.open.map { ($0 as NSString).lastPathComponent }) \($0.scroll)" } ?? "none")")
        case "quit": NSLog("Yomi do: may quit=\(windows.mayQuit())")
        case "answer":
            func buttons(_ view: NSView) -> [NSButton] { [view as? NSButton].compactMap { $0 } + view.subviews.flatMap(buttons) }
            let sheet = window.attachedSheet?.contentView
            NSLog("Yomi do: asked \(sheet.map { FindText.all(in: $0) } ?? "nothing")")
            (sheet ?? window.contentView).map(buttons)?.first { $0.title == argument && !$0.isHiddenOrHasHiddenAncestor }?.performClick(nil)
        case "image":
            // How the image that's shown is zoomed.
            NSLog("Yomi do: image \(controller.content.imageController.map { "\($0.fileURL?.lastPathComponent ?? "none") zoom=\($0.zoom) overlay=\($0 !== controller.content.current)" } ?? "none")")
        case "log": log()
        default: break
        }
        NSLog("Yomi do: \(step) \(argument)")
    }

    private func log() {
        for (i, controller) in windows.all.enumerated() { log(controller, name: "window \(i + 1)") }
    }

    private func log(_ controller: MainWindowController, name: String) {
        let panes = controller.panes
        let window = controller.window!
        if windows.all.count > 1 { NSLog("Yomi do:   \(name)\(window === OffscreenWindow.key ? " in front" : "") frame=\(window.frame)") }
        for content in panes.all {
            let textView = content.current.flatMap { SearchHighlight.findTextView(in: $0.view) }
            let caret = textView.map { "\(TextCaret.of($0))" } ?? "-"
            let y = textView?.enclosingScrollView?.contentView.bounds.origin.y ?? 0
            let focused = (window.firstResponder as? NSView)?.isDescendant(of: content.view) ?? false
            if let note = content.current as? MarkdownEditorController, !note.view.isHiddenOrHasHiddenAncestor { NSLog("%@", "Yomi do:   at the top: \(note.topText)") }
            if let diagram = content.noteDiagram { NSLog("Yomi do:   diagram \(diagram.index), in its note: \(diagram.block != nil)") }
            NSLog("Yomi do:   \(content === panes.active ? "*" : " ") \(content.fileURL?.lastPathComponent ?? content.search.map { "?\($0.searchTitle) \($0.query.mode) results=\(Set($0.targets.map(\.0)).count)/\($0.targets.count)" } ?? controller.panes.all.first { $0 === content }?.diff.map { "±\($0.tabTitle) \($0.summary)" } ?? "empty") [\(content.current.map { String(describing: type(of: $0)) } ?? "none")] shown=\(content.view.window != nil && !content.view.isHiddenOrHasHiddenAncestor) focus=\(focused) length=\(textView?.string.utf16.count ?? -1) caret=\(caret) y=\(Int(y)) of \(Int(textView?.enclosingScrollView?.documentView?.frame.height ?? 0)) wrap=\(Int(textView?.textContainer?.size.width ?? 0)) marks=\(textView.map(SearchHighlight.countHighlights) ?? -1) start=\((textView?.string.prefix(24)).map(String.init(describing:))?.debugDescription ?? "")")
        }
        NSLog("Yomi do:   keyboard=\(window.firstResponder.map { String(describing: type(of: $0)) } ?? "none") border=\(panes.all.filter(\.showsFocus).compactMap { $0.fileURL?.lastPathComponent })")
        if controller.history.isShown {
            NSLog("Yomi do:   history \(controller.history.scopeText) [\(controller.history.remoteText)] alert=\((window.attachedSheet?.contentView).map { FindText.all(in: $0) } ?? "") selected=\(controller.history.selectedTitle) \(controller.history.message) \(controller.history.rows.map { "\($0.title) (\($0.detail)) \($0.children.count)" })")
        }
        if controller.panel.backlinks.isShown { NSLog("Yomi do:   backlinks \(controller.panel.backlinks.summary)") }
        NSLog("Yomi do:   panes=\(panes.paneCount) tabs=\(panes.tabCount) title=\(window.title) | \(window.subtitle) dates=\(controller.workspace.snapshot?.entries.map { "\($0.relativePath) \($0.modified.formatted(.iso8601))" } ?? []) folders=\(controller.workspace.folders.map { $0.name + ($0.isMissing ? "?" : "") }) colors=\(controller.workspace.folders.map { $0.color?.rawValue ?? "-" }) listed=\(controller.sidebar.list.numberOfRows(in: controller.sidebar.list.tableView))\(controller.sidebar.listedFolder.map { " in \($0.name)" } ?? "") git=\(controller.sidebar.statusButton.isHidden ? "" : controller.sidebar.statusButton.title) sidebar=\(controller.sidebar.list.selectedEntry.map { controller.workspace.place(of: $0) + "/" + $0.url.lastPathComponent } ?? "none") nvims idle=\(panes.neovims.idle.count)")
    }
}

/// What a window says.
@MainActor
private enum FindText {
    static func all(in view: NSView) -> String {
        ([(view as? NSTextField)?.stringValue] + view.subviews.map { all(in: $0) }).compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " / ")
    }
}

/// Settings kept in memory, so tests leave the real ones alone.
private final class MemoryDefaults: UserDefaults {
    var values: [String: Any] = [:]
    var isLocked = false
    override func dictionary(forKey key: String) -> [String: Any]? { values[key] as? [String: Any] }
    override func set(_ value: Any?, forKey key: String) { if !isLocked { values[key] = value } }
}

/// A file being dragged, for PaneScript.
private final class FakeDrag: NSObject, NSDraggingInfo {
    let window: NSWindow
    let draggingLocation: NSPoint
    let draggingPasteboard = NSPasteboard(name: .init("yomi-test-drag-\(getpid())"))
    let draggingSource: Any?
    /// AppKit's own drags have this, for views without a `draggingUpdated`.
    var lastOperation: NSDragOperation = []
    @objc(_lastDragDestinationOperation) func lastDestinationOperation() -> UInt { lastOperation.rawValue }

    convenience init(_ file: URL, at point: NSPoint, in window: NSWindow, source: Any?) {
        self.init(file as NSURL, at: point, in: window, source: source)
    }

    init(_ item: NSPasteboardWriting, at point: NSPoint, in window: NSWindow, source: Any? = nil) {
        self.window = window
        draggingLocation = point
        draggingSource = source
        draggingPasteboard.clearContents()
        draggingPasteboard.writeObjects([item])
    }

    /// The view AppKit would give the drag to (its own private search).
    @MainActor var destination: NSView? {
        typealias Search = @convention(c) (NSView, Selector, UnsafePointer<NSPoint>, NSSet) -> NSView?
        let selector = NSSelectorFromString("_hitTest:dragTypes:")
        guard let root = window.contentView?.superview, root.responds(to: selector) else { return nil }
        var point = draggingLocation
        return unsafeBitCast(root.method(for: selector), to: Search.self)(root, selector, &point, NSSet(array: draggingPasteboard.types ?? []))
    }

    var draggingDestinationWindow: NSWindow? { window }
    /// The sidebar's folder tree only offers a move.
    var draggingSourceOperationMask: NSDragOperation { mask ?? (draggingSource == nil ? [.copy, .link, .generic, .move] : .move) }
    var mask: NSDragOperation?
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

private extension NSView {
    func descendants<T: NSView>(of type: T.Type) -> [T] {
        subviews.flatMap { ($0 as? T).map { [$0] } ?? [] + $0.descendants(of: type) }
    }
}
