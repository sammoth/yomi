import Foundation
import Testing
@testable import YomiCore

@Suite struct GitRemoteTests {
    /// A remote on this disk, and two copies that follow it.
    final class Pair {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("yomi-remote-\(UUID().uuidString)")
        let here, there: GitRepository

        static func copy(_ name: String, in folder: URL) throws -> GitRepository {
            _ = GitRepository.run(["clone", "-q", "remote.git", name], in: folder)
            let url = folder.appendingPathComponent(name)
            for setting in [["user.name", "Yomi Tests"], ["user.email", "tests@example.invalid"], ["commit.gpgsign", "false"]] {
                _ = GitRepository.run(["config"] + setting, in: url)
            }
            return try #require(GitRepository.find(for: url))
        }

        init() throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            _ = GitRepository.run(["init", "-q", "--bare", "-b", "main", "remote.git"], in: folder)
            here = try Self.copy("here", in: folder)
            try "one\ntwo\nthree\nfour\nfive\n".write(to: here.notesRoot.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)
            _ = try here.commitChanges()
            _ = GitRepository.run(["push", "-q", "-u", "origin", "HEAD:main"], in: here.notesRoot)
            there = try Self.copy("there", in: folder)
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        func write(_ text: String, _ path: String = "a.md", in repository: GitRepository, commit: Bool = true) throws {
            try text.write(to: repository.notesRoot.appendingPathComponent(path), atomically: true, encoding: .utf8)
            if commit { _ = try repository.commitChanges() }
        }

        func read(_ path: String = "a.md", in repository: GitRepository) throws -> String {
            try String(contentsOf: repository.notesRoot.appendingPathComponent(path), encoding: .utf8)
        }

        func pull(_ repository: GitRepository) throws -> GitRepository.MergeOutcome {
            try repository.fetch(from: #require(try repository.upstream()))
            return try repository.mergeUpstream()
        }

        func push(_ repository: GitRepository) throws { try repository.push(to: #require(try repository.upstream())) }
    }

    @Test func noRemote() throws {
        let box = try GitRepositoryTests.Sandbox()
        let repo = try #require(GitRepository.find(for: box.notes))
        #expect(try repo.upstream() == nil)
        try box.write("a", "a.md")
        _ = try repo.commitChanges()
        #expect(try repo.upstream() == nil)
        #expect(try repo.mergeUpstream() == .upToDate)
    }

    @Test func sendsAndReceives() throws {
        let pair = try Pair()
        #expect(try pair.pull(pair.there) == .upToDate)
        try pair.write("one\ntwo\nthree\nfour\n5\n", in: pair.here)
        #expect(try pair.here.upstream()?.ahead == 1)
        try pair.push(pair.here)
        #expect(try pair.here.upstream() == .init(name: "origin/main", remote: "origin", ref: "refs/heads/main", ahead: 0, behind: 0))
        // Changes to other parts of the same note.
        try pair.write("1\ntwo\nthree\nfour\nfive\n", in: pair.there)
        // The remote has something new.
        #expect(throws: GitRepository.Failure.self) { try pair.push(pair.there) }
        #expect(try pair.pull(pair.there) == .merged)
        #expect(try pair.read(in: pair.there) == "1\ntwo\nthree\nfour\n5\n")
        try pair.push(pair.there)
        #expect(try pair.pull(pair.here) == .merged)
        #expect(try pair.read(in: pair.here) == "1\ntwo\nthree\nfour\n5\n")
    }

    @Test func theFirstCommitsGoToANewRemote() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("yomi-remote-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = GitRepository.run(["init", "-q", "--bare", "-b", "main", "remote.git"], in: folder)
        let here = try Pair.copy("here", in: folder)
        // Nothing to send yet, and the branch isn't there for git either.
        #expect(try here.upstream() == nil)
        func counts(_ repository: GitRepository) throws -> [Int]? { try repository.upstream().map { [$0.ahead, $0.behind] } }
        for name in ["a.md", "b.md"] {
            try name.write(to: here.notesRoot.appendingPathComponent(name), atomically: true, encoding: .utf8)
            _ = try here.commitChanges()
        }
        #expect(try counts(here) == [2, 0])
        try here.fetch(from: #require(try here.upstream()))
        #expect(try here.mergeUpstream() == .upToDate)
        try here.push(to: #require(try here.upstream()))
        #expect(try counts(here) == [0, 0])
    }

    @Test func conflictsChangeNothing() throws {
        let pair = try Pair()
        try pair.write("here\ntwo\nthree\nfour\nfive\n", in: pair.here)
        try pair.push(pair.here)
        try pair.write("there\ntwo\nthree\nfour\nfive\n", in: pair.there)
        try pair.write("not committed", "é.md", in: pair.there, commit: false)
        let head = pair.there.run(["rev-parse", "HEAD"]).output
        #expect(try pair.pull(pair.there) == .conflicts(["a.md"]))
        #expect(try pair.read(in: pair.there) == "there\ntwo\nthree\nfour\nfive\n")
        #expect(try pair.read("é.md", in: pair.there) == "not committed")
        #expect(pair.there.run(["rev-parse", "HEAD"]).output == head)
        #expect(try !pair.there.isUnfinished())
        #expect(try pair.there.upstream().map { [$0.ahead, $0.behind] } == [1, 1])
    }

    @Test func uncommittedChangesArentOverwritten() throws {
        let pair = try Pair()
        try pair.write("changed\n", in: pair.here)
        try pair.push(pair.here)
        try pair.write("mine\n", in: pair.there, commit: false)
        #expect(throws: GitRepository.Failure.self) { try pair.pull(pair.there) }
        #expect(try pair.read(in: pair.there) == "mine\n")
        #expect(try !pair.there.isUnfinished())
    }
}
