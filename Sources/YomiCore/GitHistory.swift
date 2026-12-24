import Foundation

extension GitRepository.Change {
    /// A dotfile, or in a folder that's one. The app doesn't show those.
    public var isHidden: Bool { path.split(separator: "/").contains { $0.hasPrefix(".") } }
}

extension GitRepository {
    public struct Commit: Equatable, Sendable, Identifiable {
        public let id: String
        public let date: Date
        public let author: String
        /// The first line of its message.
        public let subject: String
        /// Empty for a merge. In a file's history, only that file's.
        public let changes: [Change]
        /// Without the hidden files; nil if it changed nothing else.
        public var shown: Commit? {
            guard changes.contains(where: \.isHidden) else { return self }
            let visible = changes.filter { !$0.isHidden }
            return visible.isEmpty ? nil : .init(id: id, date: date, author: author, subject: subject, changes: visible, restored: restored)
        }

        /// The version it put back, when that's what it did.
        public let restored: Version?

        public init(id: String, date: Date, author: String, subject: String, changes: [Change], restored: Version? = nil) {
            self.restored = restored
            self.id = id
            self.date = date
            self.author = author
            self.subject = subject
            self.changes = changes
        }
    }

    /// A file as of the commit that last changed it.
    public struct Version: Equatable, Sendable {
        public let commit: String
        public let date: Date
        public var shortCommit: String { String(commit.prefix(7)) }

        public init(commit: String, date: Date) {
            self.commit = commit
            self.date = date
        }

        /// From what `commitRestored` writes: the commit, then its date.
        init?(trailer: String) {
            let parts = trailer.split(separator: " ")
            guard parts.count == 2, let date = try? Date(String(parts[1]), strategy: .iso8601) else { return nil }
            self.init(commit: String(parts[0]), date: date)
        }
    }

    private static let restoredKey = "Restored-from"

    /// The version of a file or package that `commit` has.
    public func version(of path: String, at commit: String) throws -> Version {
        func last(_ paths: [String]) throws -> Version? {
            Version(trailer: try check(run(["--literal-pathspecs", "log", "-1", "--format=%H %aI", commit] + paths), "log").trimmingCharacters(in: .newlines))
        }
        guard let version = try last(["--", path]) ?? last([]) else { throw Failure(command: "log", output: "no commit \(commit)") }
        return version
    }

    /// Commits a file or package that was put back, and nothing else, saying
    /// which version it is.
    public func commitRestored(_ path: String, to version: Version) throws -> Outcome {
        if try isUnfinished() { return .waiting }
        // It was committed before, so it is again even if it's ignored now.
        try check(run(["--literal-pathspecs", "add", "-A", "-f", "--", path]), "add")
        guard try !check(run(["--literal-pathspecs", "diff", "--cached", "--name-only", "--", path]), "diff").isEmpty else { return .nothingToCommit }
        let date = version.date.formatted(Date.VerbatimFormatStyle(
            format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
            timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        let message = "Restore \(path) to \(version.shortCommit) (\(date))"
        try check(run(["--literal-pathspecs", "commit", "-q", "-m", message, "-m", "\(Self.restoredKey): \(version.commit) \(version.date.formatted(.iso8601))", "--", path]), "commit")
        return .committed(message: message)
    }

    /// The commits, newest first: all of them, or those that changed the file
    /// at `path`, under the names it had before too. Blocking, as is
    /// everything here.
    public func history(of path: String? = nil, skip: Int = 0, limit: Int = 200) throws -> [Commit] {
        // No commits yet.
        guard run(["rev-parse", "--verify", "-q", "HEAD"]).status == 0 else { return [] }
        // Names are taken as they are, whatever `*` or `[` is in them.
        var arguments = ["--literal-pathspecs", "log", "-z", "-M", "--name-status", "--format=%x1e%H%x1f%aI%x1f%an%x1f%(trailers:key=\(Self.restoredKey),valueonly,separator=%x20)%x1f%s",
                         "--skip=\(skip)", "--max-count=\(limit)"]
        if let path { arguments += ["--follow", "--", path] }
        return parseLog(try check(run(arguments), "log"))
    }

    func parseLog(_ output: String) -> [Commit] {
        output.split(separator: "\u{1e}").compactMap { record in
            let parts = record.split(separator: "\0", maxSplits: 1, omittingEmptySubsequences: false)
            let header = parts[0].split(separator: "\u{1f}", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
            guard header.count == 5, let date = try? Date(header[1], strategy: .iso8601) else { return nil }
            let changes = parts.count > 1 ? parseNameStatus(parts[1].trimmingCharacters(in: .newlines)) : []
            return Commit(id: header[0], date: date, author: header[2], subject: header[4], changes: changes, restored: Version(trailer: header[3]))
        }
    }

    /// What isn't committed yet, new files included.
    public func uncommittedChanges() throws -> [Change] {
        try changes(inStatus: check(run(["status", "--porcelain=v1", "-z", "--untracked-files=all"]), "status"))
    }

    /// What putting back a file, or a whole package, would lose: changes at
    /// `path` and in it, also in files that git ignores.
    public func changesLost(byReplacing path: String) throws -> [Change] {
        guard FileManager.default.fileExists(atPath: notesRoot.appendingPathComponent(path).path) else { return [] }
        let output = try check(run(["--literal-pathspecs", "status", "--porcelain=v1", "-z", "--untracked-files=all", "--ignored", "--", path]), "status")
        return changes(inStatus: output).filter { !$0.path.hasSuffix("/.DS_Store") }
    }

    private func changes(inStatus output: String) -> [Change] {
        var fields = output.split(separator: "\0").map(String.init)[...]
        var changes: [Change] = []
        while let field = fields.popFirst() {
            guard field.count > 3 else { continue }
            let (code, path) = (field.prefix(2), String(field.dropFirst(3)))
            // A rename's old name comes after it.
            let old = code.contains("R") || code.contains("C") ? fields.popFirst() : nil
            // A repository of its own.
            if path.hasSuffix("/") { continue }
            if code.contains("D") { changes.append(.init(kind: .deleted, path: path)) }
            else if let old { changes.append(.init(kind: .renamed(from: old), path: path)) }
            else { changes.append(.init(kind: code == "??" || code == "!!" || code.contains("A") ? .added : .modified, path: path)) }
        }
        return changes
    }

    /// A file as it was in a commit; nil if it wasn't there.
    public func contents(of path: String, at commit: String) -> Data? {
        // As it would be checked out, with large files fetched and so on.
        let result = run(["cat-file", "--filters", "\(commit):\(path)"])
        return result.status == 0 ? result.data : nil
    }

    /// The files in a folder (a rich text package, say) in a commit.
    public func files(in folder: String, at commit: String) throws -> [String] {
        try check(run(["--literal-pathspecs", "ls-tree", "-r", "-z", "--name-only", commit, "--", folder + "/"]), "ls-tree")
            .split(separator: "\0").map(String.init)
    }
}

/// A file, or what's in a package, as it is on disk: to see whether it was
/// written since.
public struct DiskState: Equatable, Sendable {
    private struct File: Equatable {
        var modified, size, id: Int64
        var nanoseconds: Int
    }
    private var files: [String: File] = [:]

    public init(of url: URL) {
        add(url.path, as: "")
        for name in (try? FileManager.default.subpathsOfDirectory(atPath: url.path)) ?? [] { add(url.path + "/" + name, as: name) }
    }

    private mutating func add(_ path: String, as name: String) {
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        files[name] = File(modified: Int64(info.st_mtimespec.tv_sec), size: info.st_size, id: Int64(bitPattern: info.st_ino), nanoseconds: info.st_mtimespec.tv_nsec)
    }
}

/// Commits shown as one: auto-commit makes many while a note is written.
public struct HistoryEntry: Equatable, Sendable, Identifiable {
    /// Newest first.
    public private(set) var commits: [GitRepository.Commit]
    public var id: String { commits[0].id }
    public var date: Date { commits[0].date }

    /// How far apart they can be.
    public static let gap: TimeInterval = 30 * 60

    /// Joins commits that follow one another on the same day, by the same
    /// author, and only edit the same one file. Putting back a version is an
    /// entry of its own.
    public static func grouped(_ commits: [GitRepository.Commit], calendar: Calendar = .current) -> [HistoryEntry] {
        var entries: [HistoryEntry] = []
        for commit in commits {
            if let later = entries.last?.commits.last, later.author == commit.author,
               let file = editedFile(later), file == editedFile(commit),
               abs(later.date.timeIntervalSince(commit.date)) <= gap, calendar.isDate(later.date, inSameDayAs: commit.date) {
                entries[entries.count - 1].commits.append(commit)
            } else {
                entries.append(.init(commits: [commit]))
            }
        }
        return entries
    }

    private static func editedFile(_ commit: GitRepository.Commit) -> String? {
        commit.restored == nil && commit.changes.count == 1 && commit.changes[0].kind == .modified ? commit.changes[0].path : nil
    }
}
