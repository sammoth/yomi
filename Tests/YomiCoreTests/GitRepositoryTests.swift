import Foundation
import Testing
@testable import YomiCore

@Suite struct GitRepositoryTests {
    @Test func messagesNameWhatChanged() {
        typealias C = GitRepository.Change
        #expect(GitRepository.message(for: [C(kind: .modified, path: "Inbox/Groceries.md")]) == "Edit Inbox/Groceries.md")
        #expect(GitRepository.message(for: [C(kind: .renamed(from: "a.md"), path: "b.md")]) == "Rename a.md to b.md")
        #expect(GitRepository.message(for: [C(kind: .added, path: "a.md"), C(kind: .added, path: "b.md")])
                == "Add 2 files\n\n- Add a.md\n- Add b.md")
        #expect(GitRepository.message(for: [C(kind: .added, path: "a.md"), C(kind: .deleted, path: "b.md")])
                == "Update 2 files\n\n- Add a.md\n- Delete b.md")
    }

    @Test func timeLimitsIncludeWhatGitStarts() throws {
        let box = try Sandbox()
        func run(_ script: String, timeout: TimeInterval?) -> (result: GitRepository.Result, time: Duration) {
            var result: GitRepository.Result?
            let time = ContinuousClock().measure { result = GitRepository.run(["-c", "alias.x=!" + script, "x"], in: box.repo, timeout: timeout) }
            return (result!, time)
        }
        let stopped = run("sleep 2; touch late", timeout: 0.5)
        #expect(stopped.result.status == -1 && stopped.result.output.hasPrefix("no answer") && stopped.time < .seconds(2))
        // One that doesn't stop when it's asked to.
        let stubborn = run("trap '' TERM; echo a; sleep 20; sleep 20", timeout: 0.5)
        #expect(stubborn.result.status == -1 && stubborn.time < .seconds(8))
        // Left behind by a git that's done.
        let left = run("sleep 20 & echo done", timeout: nil)
        #expect(left.result.status == 0 && left.result.output == "done\n" && left.time < .seconds(8))
        let much = run("yes | head -c 3000000; yes | head -c 300000 >&2", timeout: 30)
        #expect(much.result.status == 0 && much.result.output.utf8.count == 3_000_000)
        Thread.sleep(forTimeInterval: 2)
        #expect(!FileManager.default.fileExists(atPath: box.repo.appendingPathComponent("late").path))
    }

    /// A throwaway repository whose root is the notes folder.
    final class Sandbox {
        let repo: URL
        var notes: URL { repo }

        init() throws {
            repo = FileManager.default.temporaryDirectory.appendingPathComponent("yomi-git-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
            Self.initRepo(repo)
        }

        static func initRepo(_ url: URL) {
            for args in [["init", "-q"], ["config", "user.name", "Yomi Tests"], ["config", "user.email", "tests@example.invalid"],
                         ["config", "commit.gpgsign", "false"]] {
                _ = GitRepository.run(args, in: url)
            }
        }

        @discardableResult
        func git(_ args: String...) -> String {
            GitRepository.run(Array(args), in: repo).output
        }

        func write(_ text: String, _ path: String) throws {
            let url = repo.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }

        var lastMessage: String { git("log", "-1", "--format=%B").trimmingCharacters(in: .whitespacesAndNewlines) }
        var commitCount: Int { Int(git("rev-list", "--count", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 }
        var committedPaths: String { git("ls-tree", "-r", "--name-only", "HEAD") }

        deinit { try? FileManager.default.removeItem(at: repo) }
    }

    @Test func notAFolderInARepository() {
        let plain = FileManager.default.temporaryDirectory.appendingPathComponent("yomi-plain-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: plain) }
        #expect(GitRepository.find(for: plain) == nil)
    }

    @Test func leavesOutAnotherRepositorysVariables() {
        let kept = GitRepository.withoutRepository(["GIT_DIR": "/x/.git", "GIT_WORK_TREE": "/x", "GIT_INDEX_FILE": "/x/.git/index",
                                                    "GIT_SSH_COMMAND": "ssh -v", "HOME": "/h"])
        #expect(kept == ["GIT_SSH_COMMAND": "ssh -v", "HOME": "/h"])
    }

    @Test func onlyTheRepositoryRootCounts() throws {
        let box = try Sandbox()
        try box.write("x", "Sub/note.md")
        #expect(GitRepository.find(for: box.repo) != nil)
        #expect(GitRepository.find(for: box.repo.appendingPathComponent("Sub")) == nil)
    }

    /// Git takes a colon in a path for the end of it.
    @Test(arguments: ["Notes", "My:folder/Notes"])
    func neverUsesTheRepositoryAFolderIsIn(_ path: String) throws {
        let box = try Sandbox()
        try box.write("outer", "outer.md")
        box.git("add", "-A")
        box.git("commit", "-qm", "outer")
        let notes = box.repo.appendingPathComponent(path)
        try box.write("inner", path + "/inner.md")
        Sandbox.initRepo(notes)
        let repo = try #require(GitRepository.find(for: notes))
        try FileManager.default.moveItem(at: notes.appendingPathComponent(".git"), to: notes.appendingPathComponent("was-git"))
        #expect(throws: GitRepository.Failure.self) { try repo.commitChanges() }
        #expect(box.commitCount == 1 && box.git("diff", "--cached", "--name-only").isEmpty)
    }

    @Test func commitsAddsEditsRenamesAndDeletes() throws {
        let box = try Sandbox()
        let repo = try #require(GitRepository.find(for: box.notes))

        try box.write("# A", "a.md")
        try box.write("# B", "Sub/b.md")
        #expect(try repo.commitChanges() == .committed(message: "Add 2 files\n\n- Add Sub/b.md\n- Add a.md"))

        #expect(try repo.commitChanges() == .nothingToCommit)

        try box.write("# A edited", "a.md")
        #expect(try repo.commitChanges() == .committed(message: "Edit a.md"))
        #expect(box.lastMessage == "Edit a.md")

        try FileManager.default.moveItem(at: box.notes.appendingPathComponent("Sub/b.md"), to: box.notes.appendingPathComponent("Sub/c.md"))
        #expect(try repo.commitChanges() == .committed(message: "Rename Sub/b.md to Sub/c.md"))

        try FileManager.default.removeItem(at: box.notes.appendingPathComponent("a.md"))
        #expect(try repo.commitChanges() == .committed(message: "Delete a.md"))
        #expect(box.commitCount == 4)
    }

    @Test func nestedRepositoriesAreLeftAlone() throws {
        let box = try Sandbox()
        let repo = try #require(GitRepository.find(for: box.notes))
        // A repository of its own inside the notes folder, deeper than one level.
        let nested = box.repo.appendingPathComponent("Shared/Team")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        Sandbox.initRepo(nested)
        try box.write("inner", "Shared/Team/inner.md")
        try box.write("# Note", "note.md")

        #expect(repo.nestedRepositories() == ["Shared/Team"])
        #expect(try repo.commitChanges() == .committed(message: "Add note.md"))
        #expect(!box.committedPaths.contains("Shared"))

        try box.write("inner edited", "Shared/Team/inner.md")
        #expect(try repo.commitChanges() == .nothingToCommit)
    }

    @Test func anExistingGitlinkIsNotUpdated() throws {
        let box = try Sandbox()
        let nested = box.repo.appendingPathComponent("Shared")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        Sandbox.initRepo(nested)
        try box.write("v1", "Shared/inner.md")
        _ = GitRepository.run(["add", "-A"], in: nested)
        _ = GitRepository.run(["commit", "-q", "-m", "v1"], in: nested)
        // Someone recorded it in the outer repository as a gitlink.
        box.git("add", "Shared")
        box.git("commit", "-q", "-m", "Add Shared")
        let before = box.git("ls-tree", "HEAD", "Shared")

        try box.write("v2", "Shared/inner.md")
        _ = GitRepository.run(["commit", "-q", "-am", "v2"], in: nested)
        let repo = try #require(GitRepository.find(for: box.notes))
        #expect(repo.nestedRepositories() == ["Shared"])
        #expect(try repo.commitChanges() == .nothingToCommit)
        #expect(box.git("ls-tree", "HEAD", "Shared") == before)
    }

    @Test(arguments: ["merge", "rebase", "cherry-pick"])
    func waitsForConflictsToBeResolved(_ command: String) throws {
        let box = try Sandbox()
        let repo = try #require(GitRepository.find(for: box.notes))
        box.git("checkout", "-q", "-b", "mine")
        try box.write("one", "a.md")
        _ = try repo.commitChanges()
        box.git("checkout", "-q", "-b", "theirs")
        try box.write("theirs", "a.md")
        _ = try repo.commitChanges()
        box.git("checkout", "-q", "mine")
        try box.write("mine", "a.md")
        _ = try repo.commitChanges()
        #expect(try !repo.isUnfinished())

        box.git(command, "theirs")
        let head = box.git("rev-parse", "HEAD")
        #expect(try repo.commitChanges() == .waiting)
        #expect(box.git("rev-parse", "HEAD") == head)
        #expect(box.git("status", "--short").contains("UU a.md"))

        box.git(command, "--abort")
        try box.write("mine again", "a.md")
        #expect(try repo.commitChanges() == .committed(message: "Edit a.md"))
    }

    /// A commit's timer mustn't fire while the main thread waits for git.
    @Test @MainActor func nothingElseRunsMeanwhile() throws {
        let box = try Sandbox()
        var fired = false
        let timer = Timer(timeInterval: 0.01, repeats: false) { _ in fired = true }
        RunLoop.main.add(timer, forMode: .common)
        for _ in 0..<5 { _ = GitRepository.run(["-c", "alias.wait=!sleep 0.05", "wait"], in: box.repo) }
        #expect(!fired)
        timer.invalidate()
    }
}

@Suite struct FileWatcherTests {
    @Test func privatePrefixIsIgnoredWhenComparing() {
        #expect(FileWatcher.canonical("/private/tmp/notes/.git/index") == "/tmp/notes/.git/index")
        #expect(FileWatcher.canonical("/private/var/folders/x") == "/var/folders/x")
        #expect(FileWatcher.canonical("/Users/me/Notes/a.md") == "/Users/me/Notes/a.md")
        #expect(FileWatcher.canonical("/private/tmpfile") == "/private/tmpfile")
    }
}
