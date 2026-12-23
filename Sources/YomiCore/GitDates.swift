import Foundation

extension GitRepository {
    /// A commit, as far as the files' dates go.
    struct DatedCommit {
        let date: Date
        let isMerge: Bool
        let changes: [Change]
    }

    /// The last commit; nil without any.
    func head() -> String? {
        let result = run(["rev-parse", "--verify", "-q", "HEAD"])
        return result.status == 0 ? result.output.trimmingCharacters(in: .newlines) : nil
    }

    /// The commits up to `head`, newest first, or only those since `base`.
    /// Files with the same contents under another name count as renamed. The
    /// date is when a change was first committed, which rebasing keeps.
    func datedCommits(to head: String, since base: String? = nil) throws -> [DatedCommit] {
        let range = base.map { "\($0)..\(head)" } ?? head
        let output = try check(run(["log", "-z", "-M100%", "--name-status", "--no-show-signature", "--format=%x1e%P%x1f%at", range, "--"]), "log")
        return output.split(separator: "\u{1e}").compactMap { record in
            let parts = record.split(separator: "\0", maxSplits: 1, omittingEmptySubsequences: false)
            let header = parts[0].split(separator: "\u{1f}", omittingEmptySubsequences: false)
            guard header.count == 2, let seconds = TimeInterval(header[1]) else { return nil }
            return DatedCommit(date: Date(timeIntervalSince1970: seconds), isMerge: header[0].contains(" "),
                               changes: parts.count > 1 ? parseNameStatus(parts[1].trimmingCharacters(in: .newlines)) : [])
        }
    }

    func isAncestor(_ old: String, of new: String) -> Bool {
        run(["merge-base", "--is-ancestor", old, new]).status == 0
    }

    /// When each file was last changed, going by `commits` (newest first) and,
    /// for files they don't change, by `earlier`. A file that was only renamed
    /// or moved keeps its date.
    static func dates(from commits: [DatedCommit], earlier: [String: Date] = [:]) -> [String: Date] {
        var dates = earlier
        // Paths that were met: what older commits did to them doesn't count.
        var met = Set<String>()
        // Files still without a date, by the name they had at that point.
        var renamed: [String: [String]] = [:]
        for commit in commits {
            func take(_ path: String) -> [String] {
                (renamed.removeValue(forKey: path) ?? []) + (met.insert(path).inserted ? [path] : [])
            }
            var moves: [(old: String, files: [String])] = []
            for change in commit.changes {
                switch change.kind {
                case .added, .modified: for file in take(change.path) { dates[file] = commit.date }
                case .deleted: for file in take(change.path) { dates[file] = nil }
                case .renamed(let old): moves.append((old, take(change.path)))
                }
            }
            // After the rest: something else can have taken the old name.
            for (old, files) in moves {
                renamed[old, default: []] += files
                if met.insert(old).inserted { dates[old] = nil }
            }
        }
        for (old, files) in renamed { for file in files { dates[file] = earlier[old] } }
        return dates
    }
}

/// Dates files by the commit that last changed them. In a new clone, the
/// files' own dates are all of when it was made.
///
/// Not thread-safe, and it blocks: use it from the scanner's queue.
public final class GitDates: @unchecked Sendable {
    private let root: URL
    private var repository: GitRepository?
    /// The commit `dates` goes up to.
    private var head: String?
    private var dates: [String: Date] = [:]

    public init(root: URL) { self.root = root }

    /// The files with their commits' dates. Those with changes that aren't
    /// committed, or that git doesn't have, keep their own, as do all of them
    /// outside a repository.
    public func dated(_ snapshot: FolderSnapshot) -> FolderSnapshot {
        if repository == nil { repository = GitRepository.find(for: root) }
        guard let repository else { return snapshot }
        do {
            try read(repository)
            guard !dates.isEmpty else { return snapshot }
            return Self.apply(dates, except: Set(try repository.uncommittedChanges().flatMap { change -> [String] in
                if case .renamed(let old) = change.kind { return [change.path, old] }
                return [change.path]
            }), to: snapshot)
        } catch {
            // It may not be there any more.
            self.repository = nil
            head = nil
            dates = [:]
            return snapshot
        }
    }

    private func read(_ repository: GitRepository) throws {
        let now = repository.head()
        guard now != head else { return }
        guard let now else {
            head = nil
            dates = [:]
            return
        }
        // After a merge, which of two commits is newer isn't clear from the
        // new ones alone.
        if let head, repository.isAncestor(head, of: now) {
            let new = try repository.datedCommits(to: now, since: head)
            if !new.contains(where: \.isMerge) {
                dates = GitRepository.dates(from: new, earlier: dates)
                self.head = now
                return
            }
        }
        dates = GitRepository.dates(from: try repository.datedCommits(to: now))
        head = now
    }

    static func apply(_ dates: [String: Date], except changed: Set<String>, to snapshot: FolderSnapshot) -> FolderSnapshot {
        // To git, a rich text package is a folder with files in it.
        let packages = Set(snapshot.entries.filter(\.url.hasDirectoryPath).map(\.relativePath))
        func package(of path: String) -> String? {
            var end = path.startIndex
            while let slash = path[end...].firstIndex(of: "/") {
                let folder = String(path[..<slash])
                if packages.contains(folder) { return folder }
                end = path.index(after: slash)
            }
            return nil
        }
        var (dates, changed) = (dates, changed)
        if !packages.isEmpty {
            for (path, date) in dates {
                if let package = package(of: path) { dates[package] = max(dates[package] ?? date, date) }
            }
            changed.formUnion(changed.compactMap(package(of:)))
        }
        var snapshot = snapshot
        for i in snapshot.entries.indices {
            let path = snapshot.entries[i].relativePath
            if !changed.contains(path), let date = dates[path] { snapshot.entries[i].modified = date }
        }
        return snapshot
    }
}
