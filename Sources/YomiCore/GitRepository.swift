import Foundation

/// The git repository at a notes folder, driven through the `git` command
/// line so the user's config, signing and hooks all apply.
///
/// Only a repository whose top level is the notes folder itself counts: a
/// notes folder inside some larger repository isn't committed. Repositories
/// nested inside the notes folder are left alone: their files aren't staged
/// and no gitlinks are added or updated for them.
public struct GitRepository: Sendable {
    /// The notes folder (may be a subfolder of the repository).
    public let notesRoot: URL
    /// The repository's top level.
    public let topLevel: URL

    public struct Failure: LocalizedError, CustomStringConvertible, Sendable {
        public let command: String
        public let output: String
        /// Another git process holds the index lock; worth retrying later.
        public var isLocked: Bool { output.contains("index.lock") }

        public init(command: String, output: String) {
            self.command = command
            self.output = output
        }

        public var description: String { "git \(command) failed: \(output)" }
        public var errorDescription: String? { description }
    }

    public enum Outcome: Equatable, Sendable {
        case nothingToCommit
        case committed(message: String)
        /// A merge or the like isn't finished: see `isUnfinished`.
        case waiting
    }

    /// One staged change, paths relative to the notes folder.
    public struct Change: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case added, modified, deleted, renamed(from: String) }
        public let kind: Kind
        public let path: String

        public init(kind: Kind, path: String) {
            self.kind = kind
            self.path = path
        }
    }

    /// The repository whose top level is exactly `folder`; nil if the
    /// folder isn't a repository's root (even if it's inside one), or git
    /// isn't installed.
    public static func find(for folder: URL) -> GitRepository? {
        // A repository's root always has this, as a folder or a file. Without
        // looking first, git would run after every change in a plain folder,
        // and Apple's stand-in for it would ask to install developer tools.
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) else { return nil }
        let result = run(["rev-parse", "--show-toplevel"], in: folder)
        guard result.status == 0 else { return nil }
        let path = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }
        let topLevel = URL(fileURLWithPath: path, isDirectory: true)
        guard canonicalPath(topLevel) == canonicalPath(folder) else { return nil }
        return GitRepository(notesRoot: folder, topLevel: topLevel)
    }

    /// Compares paths through symlinks and the /private prefix (/tmp, /var).
    static func canonicalPath(_ url: URL) -> String {
        FileWatcher.canonical(url.standardizedFileURL.resolvingSymlinksInPath().path)
    }

    /// Folders under the notes folder that are repositories of their own:
    /// untracked ones (git lists each as one `folder/` entry rather than its
    /// files) and ones already recorded as gitlinks.
    func nestedRepositories() -> [String] {
        var nested = Set<String>()
        let status = run(["-c", "core.quotepath=off", "status", "--porcelain=v1", "-z", "--untracked-files=all", "--", "."])
        if status.status == 0 {
            for entry in status.output.split(separator: "\0") where entry.hasPrefix("?? ") && entry.hasSuffix("/") {
                nested.insert(String(entry.dropFirst(3).dropLast()))
            }
        }
        let tracked = run(["ls-files", "-s", "-z", "--", "."])
        if tracked.status == 0 {
            for entry in tracked.output.split(separator: "\0") where entry.hasPrefix("160000 ") {
                if let tab = entry.firstIndex(of: "\t") { nested.insert(String(entry[entry.index(after: tab)...])) }
            }
        }
        return nested.sorted()
    }

    /// "." minus the nested repositories, as git pathspecs.
    private func pathspecs() -> [String] {
        ["."] + nestedRepositories().map { ":(exclude)\($0)" }
    }

    /// A merge, rebase, cherry-pick or revert is under way, or files still
    /// have conflicts. Staging them would call the conflicts resolved, and
    /// committing them would keep the markers.
    public func isUnfinished() throws -> Bool {
        let folder = try check(run(["rev-parse", "--absolute-git-dir"]), "rev-parse").trimmingCharacters(in: .newlines)
        for name in ["MERGE_HEAD", "rebase-merge", "rebase-apply", "CHERRY_PICK_HEAD", "REVERT_HEAD"]
        where FileManager.default.fileExists(atPath: folder + "/" + name) { return true }
        return try !check(run(["ls-files", "--unmerged", "-z"]), "ls-files").isEmpty
    }

    /// Stages everything under the notes folder and commits it, with a
    /// message that names what changed. Does nothing during a merge or the
    /// like. Blocking: call off the main thread.
    public func commitChanges() throws -> Outcome {
        if try isUnfinished() { return .waiting }
        let paths = pathspecs()
        try check(run(["add", "-A", "--"] + paths), "add")
        let staged = try check(run(["-c", "core.quotepath=off", "diff", "--cached", "--name-status", "-M", "-z", "--"] + paths), "diff")
        let changes = parseNameStatus(staged)
        guard !changes.isEmpty else { return .nothingToCommit }
        let message = Self.message(for: changes)
        // The pathspecs keep nested repositories out of the commit, even if
        // something about them is staged.
        try check(run(["commit", "-q", "-m", message, "--"] + paths), "commit")
        return .committed(message: message)
    }

    // MARK: Messages

    /// "Edit Plan.md", "Rename Old.md to New.md", "Edit 3 files", or
    /// "Update 4 files" with one line per change below.
    public static func message(for changes: [Change]) -> String {
        func verb(_ kind: Change.Kind) -> String {
            switch kind {
            case .added: "Add"
            case .modified: "Edit"
            case .deleted: "Delete"
            case .renamed: "Rename"
            }
        }
        func line(_ change: Change) -> String {
            if case .renamed(let from) = change.kind { return "Rename \(from) to \(change.path)" }
            return "\(verb(change.kind)) \(change.path)"
        }
        // Yomi's own files only when there's nothing else to say.
        let others = changes.filter { !Pins.isPinsFile($0.path) }
        if others.isEmpty, !changes.isEmpty { return "Change what\u{2019}s pinned" }
        let changes = others
        if changes.count == 1 { return line(changes[0]) }
        let verbs = Set(changes.map { verb($0.kind) })
        let subject = verbs.count == 1
            ? "\(verbs.first!) \(changes.count) files"
            : "Update \(changes.count) files"
        return subject + "\n\n" + changes.map { "- " + line($0) }.joined(separator: "\n")
    }

    /// Parses `git diff --name-status -z` output. Git prints paths relative
    /// to the top level; they're made relative to the notes folder.
    func parseNameStatus(_ output: String) -> [Change] {
        let fields = output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
        var changes: [Change] = []
        var i = 0
        while i < fields.count {
            let status = fields[i]
            if status.hasPrefix("R") || status.hasPrefix("C"), i + 2 < fields.count {
                changes.append(Change(kind: .renamed(from: relative(fields[i + 1])), path: relative(fields[i + 2])))
                i += 3
            } else if i + 1 < fields.count {
                let kind: Change.Kind = status.hasPrefix("A") ? .added : status.hasPrefix("D") ? .deleted : .modified
                changes.append(Change(kind: kind, path: relative(fields[i + 1])))
                i += 2
            } else {
                break
            }
        }
        return changes
    }

    private func relative(_ repoPath: String) -> String {
        let top = topLevel.standardizedFileURL.resolvingSymlinksInPath().path
        let notes = notesRoot.standardizedFileURL.resolvingSymlinksInPath().path
        guard notes.hasPrefix(top) else { return repoPath }
        let prefix = String(notes.dropFirst(top.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if prefix.isEmpty { return repoPath }
        return repoPath.hasPrefix(prefix + "/") ? String(repoPath.dropFirst(prefix.count + 1)) : repoPath
    }

    // MARK: Running git

    struct Result {
        let status: Int32
        /// What it printed, or on failure what it said about that.
        let data: Data
        var output: String { String(decoding: data, as: UTF8.self) }
    }

    func run(_ arguments: [String], timeout: TimeInterval? = nil) -> Result {
        // Without its own, git could find one in a folder above: the ceiling
        // set in `start` doesn't work for a path with a colon.
        guard FileManager.default.fileExists(atPath: notesRoot.appendingPathComponent(".git").path) else {
            return Result(status: -1, data: Data("this folder isn\u{2019}t a git repository any more".utf8))
        }
        return Self.run(arguments, in: notesRoot, timeout: timeout)
    }

    @discardableResult
    func check(_ result: Result, _ command: String) throws -> String {
        guard result.status == 0 else { throw Failure(command: command, output: result.output.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return result.output
    }

    /// The first git found: Homebrew's, then the system one. A Finder-launched
    /// app has a minimal PATH, so look in the usual places explicitly.
    static let executable: String = {
        for path in ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/usr/bin/git"]
        where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return "/usr/bin/git"
    }()

    /// It's stopped after `timeout` seconds, if there is one. Nothing else
    /// happens on this thread meanwhile: `Process` runs timers and events while
    /// it waits, so on the main thread a commit could start, or something be
    /// typed, in the middle of a merge. It gets a thread of its own for that.
    static func run(_ arguments: [String], in folder: URL, timeout: TimeInterval? = nil) -> Result {
        var result: Result?
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            result = start(arguments, in: folder, timeout: timeout)
            done.signal()
        }
        done.wait()
        return result!
    }

    /// Without what would have git use another repository than the folder's.
    /// Git sets these for hooks, and the `yomi` command passes on what it has.
    static func withoutRepository(_ environment: [String: String]) -> [String: String] {
        let names: Set = ["GIT_DIR", "GIT_WORK_TREE", "GIT_IMPLICIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
                          "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_PREFIX", "GIT_NAMESPACE", "GIT_SHALLOW_FILE", "GIT_GRAFT_FILE"]
        return environment.filter { !names.contains($0.key) }
    }

    private static func start(_ arguments: [String], in folder: URL, timeout: TimeInterval?) -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["-C", folder.path] + arguments
        var environment = withoutRepository(ProcessInfo.processInfo.environment)
        // Should the folder's own repository go away, git would look for one in
        // the folders above, and commit there.
        environment["GIT_CEILING_DIRECTORIES"] = folder.deletingLastPathComponent().path
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:" + (environment["PATH"] ?? "")
        // Nobody would see a question. Keys and passwords that are stored are
        // still used; this only answers when there'd be something to type.
        environment["GIT_TERMINAL_PROMPT"] = "0"
        // Only looking (status) doesn't lock the repository, which would make
        // a commit at that moment fail.
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_ASKPASS"] = "/usr/bin/false"
        environment["SSH_ASKPASS"] = "/usr/bin/false"
        environment["SSH_ASKPASS_REQUIRE"] = "force"
        process.environment = environment
        // Separate pipes: warnings on stderr mustn't end up in parsed output.
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return Result(status: -1, data: Data("couldn't run \(executable): \(error.localizedDescription)".utf8))
        }
        let (outData, errData, isStopped) = read(out, err, of: process, timeout: timeout)
        process.waitUntilExit()
        if isStopped, let timeout {
            return Result(status: -1, data: errData.isEmpty ? Data("no answer after \(Int(timeout)) seconds".utf8) : errData)
        }
        let status = process.terminationStatus
        // On failure the useful text is usually on stderr.
        return Result(status: status, data: status == 0 || errData.isEmpty ? outData : errData)
    }

    /// Everything git writes, both at once so that neither pipe fills up and
    /// stalls it. What git starts, a hook say, can keep them open: they're read
    /// until a second after git is done, or the time's up. Then that's stopped too.
    private static func read(_ out: Pipe, _ err: Pipe, of process: Process, timeout: TimeInterval?) -> (out: Data, err: Data, isStopped: Bool) {
        let clock = ContinuousClock()
        let deadline = timeout.map { clock.now + .seconds($0) }
        var data = [Data(), Data()]
        var pipes = [out, err].map { pollfd(fd: $0.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0) }
        var buffer = [UInt8](repeating: 0, count: 65536)
        var isStopped = false, isKilled = false
        var quietSince: ContinuousClock.Instant?
        // Those that are at their end have -1, which `poll` skips.
        while pipes.contains(where: { $0.fd >= 0 }) || (deadline != nil && process.isRunning) {
            let ready = poll(&pipes, nfds_t(pipes.count), 50)
            if ready > 0 {
                quietSince = nil
                for i in pipes.indices where pipes[i].fd >= 0 && pipes[i].revents != 0 {
                    let count = Darwin.read(pipes[i].fd, &buffer, buffer.count)
                    if count > 0 { data[i].append(contentsOf: buffer[..<count]) } else if count == 0 || errno != EINTR { pipes[i].fd = -1 }
                }
            } else if !process.isRunning {
                if quietSince == nil { quietSince = clock.now }
                if clock.now - quietSince! > .seconds(1) { break }
            }
            guard let deadline, clock.now > deadline, isStopped || process.isRunning else { continue }
            // Git has a process group of its own, with what it starts.
            if !isStopped {
                isStopped = true
                kill(-process.processIdentifier, SIGTERM)
            } else if !isKilled, clock.now > deadline + .seconds(2) {
                isKilled = true
                kill(-process.processIdentifier, SIGKILL)
                break
            }
        }
        return (data[0], data[1], isStopped)
    }
}
