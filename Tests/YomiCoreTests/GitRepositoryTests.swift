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

    /// A throwaway repository with the notes in a subfolder, so the tests also
    /// cover path handling relative to the top level.
    final class Sandbox {
        let repo: URL
        let notes: URL

        init() throws {
            repo = FileManager.default.temporaryDirectory.appendingPathComponent("yomi-git-\(UUID().uuidString)")
            notes = repo.appendingPathComponent("notes")
            try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
            git("init", "-q")
            git("config", "user.name", "Yomi Tests")
            git("config", "user.email", "tests@example.invalid")
            git("config", "commit.gpgsign", "false")
        }

        @discardableResult
        func git(_ args: String...) -> String {
            GitRepository.run(Array(args), in: repo).output
        }

        func write(_ text: String, _ path: String, inRepoRoot: Bool = false) throws {
            let url = (inRepoRoot ? repo : notes).appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }

        var lastMessage: String { git("log", "-1", "--format=%B").trimmingCharacters(in: .whitespacesAndNewlines) }
        var commitCount: Int { Int(git("rev-list", "--count", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 }

        deinit { try? FileManager.default.removeItem(at: repo) }
    }

    @Test func notAFolderInARepository() {
        let plain = FileManager.default.temporaryDirectory.appendingPathComponent("yomi-plain-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: plain) }
        #expect(GitRepository.find(for: plain) == nil)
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

    @Test func anIgnoredNotesFolderIsNotARepository() throws {
        let box = try Sandbox()
        try box.write("notes/\n", ".gitignore", inRepoRoot: true)
        #expect(GitRepository.find(for: box.notes) == nil)
        #expect(GitRepository.find(for: box.repo) != nil)
    }

    @Test func leavesChangesOutsideTheNotesFolderAlone() throws {
        let box = try Sandbox()
        let repo = try #require(GitRepository.find(for: box.notes))
        try box.write("code", "outside.txt", inRepoRoot: true)
        box.git("add", "outside.txt")
        try box.write("# Note", "note.md")

        #expect(try repo.commitChanges() == .committed(message: "Add note.md"))
        // Still staged, not committed.
        let status = box.git("status", "--porcelain")
        #expect(status.contains("A  outside.txt"))
        #expect(!box.git("show", "--name-only", "--format=", "HEAD").contains("outside.txt"))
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
