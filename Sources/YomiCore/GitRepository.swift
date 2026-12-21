import Foundation

/// The git repository a notes folder lives in, driven through the `git`
/// command line so the user's config, signing and hooks all apply.
///
/// Commits cover the notes folder only: everything under it is staged and
/// committed, and nothing staged elsewhere in the repository is touched.
public struct GitRepository: Sendable {
    /// The notes folder (may be a subfolder of the repository).
    public let notesRoot: URL
    /// The repository's top level.
    public let topLevel: URL

    public struct Failure: Error, CustomStringConvertible, Sendable {
        public let command: String
        public let output: String
        /// Another git process holds the index lock; worth retrying later.
        public var isLocked: Bool { output.contains("index.lock") }
        public var description: String { "git \(command) failed: \(output)" }
    }

    public enum Outcome: Equatable, Sendable {
        case nothingToCommit
        case committed(message: String)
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

    /// The repository containing `folder`, or nil if it isn't in one, the
    /// repository ignores it (like a test folder inside a code repository),
    /// or git isn't installed.
    public static func find(for folder: URL) -> GitRepository? {
        let result = run(["rev-parse", "--show-toplevel"], in: folder)
        guard result.status == 0 else { return nil }
        // `check-ignore` exits 0 when the path is ignored.
        if run(["check-ignore", "-q", "."], in: folder).status == 0 { return nil }
        let path = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }
        return GitRepository(notesRoot: folder, topLevel: URL(fileURLWithPath: path, isDirectory: true))
    }

    /// Stages everything under the notes folder and commits it, with a
    /// message that names what changed. Blocking: call off the main thread.
    public func commitChanges() throws -> Outcome {
        try check(run(["add", "-A", "--", "."]), "add")
        let staged = try check(run(["-c", "core.quotepath=off", "diff", "--cached", "--name-status", "-M", "-z", "--", "."]), "diff")
        let changes = parseNameStatus(staged)
        guard !changes.isEmpty else { return .nothingToCommit }
        let message = Self.message(for: changes)
        // A pathspec makes this commit only the notes folder, even if other
        // paths in the repository are staged.
        try check(run(["commit", "-q", "-m", message, "--", "."]), "commit")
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
        let output: String
    }

    func run(_ arguments: [String]) -> Result {
        Self.run(arguments, in: notesRoot)
    }

    @discardableResult
    private func check(_ result: Result, _ command: String) throws -> String {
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

    static func run(_ arguments: [String], in folder: URL) -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["-C", folder.path] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:" + (environment["PATH"] ?? "")
        environment["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = environment
        // Separate pipes: warnings on stderr mustn't end up in parsed output.
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return Result(status: -1, output: "couldn't run \(executable): \(error.localizedDescription)")
        }
        // Read stderr alongside stdout so neither pipe can fill up and stall git.
        var errData = Data()
        let errDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            errData = err.fileHandleForReading.readDataToEndOfFile()
            errDone.signal()
        }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        errDone.wait()
        process.waitUntilExit()
        let status = process.terminationStatus
        // On failure the useful text is usually on stderr.
        let text = status == 0 ? outData : (errData.isEmpty ? outData : errData)
        return Result(status: status, output: String(decoding: text, as: UTF8.self))
    }
}
