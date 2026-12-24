import Foundation
import Testing
@testable import YomiCore

@Suite struct GitHistoryTests {
    typealias Sandbox = GitRepositoryTests.Sandbox

    @Test func aFilesHistoryFollowsItsRenames() throws {
        let box = try Sandbox()
        let repo = try #require(GitRepository.find(for: box.notes))
        #expect(try repo.history() == [])
        try box.write("one\ntwo\nthree\n", "In [box]/Café *.md")
        _ = try repo.commitChanges()
        try box.write("other", "In [box]/Café x.md")
        _ = try repo.commitChanges()
        box.git("mv", "In [box]/Café *.md", "Plan.md")
        _ = try repo.commitChanges()
        try box.write("one\n2\nthree\n", "Plan.md")
        _ = try repo.commitChanges()

        let all = try repo.history()
        #expect(all.count == 4)
        #expect(all[0].subject == "Edit Plan.md")
        #expect(all[0].author == "Yomi Tests")
        #expect(abs(all[0].date.timeIntervalSinceNow) < 60)
        #expect(try repo.history(skip: 1, limit: 2) == Array(all[1...2]))

        let plan = try repo.history(of: "Plan.md")
        #expect(plan.map(\.changes) == [[.init(kind: .modified, path: "Plan.md")],
                                        [.init(kind: .renamed(from: "In [box]/Café *.md"), path: "Plan.md")],
                                        [.init(kind: .added, path: "In [box]/Café *.md")]])
        // Not `x`, though the name as a pattern would match it.
        #expect(try repo.history(of: "In [box]/Café *.md").count == 2)

        let first = plan[2].id
        #expect(repo.contents(of: "In [box]/Café *.md", at: first) == Data("one\ntwo\nthree\n".utf8))
        #expect(repo.contents(of: "Plan.md", at: first) == nil)
    }

    @Test func whatsPutBackSaysWhichVersion() throws {
        let box = try Sandbox()
        let repo = try #require(GitRepository.find(for: box.notes))
        try box.write("one", "[a] Plan.md")
        try box.write("rtf", "Rich.rtfd/TXT.rtf")
        _ = try repo.commitChanges()
        try box.write("two", "[a] Plan.md")
        _ = try repo.commitChanges()
        try box.write("x", "Other.md")
        _ = try repo.commitChanges()
        let old = try repo.history()[2]
        // As of the commit that changed it, not one after that.
        #expect(try repo.version(of: "Rich.rtfd", at: "HEAD").commit == old.id)
        let version = try repo.version(of: "[a] Plan.md", at: old.id)
        #expect(version == .init(commit: old.id, date: old.date))

        try box.write("one", "[a] Plan.md")
        try box.write("not this", "Other.md")
        box.git("add", "Other.md")
        guard case .committed(let message) = try repo.commitRestored("[a] Plan.md", to: version) else { Issue.record("not committed"); return }
        #expect(message.hasPrefix("Restore [a] Plan.md to \(old.id.prefix(7)) (20"))
        let commit = try repo.history()[0]
        #expect(commit.restored == version)
        #expect(commit.subject == message)
        #expect(commit.changes == [.init(kind: .modified, path: "[a] Plan.md")])
        #expect(try repo.history()[1].restored == nil)
        #expect(try repo.uncommittedChanges() == [.init(kind: .modified, path: "Other.md")])
        #expect(try repo.commitRestored("[a] Plan.md", to: version) == .nothingToCommit)
        // Not joined with edits around it.
        #expect(HistoryEntry.grouped(try repo.history(of: "[a] Plan.md")).map(\.commits.count) == [1, 1, 1])
    }

    @Test func whatIsntCommitted() throws {
        let box = try Sandbox()
        let repo = try #require(GitRepository.find(for: box.notes))
        for name in ["edit.md", "delete.md", "rename.md"] { try box.write("text of \(name)\n", name) }
        try box.write("rtf", "Rich.rtfd/TXT.rtf")
        _ = try repo.commitChanges()
        #expect(try repo.uncommittedChanges() == [])
        #expect(try repo.files(in: "Rich.rtfd", at: "HEAD") == ["Rich.rtfd/TXT.rtf"])
        try box.write("changed", "edit.md")
        try box.write("new", "New folder/né.md")
        try FileManager.default.removeItem(at: box.repo.appendingPathComponent("delete.md"))
        box.git("mv", "rename.md", "renamed.md")
        let changes = try repo.uncommittedChanges()
        #expect(changes.count == 4)
        for change in [GitRepository.Change(kind: .modified, path: "edit.md"), .init(kind: .added, path: "New folder/né.md"),
                       .init(kind: .deleted, path: "delete.md"), .init(kind: .renamed(from: "rename.md"), path: "renamed.md")] {
            #expect(changes.contains(change))
        }
    }

    @Test func whatReplacingAPackageLoses() throws {
        let box = try Sandbox()
        let repo = try #require(GitRepository.find(for: box.notes))
        try box.write("rtf", "[a].rtfd/TXT.rtf")
        try box.write("one", "[a].rtfd/one.txt")
        try box.write("*.log", ".gitignore")
        _ = try repo.commitChanges()
        func lost() throws -> [String] { try repo.changesLost(byReplacing: "[a].rtfd").map(\.path).sorted() }
        #expect(try lost() == [])
        let url = box.repo.appendingPathComponent("[a].rtfd"), before = DiskState(of: url)
        #expect(DiskState(of: url) == before)
        // Beside it, or only like its name.
        try box.write("x", "a.rtfd/TXT.rtf")
        try box.write("x", "[a].rtfd2")
        #expect(try lost() == [])
        try box.write("ignored", "[a].rtfd/x.log")
        try box.write("new", "[a].rtfd/new.txt")
        #expect(DiskState(of: url) != before)
        let two = DiskState(of: url)
        // Written in place, which leaves the package's own date alone.
        try Data("two".utf8).write(to: url.appendingPathComponent("one.txt"))
        #expect(DiskState(of: url) != two)
        #expect(try lost() == ["[a].rtfd/new.txt", "[a].rtfd/one.txt", "[a].rtfd/x.log"])
        try FileManager.default.removeItem(at: url)
        #expect(try lost() == [] && DiskState(of: url) != two)
    }

    @Test func editsCloseTogetherAreOneEntry() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let noon = Date(timeIntervalSince1970: 1_800_000_000 - 1_800_000_000.truncatingRemainder(dividingBy: 86400) + 43200)
        func commit(_ id: String, _ minutes: Double, _ path: String = "a.md", _ kind: GitRepository.Change.Kind = .modified, by author: String = "me") -> GitRepository.Commit {
            .init(id: id, date: noon.addingTimeInterval(minutes * 60), author: author, subject: "", changes: [.init(kind: kind, path: path)])
        }
        func groups(_ commits: GitRepository.Commit...) -> [String] {
            HistoryEntry.grouped(commits, calendar: calendar).map { $0.commits.map(\.id).joined() }
        }
        // Each within half an hour of the next, however long in all.
        #expect(groups(commit("1", 0), commit("2", -20), commit("3", -45), commit("4", -90)) == ["123", "4"])
        #expect(groups(commit("1", 0), commit("2", -1, "b.md"), commit("3", -2)) == ["1", "2", "3"])
        #expect(groups(commit("1", 0), commit("2", -1, by: "you"), commit("3", -2, by: "you")) == ["1", "23"])
        #expect(groups(commit("1", 0), commit("2", -1, "a.md", .added)) == ["1", "2"])
        // Either side of midnight.
        #expect(groups(commit("1", 725), commit("2", 715)) == ["1", "2"])
    }

    @Test func changedWordsAreMarked() {
        func words(_ old: String, _ new: String) -> ([String], [String]) {
            let ranges = TextDiff.changedWords(old, new)
            return (ranges.old.map { (old as NSString).substring(with: $0) }, ranges.new.map { (new as NSString).substring(with: $0) })
        }
        #expect(words("Plant the garlic 🧄 today", "Plant the leeks 🧄 today") == (["garlic"], ["leeks"]))
        #expect(words("Buy eggs", "Buy eggs and milk") == ([], [" and milk"]))
        // Hardly the same line.
        #expect(words("Something else entirely", "Nothing of that is left here") == ([], []))
    }

    @Test func linesOfADiff() throws {
        let edited = try TextDiff(from: "one\ntwo\nthree\n", to: "one\n2\nthree\n")
        #expect(edited.lines.map(\.kind) == [.same, .removed, .added, .same])
        #expect(edited.lines.map(\.text) == ["one", "two", "2", "three"])
        #expect(try TextDiff(from: "a\nb", to: "a\nb").isEmpty)
        #expect(try TextDiff(from: "", to: "a").lines.map(\.kind) == [.added])
        let diff = TextDiff(unified: "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1,3 +1,3 @@\n # A\n--- list\n+++ list\n end\n\\ No newline at end of file\n")
        #expect(diff.lines.map(\.text) == ["# A", "-- list", "++ list", "end"])
        #expect(diff.lines.map(\.kind) == [.same, .removed, .added, .same])
        #expect(diff.lines.map(\.number) == [0, 1, 1, 2])
        #expect(TextDiff("a\nb\n", kind: .added).lines.count == 2)
        #expect(TextDiff("a\r\nb\r\n", kind: .added).lines.map(\.text) == ["a", "b"])
        #expect(TextDiff(unified: "@@ -1,2 +1,2 @@\n a\r\n-b\r\n+c\r\n").lines.map(\.text) == ["a", "b", "c"])
    }
}
