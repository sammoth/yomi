import AppKit
import SwiftTerm

/// One long-lived Neovim in a terminal view, controlled over its server
/// socket with `nvim --server <socket> --remote-expr`.
///
/// Neovim starts through the user's login shell, so their PATH, config and
/// plugins behave as in their own terminal.
@MainActor
final class NeovimSession: NSObject, LocalProcessTerminalViewDelegate {
    let terminal: LocalProcessTerminalView
    let socketPath: String
    private(set) var isRunning = false
    /// Neovim exited (`:q`, a crash, or `stop()`).
    var onExit: (() -> Void)?
    /// Extra arguments for nvim, e.g. `--clean` in snapshot tests.
    var extraArguments: [String] = []

    /// Remote commands run here, in order, off the main thread.
    private let queue = DispatchQueue(label: "yomi.nvim", qos: .userInitiated)

    override init() {
        socketPath = (NSTemporaryDirectory() as NSString).appendingPathComponent("yomi-nvim-\(getpid()).sock")
        terminal = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        super.init()
        terminal.processDelegate = self
        terminal.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        terminal.nativeBackgroundColor = .textBackgroundColor
        terminal.nativeForegroundColor = .textColor
        terminal.optionAsMetaKey = true
    }

    // MARK: Starting and stopping

    /// Starts Neovim in `folder`, opening `file` if given.
    func start(in folder: URL, file: URL?, cursor: TextCaret? = nil) {
        guard !isRunning else { return }
        try? FileManager.default.removeItem(atPath: socketPath)

        var environment = ProcessInfo.processInfo.environment
        // If Yomi was started from inside Neovim, don't let the child attach to that one.
        environment.removeValue(forKey: "NVIM")
        environment.removeValue(forKey: "NVIM_LISTEN_ADDRESS")
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        if environment["LANG"] == nil { environment["LANG"] = "en_US.UTF-8" }
        environment["YOMI_NVIM_SOCKET"] = socketPath
        environment["YOMI_NVIM_FILE"] = file?.path ?? ""
        environment["YOMI_NVIM_LINE"] = String((cursor?.line ?? 0) + 1)
        environment["YOMI_NVIM_COL"] = String((cursor?.byteColumn ?? 0) + 1)

        // Paths go through environment variables, so no shell quoting is
        // needed; double-quoted "$VAR" works the same in sh, zsh, bash and fish.
        var command = "exec nvim --listen \"$YOMI_NVIM_SOCKET\""
        if !extraArguments.isEmpty { command += " " + extraArguments.joined(separator: " ") }
        if file != nil {
            // "+cmd" runs once the file has loaded: put the cursor where the caret was.
            if cursor != nil { command += " \"+call cursor($YOMI_NVIM_LINE, $YOMI_NVIM_COL) | normal! zz\"" }
            command += " \"$YOMI_NVIM_FILE\""
        }

        let shell = Self.loginShell
        Self.debug("starting \(shell) -l -c \(command) in \(folder.path)")
        terminal.startProcess(executable: shell, args: ["-l", "-c", command],
                              environment: environment.map { "\($0.key)=\($0.value)" },
                              execName: nil, currentDirectory: folder.path)
        isRunning = true
    }

    /// The user's login shell, from the account database (a GUI app's
    /// environment may not have SHELL).
    static var loginShell: String {
        if let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell {
            let path = String(cString: shell)
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
    }

    /// Saves everything and quits Neovim cleanly, so it removes its swap
    /// files (a killed Neovim leaves them, and the next open shows the
    /// "swap file found" prompt). Waits up to about three seconds.
    func stop() {
        guard isRunning else { return }
        let done = DispatchSemaphore(value: 0)
        let socket = socketPath
        queue.async {
            _ = Self.remote("execute('silent! wall')", socket: socket)
            // Neovim exits while answering, so this reports a failure; that's fine.
            _ = Self.remote("execute('qa!')", socket: socket)
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
        // Give it a moment to exit by itself before forcing it.
        let deadline = Date().addingTimeInterval(1)
        while FileManager.default.fileExists(atPath: socketPath), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        if FileManager.default.fileExists(atPath: socketPath) { terminal.terminate() }
        isRunning = false
    }

    // MARK: Remote control

    /// Opens a file in the running Neovim (or starts it on that file).
    func edit(_ url: URL, in folder: URL, cursor: TextCaret? = nil) {
        guard isRunning else { start(in: folder, file: url, cursor: cursor); return }
        send("execute('edit '.fnameescape(\(Self.vimString(url.path))))")
        if let cursor {
            send("cursor(\(cursor.line + 1), \(cursor.byteColumn + 1)) + execute('normal! zz')")
        }
    }

    /// Saves every modified buffer, then calls back on the main thread.
    func saveAll(then completion: @escaping @MainActor () -> Void) {
        guard isRunning else { completion(); return }
        send("execute('silent! wall')", then: { _ in completion() })
    }

    /// The file in the current window, if it's a real file.
    func currentFile(_ completion: @escaping @MainActor (URL?) -> Void) {
        guard isRunning else { completion(nil); return }
        send("expand('%:p')") { output in
            let path = output?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            completion(path.isEmpty || !FileManager.default.fileExists(atPath: path) ? nil : URL(fileURLWithPath: path))
        }
    }

    /// Reloads buffers whose files changed on disk (unmodified ones silently).
    func checkTime() {
        guard isRunning else { return }
        send("execute('silent! checktime')")
    }

    /// Search terms become Neovim's search pattern (so `n` and `N` work and
    /// 'hlsearch' shows them); then jump to `line` or the first match.
    func reveal(line: Int?, terms: [String], scroll: Bool) {
        guard isRunning else { return }
        if !terms.isEmpty {
            // \c ignores case, \V matches literally; terms are alternatives.
            let pattern = "\\c\\V" + terms.map { $0.replacingOccurrences(of: "\\", with: "\\\\") }.joined(separator: "\\|")
            send("setreg('/', \(Self.vimString(pattern))) + execute('set hlsearch')")
        }
        guard scroll else { return }
        if let line {
            send("cursor(\(line + 1), 1) + execute('normal! zz')")
        } else if !terms.isEmpty {
            send("search(@/, 'cw') + execute('normal! zz')")
        }
    }

    private func send(_ expression: String, then completion: (@MainActor (String?) -> Void)? = nil) {
        let socket = socketPath
        queue.async {
            let output = Self.remote(expression, socket: socket)
            if let completion {
                DispatchQueue.main.async { MainActor.assumeIsolated { completion(output) } }
            }
        }
    }

    /// A Vim single-quoted string: only quotes need escaping (doubled).
    static func vimString(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "''") + "'"
    }

    nonisolated static let nvimPath: String = {
        for path in ["/opt/homebrew/bin/nvim", "/usr/local/bin/nvim", NSHomeDirectory() + "/.local/bin/nvim", "/usr/bin/nvim"]
        where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return "/opt/homebrew/bin/nvim"
    }()

    /// Evaluates an expression in the Neovim listening on `socket`, waiting
    /// (up to five seconds) for it to start listening. Returns its output.
    nonisolated static func remote(_ expression: String, socket: String) -> String? {
        let deadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: socket) {
            if Date() > deadline { return nil }
            Thread.sleep(forTimeInterval: 0.05)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: nvimPath)
        process.arguments = ["--server", socket, "--remote-expr", expression]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    // MARK: Terminal delegate

    nonisolated func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    nonisolated func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    nonisolated static func debug(_ message: String) {
        if ProcessInfo.processInfo.environment["YOMI_DEBUG"] != nil { NSLog("Yomi nvim: \(message)") }
    }

    nonisolated func processTerminated(source: TerminalView, exitCode: Int32?) {
        Self.debug("process exited with \(String(describing: exitCode))")
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.isRunning = false
                try? FileManager.default.removeItem(atPath: self.socketPath)
                self.onExit?()
            }
        }
    }
}
