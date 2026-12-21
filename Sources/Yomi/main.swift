import AppKit

// Normal launch: `Yomi [folder]`.
//
// Snapshot mode, for checking rendering without a window on screen:
//   YOMI_SNAPSHOT=out.png Yomi <folder>
//   optional: YOMI_SELECT=<relative path>[#<zero-based line>][|<relative path>…]  YOMI_WIDTH  YOMI_HEIGHT  YOMI_DARK=1
//             YOMI_SIDEBAR=list|tree
//             YOMI_SEARCH=<query>  (typed into the search field before selecting)
//             YOMI_RESULTS=1       (then show all matches)
//             YOMI_WAIT=<seconds>  (extra wait before capture, e.g. for a timed commit)
//             YOMI_RENAME=<relative path>|<new name>  (after the append, before capture)
//             YOMI_APPEND=<text>  (appended to the open note, to exercise autosave)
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
        window.appearance = NSAppearance(named: env["YOMI_DARK"] != nil ? .darkAqua : .aqua)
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
            }
            // Several paths separated by | are opened in turn, 0.5 s apart.
            let paths = (env["YOMI_SELECT"] ?? "").split(separator: "|").map(String.init)
            for (i, path) in paths.enumerated() {
                let parts = path.split(separator: "#", maxSplits: 1).map(String.init)
                let line = parts.count > 1 ? Int(parts[1]) : nil
                after(Double(i) * 0.5) { controller.open(workspace.root!.appendingPathComponent(parts[0]), line: line) }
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
                        NSLog("Yomi: at capture: \(String(describing: controller.content.current.map { type(of: $0) })) highlights=\(textView.map { SearchHighlight.countHighlights(in: $0) } ?? -2)")
                    }
                    let view = window.contentView!.superview ?? window.contentView!
                    view.layoutSubtreeIfNeeded()
                    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: output)
                    controller.content.flush()
                    controller.git.commitBeforeQuit()
                    exit(0)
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

