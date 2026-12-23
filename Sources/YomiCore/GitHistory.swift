import Foundation

extension GitRepository {
    public struct Commit: Equatable, Sendable, Identifiable {
        public let id: String
        public let date: Date
        public let author: String
        /// The first line of its message.
        public let subject: String
        /// Empty for a merge. In a file's history, only that file's.
        public let changes: [Change]

        public init(id: String, date: Date, author: String, subject: String, changes: [Change]) {
            self.id = id
            self.date = date
            self.author = author
            self.subject = subject
            self.changes = changes
        }
    }

    /// The commits, newest first: all of them, or those that changed the file
    /// at `path`, under the names it had before too. Blocking, as is
    /// everything here.
    public func history(of path: String? = nil, skip: Int = 0, limit: Int = 200) throws -> [Commit] {
        // No commits yet.
        guard run(["rev-parse", "--verify", "-q", "HEAD"]).status == 0 else { return [] }
        // Names are taken as they are, whatever `*` or `[` is in them.
        var arguments = ["--literal-pathspecs", "log", "-z", "-M", "--name-status", "--format=%x1e%H%x1f%aI%x1f%an%x1f%s",
                         "--skip=\(skip)", "--max-count=\(limit)"]
        if let path { arguments += ["--follow", "--", path] }
        return parseLog(try check(run(arguments), "log"))
    }

    func parseLog(_ output: String) -> [Commit] {
        output.split(separator: "\u{1e}").compactMap { record in
            let parts = record.split(separator: "\0", maxSplits: 1, omittingEmptySubsequences: false)
            let header = parts[0].split(separator: "\u{1f}", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            guard header.count == 4, let date = try? Date(header[1], strategy: .iso8601) else { return nil }
            let changes = parts.count > 1 ? parseNameStatus(parts[1].trimmingCharacters(in: .newlines)) : []
            return Commit(id: header[0], date: date, author: header[2], subject: header[3], changes: changes)
        }
    }

    /// What isn't committed yet, new files included.
    public func uncommittedChanges() throws -> [Change] {
        let output = try check(run(["status", "--porcelain=v1", "-z", "--untracked-files=all"]), "status")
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
            else { changes.append(.init(kind: code == "??" || code.contains("A") ? .added : .modified, path: path)) }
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

/// Commits shown as one: auto-commit makes many while a note is written.
public struct HistoryEntry: Equatable, Sendable, Identifiable {
    /// Newest first.
    public private(set) var commits: [GitRepository.Commit]
    public var id: String { commits[0].id }
    public var date: Date { commits[0].date }

    /// How far apart they can be.
    public static let gap: TimeInterval = 30 * 60

    /// Joins commits that follow one another on the same day, by the same
    /// author, and only edit the same one file.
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
        commit.changes.count == 1 && commit.changes[0].kind == .modified ? commit.changes[0].path : nil
    }
}
