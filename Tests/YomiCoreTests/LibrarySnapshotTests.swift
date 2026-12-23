import Foundation
import Testing
@testable import YomiCore

@Suite struct LibrarySnapshotTests {
    private func folder(_ name: String, _ root: String, _ texts: [String: String]) -> LibrarySnapshot.Folder {
        let root = URL(fileURLWithPath: root, isDirectory: true)
        let entries = texts.keys.sorted().map { path in
            NoteEntry(url: root.appendingPathComponent(path), relativePath: path, kind: .markdown, modified: .now, size: 0, title: path, preview: "")
        }
        return .init(name: name, content: .init(root: root, entries: entries, texts: Dictionary(uniqueKeysWithValues: entries.map { ($0.id, texts[$0.relativePath]!) })))
    }

    @Test func samePathsInTwoFoldersStayApart() {
        let library = LibrarySnapshot([folder("Home", "/a/Home", ["Inbox/Groceries.md": "eggs", "Top.md": "top"]), folder("Work", "/b/Work", ["Inbox/Groceries.md": "staples"])])
        #expect(library.entries.count == 3)
        #expect(Set(library.texts.values) == ["eggs", "staples", "top"])
        #expect(library.entries.map(library.place(of:)) == ["Home/Inbox", "Home", "Work/Inbox"])
        #expect(library.entries.map(\.rootPath) == ["/a/Home", "/a/Home", "/b/Work"])
        let hits = NoteSearch.search(.init("groceries eggs"), entries: library.entries, texts: library.texts)
        #expect(hits.map(\.id) == ["/a/Home/Inbox/Groceries.md"])
    }

    @Test func aFolderAloneIsntNamed() {
        let library = LibrarySnapshot([folder("Home", "/a/Home", ["Inbox/Groceries.md": "eggs"])])
        #expect(library.place(of: library.entries[0]) == "Inbox")
    }

    @Test func oneFolderOfSeveral() {
        let library = LibrarySnapshot([folder("Home", "/a/Home", ["Top.md": "top"]), folder("Work", "/b/Work", ["Top.md": "top", "B.md": "b"])])
        #expect(library.entries(in: "/b/Work").map(\.id) == ["/b/Work/B.md", "/b/Work/Top.md"])
        #expect(library.entries(in: nil).count == 3)
        #expect(library.entries(in: "/c/Gone").isEmpty)
    }

    @Test func colorsAreUnlikeUnlessChosen() {
        #expect(FolderColor.assign(chosen: [nil, nil, nil], before: [nil, nil, nil]) == [.blue, .orange, .green])
        #expect(FolderColor.assign(chosen: [nil, .blue], before: [.blue, nil]) == [.orange, .blue])
        #expect(FolderColor.assign(chosen: [nil, nil], before: [.pink, .pink]) == [.pink, .blue])
        #expect(FolderColor.assign(chosen: [.red, .red], before: [nil, nil]) == [.red, .red])
        let many = [FolderColor?](repeating: nil, count: 10)
        #expect(Set(FolderColor.assign(chosen: many, before: many).prefix(8)).count == 8)
        // White is only for those who choose it.
        #expect(!FolderColor.assign(chosen: many, before: many).contains(.white))
        #expect(FolderColor.assign(chosen: [.white, nil], before: [nil, .white]) == [.white, .blue])
    }

    @Test func namesAreUnlike() {
        func names(_ paths: String...) -> [String] { LibrarySnapshot.names(for: paths.map { URL(fileURLWithPath: $0) }) }
        #expect(names("/a/Home", "/a/Work") == ["Home", "Work"])
        #expect(names("/a/Notes", "/b/notes", "/b/Work") == ["Notes (a)", "notes (b)", "Work"])
        #expect(names("/x/a/Notes", "/y/a/Notes") == ["Notes (a)", "Notes (a) 2"])
    }
}
