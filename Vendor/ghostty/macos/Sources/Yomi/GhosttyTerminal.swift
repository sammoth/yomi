// Yomi additions to the vendored Ghostty (not part of upstream).
import AppKit
import Combine
import SwiftUI
import GhosttyKit

/// One Ghostty terminal running one command, for Yomi to embed.
///
/// It's Ghostty's own terminal: `Ghostty.SurfaceView` (Metal rendering,
/// keyboard, IME, mouse, selection) inside Ghostty's SwiftUI
/// `SurfaceWrapper` (search, link hover, secure-input and child-exited
/// overlays), using the user's Ghostty config for fonts, colours and keys.
/// This is the only public API of the GhosttyUI module.
@MainActor
public final class GhosttyTerminal {
    /// The view to put in a window.
    public let view: NSView
    /// The process exited, or Ghostty closed the terminal.
    public var onClose: (() -> Void)?

    /// Makes the scroll bars of terminals started after it's set; nil for the system's.
    public static var makeScroller: (() -> NSScroller)?

    let surfaceView: Ghostty.SurfaceView
    private var closeObserver: NSObjectProtocol?
    private var exitWatcher: AnyCancellable?

    /// Starts `command` (run by Ghostty through a login shell, as its
    /// `command` config does) in `workingDirectory`, with extra environment
    /// variables. Nil if Yomi's app delegate isn't a GhosttyUI.AppDelegate or
    /// Ghostty failed to start.
    public init?(command: String, workingDirectory: String, environment: [String: String]) {
        guard Self.initializeGhostty(),
              let delegate = NSApp.delegate as? AppDelegate,
              let app = delegate.ghostty.app else { return nil }

        var config = Ghostty.SurfaceConfiguration()
        config.command = command
        config.workingDirectory = workingDirectory
        config.environmentVariables = environment
        surfaceView = Ghostty.SurfaceView(app, baseConfig: config)
        surfaceView.focusClickPassesThrough = true

        let wrapper = Ghostty.SurfaceWrapper(surfaceView: surfaceView)
            .environmentObject(delegate.ghostty)
        let container = MenuFirstView()
        let hosting = NSHostingView(rootView: wrapper)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: container.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        view = container

        closeObserver = NotificationCenter.default.addObserver(
            forName: Ghostty.Notification.ghosttyCloseSurface, object: surfaceView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onClose?() }
        }

        // Ghostty keeps a terminal open after its `command` exits ("Process
        // exited. Press any key..."), since it treats embedder commands as
        // scripts. Yomi's terminals end with their program: once Ghostty
        // reports the exit, close it (immediate, as nothing is running).
        exitWatcher = surfaceView.$childExitedMessage
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            }
    }

    deinit {
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
    }

    /// Gives the terminal keyboard focus. A new terminal's view only joins
    /// the window on SwiftUI's next layout pass, so keep trying briefly.
    public func focus() {
        focus(tries: 0)
    }

    private func focus(tries: Int) {
        if let window = surfaceView.window, !surfaceView.isHiddenOrHasHiddenAncestor {
            window.makeFirstResponder(surfaceView)
            return
        }
        guard tries < 20 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated { self?.focus(tries: tries + 1) }
        }
    }

    /// Types text into the terminal as if from the keyboard (used by tests).
    public func sendText(_ text: String) {
        guard let surface = surfaceView.surface else { return }
        let utf8 = Array(text.utf8)
        utf8.withUnsafeBufferPointer { buffer in
            buffer.baseAddress!.withMemoryRebound(to: CChar.self, capacity: buffer.count) {
                ghostty_surface_text(surface, $0, UInt(buffer.count))
            }
        }
    }

    /// Types text as real key events through Ghostty's own keyDown handling
    /// (key encoding, IME path), for tests. US layout; "\u{1b}" is Escape
    /// and "\r" is Return.
    public func typeKeys(_ text: String) {
        for char in text {
            guard let (code, shift) = Self.usKeyCode(char) else { continue }
            let characters = String(char)
            let unshifted = shift ? (Self.unshifted[char] ?? characters.lowercased()) : characters
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: shift ? .shift : [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: surfaceView.window?.windowNumber ?? 0, context: nil,
                    characters: characters, charactersIgnoringModifiers: unshifted,
                    isARepeat: false, keyCode: code) else { continue }
                if type == .keyDown { surfaceView.keyDown(with: event) } else { surfaceView.keyUp(with: event) }
            }
        }
    }

    private static let unshifted: [Character: String] = [
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
        "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/", "~": "`",
    ]

    /// macOS virtual key codes for a US ANSI keyboard.
    private static func usKeyCode(_ char: Character) -> (UInt16, Bool)? {
        let codes: [Character: UInt16] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
            "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
            "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
            "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46,
            ".": 47, " ": 49, "`": 50, "\r": 36, "\t": 48, "\u{1b}": 53,
        ]
        if let code = codes[char] { return (code, false) }
        if let lower = unshifted[char].flatMap({ $0.first }), let code = codes[lower] { return (code, true) }
        if char.isUppercase, let code = codes[Character(char.lowercased())] { return (code, true) }
        return nil
    }

    /// Asks Ghostty to close the terminal (ends the process).
    public func close() {
        guard let surface = surfaceView.surface else { return }
        ghostty_surface_request_close(surface)
    }

    /// Offers Cmd shortcuts to the app's menu bar before the terminal sees
    /// them. Ghostty declines an unbound Cmd key once and expects the menu to
    /// try it, but types it into the terminal if asked again for the same key
    /// press, and the SwiftUI hosting view asks twice: so Cmd-E (Neovim mode)
    /// went to Neovim. Keys no enabled menu item takes still reach Ghostty.
    final class MenuFirstView: NSView {
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if event.type == .keyDown, event.modifierFlags.contains(.command),
               NSApp.mainMenu?.performKeyEquivalent(with: event) == true {
                if ProcessInfo.processInfo.environment["YOMI_DEBUG"] != nil {
                    NSLog("Yomi: terminal passed \(event.charactersIgnoringModifiers ?? "") to the menu")
                }
                return true
            }
            return super.performKeyEquivalent(with: event)
        }
    }

    // MARK: Startup

    private static var initialized: Bool?

    /// `ghostty_init` once per process. Ghostty's own main passes the
    /// command line, which it reads for its CLI options; Yomi's arguments
    /// aren't Ghostty's, so it gets just the program name.
    private static func initializeGhostty() -> Bool {
        if let initialized { return initialized }
        // Themes, shell integration and terminfo come from the app bundle, or
        // without one from the Zig build's output.
        if let resources = Bundle.main.resourceURL?.appendingPathComponent("ghostty"),
           FileManager.default.fileExists(atPath: resources.path) {
            setenv("GHOSTTY_RESOURCES_DIR", resources.path, 1)
        } else if getenv("GHOSTTY_RESOURCES_DIR") == nil {
            let resources = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()      // Yomi/
                .deletingLastPathComponent()      // Sources/
                .deletingLastPathComponent()      // macos/
                .deletingLastPathComponent()      // ghostty/
                .appendingPathComponent("zig-out/share/ghostty")
            if FileManager.default.fileExists(atPath: resources.path) {
                setenv("GHOSTTY_RESOURCES_DIR", resources.path, 1)
            }
        }
        var program = strdup(CommandLine.arguments.first ?? "Yomi")
        defer { free(program) }
        let ok = withUnsafeMutablePointer(to: &program) { argv in
            ghostty_init(1, argv) == GHOSTTY_SUCCESS
        }
        initialized = ok
        return ok
    }
}
