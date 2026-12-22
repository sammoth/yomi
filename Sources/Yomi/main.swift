import AppKit
import WebKit
import GhosttyUI

// Normal launch: `Yomi [folder]`.
//
// Snapshot mode, for checking rendering without a window on screen:
//   YOMI_SNAPSHOT=out.png Yomi <folder>
//   optional: YOMI_SELECT=<relative path>[#<zero-based line>][|<relative path>…]  YOMI_WIDTH  YOMI_HEIGHT  YOMI_DARK=1
//             YOMI_SIDEBAR=list|tree
//             YOMI_SEARCH=<query>  (typed into the search field before selecting)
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
// It renders the main window off-screen (no Dock icon, never activates),
// writes a PNG and exits.

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let arguments = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
    let root = arguments.first.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }

    if let output = ProcessInfo.processInfo.environment["YOMI_SNAPSHOT"] {
        Snapshot.run(root: root, output: URL(fileURLWithPath: output))
    } else {
        let delegate = AppDelegate()
        delegate.initialRoot = root
        app.delegate = delegate
        app.run()
    }
}

@MainActor
enum Snapshot {
    static func run(root: URL?, output: URL) {
        guard let root else { fatalError("snapshot mode needs a folder argument") }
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
        let window = OffscreenWindow(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
        // The app is always dark (as AppDelegate sets it).
        window.appearance = NSAppearance(named: .darkAqua)
        app.appearance = window.appearance
        let workspace = Workspace()
        let controller = MainWindowController(workspace: workspace, window: window)
        window.setFrame(frame, display: true)
        window.orderBack(nil)
        workspace.open(root: root, remember: false)
        if let mode = env["YOMI_SIDEBAR"] {
            controller.sidebar.show(mode == "tree" ? .tree : .list, remember: false)
        }

        after(1.0) {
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
                after(0.1) { controller.open(workspace.root!.appendingPathComponent(spellPaths[0])) }
                after(t) { log("1 first") }
                after(t + 0.3) { toggleGrammar(); log("2 toggled in first") }
                after(t + 1.0) { controller.open(workspace.root!.appendingPathComponent(spellPaths[1])) }
                after(t + 1.6) { log("3 second") }
                after(t + 1.9) { toggleGrammar(); log("4 toggled back in second") }
                after(t + 2.4) { controller.open(workspace.root!.appendingPathComponent(spellPaths[0])) }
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
                    let start = SearchHighlight.lineStart(caret[0], in: text)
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
                    after(start + 3) { controller.open(workspace.root!.appendingPathComponent(other)) }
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
                            let lineStart = SearchHighlight.lineStart(again[0], in: text)
                            textView.setSelectedRange(NSRange(location: min(lineStart + again[1], text.length), length: 0))
                        }
                        controller.toggleNeovim(nil)
                    }
                }
            }
            for (i, path) in paths.enumerated() {
                let parts = path.split(separator: "#", maxSplits: 1).map(String.init)
                let line = parts.count > 1 ? Int(parts[1]) : nil
                after(Double(i) * 0.5) { controller.open(workspace.root!.appendingPathComponent(parts[0]), line: line) }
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
                    controller.content.markdownModel.text += extra
                }
                if let rename = env["YOMI_RENAME"]?.split(separator: "|").map(String.init), rename.count == 2 {
                    controller.rename(workspace.root!.appendingPathComponent(rename[0]), to: rename[1])
                    if let extra = env["YOMI_APPEND"] {
                        controller.content.markdownModel.text += " (after rename)" + extra
                    }
                }
                after(2.0 + (Double(env["YOMI_WAIT"] ?? "") ?? 0)) {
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
                        controller.content.flush()
                        controller.stopNeovim()
                        controller.git.commitBeforeQuit()
                        exit(0)
                    }
                    var remaining = webViews.count
                    if remaining == 0 { finish() }
                    for webView in webViews {
                        webView.takeSnapshot(with: nil) { image, _ in
                            MainActor.assumeIsolated {
                                if let image {
                                    let frame = webView.convert(webView.bounds, to: view)
                                    NSGraphicsContext.saveGraphicsState()
                                    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                                    image.draw(in: view.isFlipped ? NSRect(x: frame.minX, y: view.bounds.height - frame.maxY, width: frame.width, height: frame.height) : frame)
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

/// A titled window that stays where it's put, even off every screen.
final class OffscreenWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

