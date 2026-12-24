import AppKit
import GhosttyUI

/// One long-lived Neovim in a Ghostty terminal, controlled over its server
/// socket with `nvim --server <socket> --remote-expr`.
///
/// Neovim starts through the user's login shell, so their PATH, config and
/// plugins behave as in their own terminal.
@MainActor
final class NeovimSession: NSObject {
    /// Holds the current terminal's view; each Neovim gets a new terminal.
    let hostView = NSView()
    private(set) var terminal: GhosttyTerminal?
    let socketPath: String
    private(set) var isRunning = false
    /// Neovim exited (`:q`, a crash, or `stop()`).
    var onExit: (() -> Void)?
    /// Extra arguments for nvim, e.g. `--clean` in snapshot tests.
    var extraArguments: [String] = []

    /// Remote commands run here, in order, off the main thread.
    private let queue = DispatchQueue(label: "yomi.nvim", qos: .userInitiated)
    /// One open msgpack-RPC connection to Neovim's socket (used on `queue`).
    private let rpc: NeovimRPC

    private static var count = 0

    override init() {
        Self.count += 1
        socketPath = (NSTemporaryDirectory() as NSString).appendingPathComponent("yomi-nvim-\(getpid())-\(Self.count).sock")
        rpc = NeovimRPC(socketPath: socketPath)
        super.init()
    }

    // MARK: Starting and stopping

    /// Starts Neovim in `folder`, opening `file` if given.
    func start(in folder: URL, file: URL?, cursor: TextCaret? = nil) {
        guard !isRunning else { return }
        try? FileManager.default.removeItem(atPath: socketPath)

        // Added to Ghostty's own environment (which sets TERM and COLORTERM).
        var environment: [String: String] = [:]
        // If Yomi was started from inside Neovim, don't let the child attach to
        // that one (variables can only be added, so empty them).
        environment["NVIM"] = ""
        environment["NVIM_LISTEN_ADDRESS"] = ""
        if ProcessInfo.processInfo.environment["LANG"] == nil { environment["LANG"] = "en_US.UTF-8" }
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

        // The inner command has double quotes only, so single quotes wrap it.
        let shellCommand = "\(Self.loginShell) -l -c '\(command)'"
        Self.debug("starting \(shellCommand) in \(folder.path)")
        GhosttyTerminal.makeScroller = { ThemedScroller() }
        guard let terminal = GhosttyTerminal(command: shellCommand, workingDirectory: folder.path,
                                             environment: environment) else {
            Self.debug("Ghostty couldn't create a terminal")
            return
        }
        terminal.onClose = { [weak self] in self?.terminalClosed() }
        self.terminal?.view.removeFromSuperview()
        self.terminal = terminal
        terminal.view.translatesAutoresizingMaskIntoConstraints = false
        hostView.addSubview(terminal.view)
        NSLayoutConstraint.activate([
            terminal.view.leadingAnchor.constraint(equalTo: hostView.leadingAnchor),
            terminal.view.trailingAnchor.constraint(equalTo: hostView.trailingAnchor),
            terminal.view.topAnchor.constraint(equalTo: hostView.topAnchor),
            terminal.view.bottomAnchor.constraint(equalTo: hostView.bottomAnchor),
        ])
        isRunning = true
    }

    func focus() {
        terminal?.focus()
    }

    /// Types text as key presses (snapshot tests).
    func sendText(_ text: String) {
        terminal?.typeKeys(text)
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
        let socket = socketPath, rpc = rpc
        queue.async {
            _ = Self.evaluate("execute('silent! wall')", rpc: rpc, socket: socket)
            // Neovim exits while answering, so this reports a failure; that's
            // fine, and the command-line client would only wait for a socket
            // that's gone.
            _ = Self.evaluate("execute('qa!')", rpc: rpc, socket: socket, fallback: false)
            rpc.close()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
        // Give it a moment to exit by itself before forcing it.
        let deadline = Date().addingTimeInterval(1)
        while FileManager.default.fileExists(atPath: socketPath), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        // Close the terminal either way: a hidden one isn't told about the
        // exit and would sit at Ghostty's "Process exited" prompt.
        terminal?.close()
        isRunning = false
    }

    // MARK: Remote control

    /// Opens a file in the running Neovim (or starts it on that file).
    func edit(_ url: URL, in folder: URL, cursor: TextCaret? = nil) {
        guard isRunning else { start(in: folder, file: url, cursor: cursor); return }
        // A buffer that already matches the file is only switched to: `:edit`
        // would read it again, which counts as a change to undo.
        let path = Self.vimString(url.path)
        let matches = "n > 0 && bufloaded(n) && filereadable(\(path)) && getbufline(n, 1, '$') ==# readfile(\(path))"
        send("call({n -> execute(\(matches) ? 'buffer '.n : 'edit '.fnameescape(\(path)))}, [\(Self.buffer(of: url))])")
        if let cursor {
            send("cursor(\(cursor.line + 1), \(cursor.byteColumn + 1)) + execute('normal! zz')")
        }
    }

    /// Saves every modified buffer, then calls back on the main thread.
    func saveAll(then completion: @escaping @MainActor () -> Void) {
        guard isRunning else { completion(); return }
        send("execute('silent! wall')", then: { _ in completion() })
    }

    /// Saves everything and drops this file's buffer, so another Neovim can
    /// open it without finding this one's swap file.
    func release(_ url: URL, then completion: @escaping @MainActor () -> Void) {
        guard isRunning else { completion(); return }
        let buffer = Self.buffer(of: url)
        send("\(buffer) ? execute('silent! wall | silent! bwipeout '.\(buffer)) : ''") { _ in completion() }
    }

    /// Where this Neovim has a file.
    enum Holding: String {
        /// Not at all, or only in a buffer no window shows.
        case hidden
        case shown
        /// It has changes that couldn't be saved (a read-only file, say).
        case unsaved
    }

    /// Saves everything, then says whether this Neovim has the file.
    func saveAndFind(_ url: URL, then completion: @escaping @MainActor (Holding) -> Void) {
        guard isRunning else { completion(.hidden); return }
        send("execute('silent! wall')")
        let answer = "{n -> n == 0 ? 'hidden' : getbufvar(n, '&modified') ? 'unsaved' : empty(win_findbuf(n)) ? 'hidden' : 'shown'}"
        send("call(\(answer), [\(Self.buffer(of: url))])") { [weak self] output in
            // No answer: it's gone, or it can't be relied on to have saved.
            completion(output.flatMap(Holding.init) ?? (self?.isRunning == true ? .unsaved : .hidden))
        }
    }

    /// An expression for the number of a file's buffer, 0 if there's none.
    /// Compares whole paths: `bufnr` takes its argument as a pattern.
    private static func buffer(of url: URL) -> String {
        "get(filter(range(1, bufnr('$')), {_, n -> bufexists(n) && resolve(fnamemodify(bufname(n), ':p')) ==# resolve(\(vimString(url.path)))}), 0, 0)"
    }

    /// The file in the current window, if it's a real file.
    func currentFile(_ completion: @escaping @MainActor (URL?) -> Void) {
        guard isRunning else { completion(nil); return }
        send("expand('%:p')") { output in
            let path = output?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            completion(path.isEmpty || !FileManager.default.fileExists(atPath: path) ? nil : URL(fileURLWithPath: path))
        }
    }

    /// The cursor (line, byte column) and how far down the window it is
    /// (0 top ... 1 bottom), for putting Yomi's caret in the same place.
    func cursor(_ completion: @escaping @MainActor ((caret: TextCaret, fraction: Double)?) -> Void) {
        guard isRunning else { completion(nil); return }
        send("join([line('.'), col('.'), winline(), winheight(0)], ',')") { output in
            let numbers = (output ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: ",").compactMap { Int($0) }
            guard numbers.count == 4, numbers[3] > 0 else { completion(nil); return }
            let caret = TextCaret(line: max(0, numbers[0] - 1), byteColumn: max(0, numbers[1] - 1))
            let fraction = Double(numbers[2] - 1) / Double(max(1, numbers[3] - 1))
            completion((caret, min(1, max(0, fraction))))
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
        let socket = socketPath, rpc = rpc
        queue.async {
            let output = Self.evaluate(expression, rpc: rpc, socket: socket)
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
    /// Evaluates over the open RPC connection, waiting (up to five seconds)
    /// for Neovim to start listening; falls back to the `nvim --server`
    /// command-line client if the connection fails.
    nonisolated static func evaluate(_ expression: String, rpc: NeovimRPC, socket: String, fallback: Bool = true) -> String? {
        let deadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: socket) {
            if Date() > deadline { return nil }
            Thread.sleep(forTimeInterval: 0.05)
        }
        if let result = rpc.eval(expression) { return result }
        guard fallback else { return nil }
        debug("RPC failed for \(expression.prefix(40)); using the command-line client")
        return remote(expression, socket: socket)
    }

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

    // MARK: Exit

    nonisolated static func debug(_ message: String) {
        if ProcessInfo.processInfo.environment["YOMI_DEBUG"] != nil { NSLog("Yomi nvim: \(message)") }
    }

    /// Ghostty closed the terminal: Neovim exited.
    private func terminalClosed() {
        Self.debug("terminal closed")
        isRunning = false
        try? FileManager.default.removeItem(atPath: socketPath)
        terminal?.view.removeFromSuperview()
        terminal = nil
        onExit?()
    }
}
