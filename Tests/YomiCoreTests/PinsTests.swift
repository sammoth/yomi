import Foundation
import Testing
@testable import YomiCore

@Suite final class PinsTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("yomi-pins-\(UUID().uuidString)").resolvingSymlinksInPath()
    let other = FileManager.default.temporaryDirectory.appendingPathComponent("yomi-pins-\(UUID().uuidString)").resolvingSymlinksInPath()

    init() throws {
        for path in ["Work/2026", "Home"] { try FileManager.default.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true) }
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        for path in ["Plan.md", "Work/A.md", "Work/2026/B.md"] { try "x".write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8) }
    }

    deinit { for folder in [root, other] { try? FileManager.default.removeItem(at: folder) } }

    private func file(_ path: String, in folder: URL? = nil) -> String? { try? String(contentsOf: (folder ?? root).appendingPathComponent(path), encoding: .utf8) }
    private func moved(_ old: String, _ new: String?) throws { try Pins.moved(from: (root, old), to: new.map { (root, $0) }) }

    @Test func theyreInFilesOfTheirOwn() throws {
        try Pins.setInList(true, "Work/A.md", in: root)
        try Pins.setInList(true, "Plan.md", in: root)
        try Pins.setInList(true, "Plan.md", in: root)
        try Pins.setInFolder(true, root.appendingPathComponent("Work/2026", isDirectory: true))
        try Pins.setInFolder(true, root.appendingPathComponent("Plan.md"))
        #expect(file(".yomi-pinned-list") == "Plan.md\nWork/A.md\n")
        #expect(file(".yomi-pinned") == "Plan.md\n")
        #expect(file("Work/.yomi-pinned") == "2026\n")

        let snapshot = FolderScanner(root: root).scan()
        #expect(snapshot.pins.inList == ["Plan.md", "Work/A.md"])
        #expect(snapshot.pins.inFolders == ["Plan.md", "Work/2026"])
        // They aren't shown or searched themselves.
        #expect(Set(snapshot.entries.map(\.relativePath)) == ["Plan.md", "Work/A.md", "Work/2026/B.md"])
        let library = LibrarySnapshot([.init(name: "Notes", content: snapshot)])
        #expect(library.pinnedInList == Set(library.entries.filter { $0.relativePath != "Work/2026/B.md" }.map(\.id)))
        #expect(NoteSearch.search(.init("yomi"), entries: library.entries, texts: library.texts).isEmpty)

        try Pins.setInList(false, "Plan.md", in: root)
        #expect(file(".yomi-pinned-list") == "Work/A.md\n")
        try Pins.setInList(false, "Work/A.md", in: root)
        #expect(file(".yomi-pinned-list") == nil)
    }

    @Test func theyFollowWhatsMoved() throws {
        func list() -> [String] { file(".yomi-pinned-list")?.split(separator: "\n").map(String.init) ?? [] }
        try "Gone.md\nPlan.md\nWork/2026/B.md\nWorkshop.md\n".write(to: root.appendingPathComponent(".yomi-pinned-list"), atomically: true, encoding: .utf8)
        try Pins.setInFolder(true, root.appendingPathComponent("Work"))
        // Renamed: still at the top of the same folder.
        try moved("Work", "Jobs")
        #expect(file(".yomi-pinned") == "Jobs\n")
        #expect(list() == ["Gone.md", "Jobs/2026/B.md", "Plan.md", "Workshop.md"])
        // In another folder it needn't be.
        try moved("Jobs", "Home/Jobs")
        #expect(file(".yomi-pinned") == nil && file("Home/.yomi-pinned") == nil)
        #expect(list() == ["Gone.md", "Home/Jobs/2026/B.md", "Plan.md", "Workshop.md"])
        try Pins.moved(from: (root, "Plan.md"), to: (other, "In/Plan.md"))
        #expect(file(".yomi-pinned-list", in: other) == "In/Plan.md\n")
        // In the Trash.
        try moved("Home", nil)
        #expect(list() == ["Gone.md", "Workshop.md"])
    }

    @Test func changesToThemAreSeen() {
        #expect(!FileWatcher.isHidden("/.yomi-pinned-list"))
        #expect(!FileWatcher.isHidden("/Work/.yomi-pinned"))
        #expect(FileWatcher.isHidden("/.obsidian/.yomi-pinned"))
        #expect(FileWatcher.isHidden("/.gitignore"))
        #expect(!FileWatcher.isHidden("/Work/A.md"))
    }

    @Test func commitsDontNameThem() {
        typealias Change = GitRepository.Change
        let pins = Change(kind: .added, path: "Work/.yomi-pinned"), note = Change(kind: .modified, path: "Plan.md")
        #expect(GitRepository.message(for: [pins]) == "Change what\u{2019}s pinned")
        #expect(GitRepository.message(for: [pins, note]) == "Edit Plan.md")
        func shown(_ changes: [Change]) -> [Change]? { GitRepository.Commit(id: "1", date: .now, author: "", subject: "", changes: changes).shown?.changes }
        #expect(shown([pins, note]) == [note])
        #expect(shown([pins, .init(kind: .added, path: ".gitignore")]) == nil)
        // A merge.
        #expect(shown([]) == [])
    }
}
