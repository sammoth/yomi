import Foundation

/// Sending commits to the remote branch the current one follows, and getting
/// its commits. Never forces anything, and leaves conflicts alone: they're for
/// the user to solve in git.
extension GitRepository {
    public struct Upstream: Equatable, Sendable {
        /// As git shows it: `origin/main`.
        public let name: String
        public let remote: String
        /// The branch there, in full.
        public let ref: String
        /// Commits it doesn't have, and those it has that aren't here, as of
        /// the last fetch. All that are here when it isn't there: the remote
        /// is new, or it was never fetched.
        public let ahead, behind: Int
    }

    public enum MergeOutcome: Equatable, Sendable {
        case upToDate
        case merged
        /// Both sides changed the same parts of these. Nothing was touched.
        case conflicts([String])
    }

    /// Nil when the current branch doesn't follow one, or it isn't known yet.
    public func upstream() throws -> Upstream? {
        let head = run(["symbolic-ref", "-q", "HEAD"])
        guard head.status == 0 else { return nil }
        let branch = head.output.trimmingCharacters(in: .newlines)
        let fields = try check(run(["for-each-ref", "--format=%(upstream:short)%00%(upstream:remotename)%00%(upstream:remoteref)", branch]), "for-each-ref")
            .trimmingCharacters(in: .newlines).split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 3, !fields[0].isEmpty, !fields[2].isEmpty else { return nil }
        let isThere = run(["rev-parse", "--verify", "-q", "@{upstream}^{commit}"]).status == 0
        let numbers = try check(run(["rev-list", "--count"] + (isThere ? ["--left-right", "HEAD...@{upstream}"] : ["HEAD"])), "rev-list")
            .split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        guard let ahead = numbers.first else { throw Failure(command: "rev-list", output: "no counts") }
        return Upstream(name: fields[0], remote: fields[1], ref: fields[2], ahead: ahead, behind: isThere ? numbers.last! : 0)
    }

    /// How long the network gets.
    private static let networkTimeout: TimeInterval = 120

    /// Gets the remote's commits, without changing any files here.
    public func fetch(from upstream: Upstream) throws {
        try check(run(["fetch", "--quiet", upstream.remote], timeout: Self.networkTimeout), "fetch")
    }

    /// Merges what was fetched. Uncommitted changes to the same files make it
    /// fail, with nothing changed.
    public func mergeUpstream() throws -> MergeOutcome {
        if try isUnfinished() { throw Failure(command: "merge", output: "A merge or rebase isn\u{2019}t finished in this folder.") }
        guard let upstream = try upstream(), upstream.behind > 0 else { return .upToDate }
        if upstream.ahead > 0 {
            // Tried out without files first, so that none ever has conflict
            // markers in it, even for a moment.
            let trial = run(["merge-tree", "--write-tree", "--name-only", "--no-messages", "-z", "HEAD", "@{upstream}"])
            if trial.status == 1 {
                // The first is the tree it made.
                return .conflicts(trial.output.split(separator: "\0").dropFirst().map(String.init))
            }
            // Also when git is too old to have that.
            try check(trial, "merge-tree")
        }
        try check(run(["merge", "--quiet", "--no-edit", "--no-autostash", "--ff", "@{upstream}"]), "merge")
        return .merged
    }

    /// Fails when the remote has commits that aren't here.
    public func push(to upstream: Upstream) throws {
        let result = run(["push", "--quiet", upstream.remote, "HEAD:" + upstream.ref], timeout: Self.networkTimeout)
        if result.status != 0, result.output.contains("(fetch first)") || result.output.contains("(non-fast-forward)") {
            throw Failure(command: "push", output: "\(upstream.name) has commits that aren\u{2019}t here yet. Pull first, then push again.")
        }
        try check(result, "push")
    }
}
