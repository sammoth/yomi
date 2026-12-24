import AppKit
import Testing
import YomiCore
@testable import Yomi

@MainActor
@Suite struct StorageDocumentTests {
    /// Runs `body` with a note called `name` that has "One" in it.
    private func withNote(_ name: String, _ body: (StorageDocument, URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("yomi-storage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(name)
        try write("One", to: url)
        try body(StorageDocument(url: url, workspace: Workspace()), url)
    }

    private func write(_ text: String, to url: URL) throws {
        let rich = NSAttributedString(string: text), all = NSRange(location: 0, length: rich.length)
        switch url.pathExtension {
        case "rtfd":
            try rich.fileWrapper(from: all, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
                .write(to: url, options: .atomic, originalContentsURL: nil)
        case "rtf": try rich.data(from: all, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]).write(to: url, options: .atomic)
        default: try text.write(to: url, atomically: true, encoding: .utf8)
        }
        // Dates can be too coarse to tell two writes in a row apart.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -100)], ofItemAtPath: url.path)
    }

    private func onDisk(_ url: URL) throws -> String {
        url.pathExtension == "txt" ? try String(contentsOf: url, encoding: .utf8) : try NSAttributedString(url: url, options: [:], documentAttributes: nil).string
    }

    private func type(_ text: String, in document: StorageDocument) {
        document.undoManager.registerUndo(withTarget: document.storage) { _ in }
        document.storage.append(NSAttributedString(string: text))
        document.edited(in: nil)
    }

    /// The folder's watcher reports a change, a moment later. In the app, `URL`
    /// has then forgotten the date it read before, as a new one has.
    private func reported(_ document: StorageDocument) {
        document.move(to: URL(fileURLWithPath: document.url.path))
        document.fileMayHaveChanged()
    }

    /// That's so for Yomi's own saves too.
    @Test(arguments: ["a.rtf", "a.rtfd", "a.txt"])
    func itsOwnSaveIsNoChange(_ name: String) throws {
        try withNote(name) { document, url in
            for (typed, expected) in [(" two", "One two"), (" three", "One two three")] {
                type(typed, in: document)
                document.flush()
                reported(document)
                #expect(document.problem == nil && !document.isDirty)
                #expect(document.undoManager.canUndo)
                try #expect(onDisk(url) == expected)
            }
            // Reported only once there's more.
            type(" four", in: document)
            document.flush()
            type(" five", in: document)
            reported(document)
            #expect(document.problem == nil && document.isDirty)
            document.flush()
            try #expect(onDisk(url) == "One two three four five")
        }
    }

    @Test(arguments: ["a.rtf", "a.rtfd", "a.txt"])
    func changesByOtherAppsShowUnlessThereAreEdits(_ name: String) throws {
        try withNote(name) { document, url in
            try? FileManager.default.removeItem(at: url)
            try write("Other", to: url)
            document.fileMayHaveChanged()
            #expect(document.storage.string == "Other")
            type(" mine", in: document)
            try? FileManager.default.removeItem(at: url)
            try write("Theirs", to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -50)], ofItemAtPath: url.path)
            document.fileMayHaveChanged()
            #expect(document.problem == .changedOnDisk)
            document.flush()
            try #expect(onDisk(url) == "Theirs")
            document.keepEdits()
            #expect(document.problem == nil)
            try #expect(onDisk(url) == "Other mine")
        }
    }

    @Test(arguments: ["a.rtf", "a.rtfd", "a.txt"])
    func editsToADeletedNoteWaitForTheUser(_ name: String) throws {
        try withNote(name) { document, url in
            type(" two", in: document)
            try FileManager.default.removeItem(at: url)
            document.flush()
            #expect(document.problem == .deletedOnDisk && !FileManager.default.fileExists(atPath: url.path))
            document.keepEdits()
            #expect(document.problem == nil && !document.isDirty)
            try #expect(onDisk(url) == "One two")
            type(" three", in: document)
            try FileManager.default.removeItem(at: url)
            document.fileMayHaveChanged()
            #expect(document.problem == .deletedOnDisk)
            document.takeDisk()
            document.flush()
            #expect(document.problem == nil && !document.isDirty && !FileManager.default.fileExists(atPath: url.path))
        }
    }

    /// Only what's in the package is written, as a terminal's editor does, and
    /// the package keeps its date.
    @Test func changesInAPackageShow() throws {
        try withNote("a.rtfd") { document, url in
            func write(_ text: String, secondsAgo: Double) throws {
                let date = try #require(FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
                let file = url.appendingPathComponent("TXT.rtf")
                try Data("{\\rtf1\\ansi \(text)}".utf8).write(to: file)
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -secondsAgo)], ofItemAtPath: file.path)
                try #expect(FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date == date)
            }
            try write("Theirs", secondsAgo: -20)
            document.fileMayHaveChanged()
            #expect(document.storage.string == "Theirs")
            type(" mine", in: document)
            try write("Again", secondsAgo: -40)
            document.flush()
            #expect(document.problem == .changedOnDisk)
        }
    }

    /// A name of another format takes a document that reads and saves it so.
    @Test func anotherFormatIsAnotherDocument() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("yomi-storage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let workspace = Workspace()
        func renamed(_ old: String, _ new: String) throws -> (same: Bool, document: StorageDocument) {
            let (from, to) = (folder.appendingPathComponent(old), folder.appendingPathComponent(new))
            try write("One", to: from)
            let document = workspace.storageDocuments.document(for: from)
            try FileManager.default.moveItem(at: from, to: to)
            workspace.storageDocuments.moved(from: from, to: to)
            let after = workspace.storageDocuments.document(for: to)
            return (after === document, after)
        }
        #expect(try renamed("a.rtf", "b.rtf").same)
        #expect(try renamed("a.txt", "b.text").same)
        let word = try renamed("a.rtf", "b.docx")
        #expect(!word.same && !word.document.isEditable)
        let (same, plain) = try renamed("a.rtf", "b.txt")
        #expect(!same && plain.isEditable && plain.storage.string.hasPrefix("{\\rtf"))
        type(" more", in: plain)
        plain.flush()
        try #expect(onDisk(plain.url) == plain.storage.string)
    }
}
