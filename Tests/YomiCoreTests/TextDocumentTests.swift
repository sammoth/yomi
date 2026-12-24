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
        var isUnreadable = false
        var encoding = TextFile.Encoding.utf8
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
        TextDocument(url: url, autosaveDelay: 0.02, read: { url in
            if disk.isUnreadable { return .unreadable }
            return disk.files[url.path].map { .text(TextFile(text: $0, encoding: disk.encoding)) } ?? .missing
        }, write: { text, _, url in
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
        XCTAssertEqual(disk.files[url.path], "outside again")
        XCTAssertEqual(document.problem, .changedOnDisk)
    }

    func testTheUserChoosesWhenItAlsoChangedOnDisk() {
        for keepsEdits in [true, false] {
            disk.files[url.path] = "one"
            let document = store.document(for: url)
            document.fileMayHaveChanged()
            document.edit("mine", from: nil)
            // Nothing told the document.
            disk.files[url.path] = "outside"
            document.flush()
            XCTAssertEqual(document.problem, .changedOnDisk)
            document.edit("mine too", from: nil)
            document.flush()
            XCTAssertEqual(disk.files[url.path], "outside")
            if keepsEdits { document.keepEdits() } else { document.takeDisk() }
            XCTAssertEqual(document.text, keepsEdits ? "mine too" : "outside")
            XCTAssertEqual(disk.files[url.path], document.text)
            XCTAssertNil(document.problem)
            XCTAssertFalse(document.isDirty)
        }
    }

    func testUndoneEditsNeedNoChoice() {
        disk.files[url.path] = "one"
        let document = store.document(for: url)
        document.edit("mine", from: nil)
        disk.files[url.path] = "outside"
        document.flush()
        document.edit("one", from: nil)
        document.flush()
        XCTAssertNil(document.problem)
        XCTAssertEqual(document.text, "outside")
    }

    func testChangedBackOnDiskIsNoProblem() {
        disk.files[url.path] = "one"
        let document = store.document(for: url)
        document.edit("mine", from: nil)
        disk.files[url.path] = "outside"
        document.fileMayHaveChanged()
        XCTAssertEqual(document.problem, .changedOnDisk)
        disk.files[url.path] = "one"
        document.fileMayHaveChanged()
        XCTAssertNil(document.problem)
        XCTAssertEqual(disk.files[url.path], "mine")
    }

    func testWhatCantBeReadIsntReplaced() {
        disk.files[url.path] = "one"
        disk.isUnreadable = true
        let document = store.document(for: url)
        XCTAssertEqual(document.problem, .unreadable)
        document.edit("x", from: nil)
        document.flush()
        XCTAssertEqual(disk.writes, 0)
        disk.isUnreadable = false
        document.tryAgain()
        XCTAssertNil(document.problem)
        XCTAssertEqual(document.text, "one")
        // Or not any more, by the time it's saved.
        document.edit("two", from: nil)
        disk.isUnreadable = true
        document.flush()
        XCTAssertEqual(disk.writes, 0)
        XCTAssertTrue(document.isDirty)
        disk.isUnreadable = false
        document.tryAgain()
        XCTAssertEqual(disk.files[url.path], "two")
    }

    func testAnUnknownEncodingIsOnlyEditedWhenAsked() {
        disk.files[url.path] = "caf\u{c3}\u{a9}"
        disk.encoding = .unknown
        let document = store.document(for: url)
        XCTAssertEqual(document.problem, .unknownEncoding)
        document.edit("x", from: nil)
        XCTAssertFalse(document.isDirty)
        document.editAnyway()
        document.fileMayHaveChanged()
        XCTAssertNil(document.problem)
        document.edit("caf\u{e9}", from: nil)
        document.flush()
        XCTAssertEqual(disk.files[url.path], "caf\u{e9}")
    }

    func testUnsavedEditsOutliveTheirEditors() {
        disk.files[url.path] = "one"
        disk.fails = true
        var document: TextDocument? = store.document(for: url)
        weak let weakDocument = document
        document?.edit("two", from: nil)
        document?.flush()
        document = nil
        XCTAssertEqual(store.document(for: url).text, "two")
        disk.fails = false
        store.flushAll()
        XCTAssertEqual(disk.files[url.path], "two")
        XCTAssertNil(weakDocument)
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
        disk.files["/moved/a.md"] = "one"
        store.moved(from: URL(fileURLWithPath: "/notes"), to: URL(fileURLWithPath: "/moved"))
        XCTAssertEqual(document.url.path, "/moved/a.md")
        XCTAssertEqual(other.url.path, "/notes2/b.md")
        document.edit("two", from: nil)
        document.flush()
        XCTAssertEqual(disk.files["/moved/a.md"], "two")
        XCTAssertEqual(disk.files[url.path], "one")
        XCTAssertTrue(store.document(for: URL(fileURLWithPath: "/moved/a.md")) === document)
    }

    func testEditsToADeletedNoteWaitForTheUser() {
        func deleted() -> (TextDocument, Editor) {
            disk.files[url.path] = "one"
            let document = store.document(for: url), editor = Editor(document)
            editor.type("two", in: document)
            disk.files[url.path] = nil
            document.flush()
            XCTAssertEqual(document.problem, .deletedOnDisk)
            XCTAssertNil(disk.files[url.path])
            return (document, editor)
        }
        do {
            let (document, editor) = deleted()
            document.keepEdits()
            XCTAssertEqual(disk.files[url.path], "two")
            XCTAssertNil(document.problem)
            // Deleted again, which is noticed at once.
            editor.type("three", in: document)
            disk.files[url.path] = nil
            document.fileMayHaveChanged()
            XCTAssertEqual(document.problem, .deletedOnDisk)
            // Then it's back: as it was, or not.
            disk.files[url.path] = "two"
            document.fileMayHaveChanged()
            XCTAssertNil(document.problem)
            XCTAssertEqual(disk.files[url.path], "three")
        }
        do {
            let (document, _) = deleted()
            disk.files[url.path] = "other"
            document.fileMayHaveChanged()
            XCTAssertEqual(document.problem, .changedOnDisk)
            document.takeDisk()
        }
        do {
            let (document, editor) = deleted()
            document.takeDisk()
            XCTAssertEqual(editor.text, "one")
            document.flush()
            XCTAssertNil(document.problem)
            XCTAssertFalse(document.isDirty)
            XCTAssertNil(disk.files[url.path])
        }
        do {
            // With the edit undone, it's still to be there again.
            let (document, editor) = deleted()
            editor.type("one", in: document)
            disk.fails = true
            document.keepEdits()
            guard case .unsaved = document.problem else { return XCTFail("\(String(describing: document.problem))") }
            disk.fails = false
            document.tryAgain()
            XCTAssertEqual(disk.files[url.path], "one")
            XCTAssertNil(document.problem)
            XCTAssertFalse(document.isDirty)
        }
        do {
            // Nobody is left to ask.
            let (document, editor) = deleted()
            document.removeObserver(editor)
            XCTAssertEqual(disk.files[url.path], "two")
        }
        // One that was never there is just saved.
        disk.files = [:]
        let new = store.document(for: URL(fileURLWithPath: "/notes/new.md"))
        new.edit("text", from: nil)
        new.flush()
        XCTAssertEqual(disk.files["/notes/new.md"], "text")
        XCTAssertNil(new.problem)
    }

    func testNotesOnAMissingDiskArentTakenForDeleted() {
        var isThere = true
        disk.files[url.path] = "one"
        let document = TextDocument(url: url, read: { [disk] in disk.files[$0.path].map { .text(TextFile(text: $0, encoding: .utf8)) } ?? .missing },
                                    write: { _, _, _ in throw CocoaError(.fileNoSuchFile) }, isReachable: { _ in isThere })
        document.edit("two", from: nil)
        disk.files[url.path] = nil
        isThere = false
        document.flush()
        guard case .unsaved = document.problem else { return XCTFail("\(String(describing: document.problem))") }
        XCTAssertTrue(document.isDirty)
    }

    /// Swift has these two for equal.
    func testAccentsWrittenAnotherWayAreAChange() {
        let (one, two) = ("caf\u{e9}", "cafe\u{301}")
        disk.files[url.path] = one
        let document = store.document(for: url), editor = Editor(document)
        document.edit(two, from: nil)
        XCTAssertTrue(document.isDirty)
        document.flush()
        XCTAssertEqual(disk.files[url.path].map { Array($0.utf8) }, Array(two.utf8))
        disk.files[url.path] = one
        document.fileMayHaveChanged()
        XCTAssertEqual(Array(editor.text.utf8), Array(one.utf8))
        XCTAssertFalse(document.isDirty)
        XCTAssertTrue("".isExactly("") && !"a".isExactly(""))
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
