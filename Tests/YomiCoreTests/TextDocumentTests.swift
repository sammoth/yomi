import XCTest
@testable import YomiCore

final class TextChangeTests: XCTestCase {
    private func check(_ old: String, _ new: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let change = TextChange.between(old, new) else {
            return XCTAssertEqual(old, new, file: file, line: line)
        }
        let result = (old as NSString).replacingCharacters(in: change.range, with: change.replacement)
        XCTAssertEqual(Array(result.utf16), Array(new.utf16), file: file, line: line)
    }

    func testRebuildsTheNewText() {
        let texts = ["", "a", "aa", "aaa", "abc", "abxc", "one\ntwo\n", "one\n\ntwo\n", "👍", "👎", "a👍b", "a👎b", "👍👍", "cafe\u{301}", "café", "\r\n", "\n"]
        for old in texts { for new in texts { check(old, new) } }
    }

    func testSmallestChange() {
        XCTAssertNil(TextChange.between("same", "same"))
        XCTAssertEqual(TextChange.between("one three", "one two three"),
                       TextChange(range: NSRange(location: 5, length: 0), replacement: "wo t"))
        // Both emoji share their first UTF-16 unit; it isn't split.
        XCTAssertEqual(TextChange.between("👍", "👎"), TextChange(range: NSRange(location: 0, length: 2), replacement: "👎"))
    }

    func testSelectionMoves() {
        let insert = TextChange(range: NSRange(location: 5, length: 0), replacement: "abc")
        XCTAssertEqual(insert.map(NSRange(location: 2, length: 0)), NSRange(location: 2, length: 0))
        XCTAssertEqual(insert.map(NSRange(location: 5, length: 0)), NSRange(location: 5, length: 0))
        XCTAssertEqual(insert.map(NSRange(location: 8, length: 2)), NSRange(location: 11, length: 2))
        let delete = TextChange(range: NSRange(location: 5, length: 10), replacement: "")
        XCTAssertEqual(delete.map(NSRange(location: 8, length: 0)), NSRange(location: 5, length: 0))
        XCTAssertEqual(delete.map(NSRange(location: 8, length: 12)), NSRange(location: 5, length: 5))
    }
}

@MainActor
final class TextDocumentTests: XCTestCase {
    private final class Disk {
        var files: [String: String] = [:]
        var writes = 0
        var fails = false
    }

    private final class Editor: TextDocumentObserver {
        var text: String
        var changes = 0
        init(_ document: TextDocument) { text = document.text; document.addObserver(self) }
        func type(_ new: String, in document: TextDocument) {
            text = new
            document.edit(new, from: self)
        }
        func textDocument(_ document: TextDocument, didChange change: TextChange) {
            changes += 1
            text = (text as NSString).replacingCharacters(in: change.range, with: change.replacement)
        }
    }

    private let disk = Disk()
    private lazy var store = DocumentStore { [disk] url in
        TextDocument(url: url, autosaveDelay: 0.02, read: { disk.files[$0.path] }, write: { text, url in
            if disk.fails { throw CocoaError(.fileWriteNoPermission) }
            disk.files[url.path] = text
            disk.writes += 1
        })
    }
    private let url = URL(fileURLWithPath: "/notes/a.md")

    func testEditorsOfOneFileShareItsTextAndSaveOnce() {
        disk.files[url.path] = "one"
        let document = store.document(for: url)
        XCTAssertTrue(document === store.document(for: URL(fileURLWithPath: "/notes/sub/../a.md")))
        let a = Editor(document), b = Editor(document)
        a.type("one two", in: document)
        XCTAssertEqual([a.changes, b.changes], [0, 1])
        XCTAssertEqual(b.text, "one two")
        // Typing in the other editor builds on the first one's edit.
        b.type(b.text + " three", in: document)
        XCTAssertEqual(a.text, "one two three")
        XCTAssertEqual(disk.writes, 0)
        document.flush()
        XCTAssertEqual(disk.files[url.path], "one two three")
        XCTAssertEqual(disk.writes, 1)
        document.flush()
        XCTAssertEqual(disk.writes, 1)
    }

    func testAutosaves() async throws {
        disk.files[url.path] = ""
        let document = store.document(for: url)
        document.edit("typed", from: nil)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(disk.files[url.path], "typed")
        XCTAssertFalse(document.isDirty)
    }

    func testChangesOnDiskReachEveryEditorUnlessThereAreUnsavedEdits() {
        disk.files[url.path] = "one"
        let document = store.document(for: url)
        let a = Editor(document), b = Editor(document)
        disk.files[url.path] = "outside"
        document.fileMayHaveChanged()
        XCTAssertEqual([a.text, b.text], ["outside", "outside"])
        XCTAssertFalse(document.isDirty)
        a.type("mine", in: document)
        disk.files[url.path] = "outside again"
        document.fileMayHaveChanged()
        XCTAssertEqual(document.text, "mine")
        document.flush()
        XCTAssertEqual(disk.files[url.path], "mine")
    }

    func testFailedSaveKeepsTheEditsForLater() {
        disk.files[url.path] = "one"
        let document = store.document(for: url)
        document.edit("two", from: nil)
        disk.fails = true
        document.flush()
        XCTAssertTrue(document.isDirty)
        disk.fails = false
        document.flush()
        XCTAssertEqual(disk.files[url.path], "two")
    }

    func testClosingAnEditorSaves() {
        disk.files[url.path] = "one"
        let document = store.document(for: url)
        let a = Editor(document)
        document.edit("two", from: a)
        document.removeObserver(a)
        XCTAssertEqual(disk.files[url.path], "two")
    }

    func testMovedFilesSaveToTheirNewPlace() {
        disk.files[url.path] = "one"
        disk.files["/notes2/b.md"] = "other"
        let document = store.document(for: url)
        let other = store.document(for: URL(fileURLWithPath: "/notes2/b.md"))
        store.moved(from: URL(fileURLWithPath: "/notes"), to: URL(fileURLWithPath: "/moved"))
        XCTAssertEqual(document.url.path, "/moved/a.md")
        XCTAssertEqual(other.url.path, "/notes2/b.md")
        document.edit("two", from: nil)
        document.flush()
        XCTAssertEqual(disk.files["/moved/a.md"], "two")
        XCTAssertEqual(disk.files[url.path], "one")
        XCTAssertTrue(store.document(for: URL(fileURLWithPath: "/moved/a.md")) === document)
    }

    func testDocumentsGoAwayWithTheirEditors() {
        disk.files[url.path] = "one"
        var document: TextDocument? = store.document(for: url)
        weak let weakDocument = document
        document = nil
        XCTAssertNil(weakDocument)
        XCTAssertTrue(store.openDocuments.isEmpty)
    }
}
