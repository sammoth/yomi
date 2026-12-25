import AppKit
import os
import PDFKit
import Testing
@testable import YomiCore

@Suite final class FileTextTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("yomi-text-\(UUID().uuidString)").resolvingSymlinksInPath()
    private var kept: URL { root.appendingPathComponent(FileTextReader.folderName) }
    /// What was read, and the last texts that were found.
    private let log = OSAllocatedUnfairLock(initialState: (read: [String](), texts: [String: FileText]()))

    init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
    deinit {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ path: String, _ contents: String) throws {
        try contents.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }

    /// A file's text is what's in it, in capitals; "bad" can't be read.
    private func reader() -> FileTextReader {
        FileTextReader(root: root, read: { [log] data, entry in
            log.withLock { $0.read.append(entry.relativePath) }
            let text = String(decoding: data, as: UTF8.self)
            return text == "bad" ? nil : FileText(text.uppercased())
        }, onChange: { [log] texts in log.withLock { $0.texts = texts } })
    }

    private func update(_ reader: FileTextReader) {
        reader.update(FolderScanner(root: root).scan().entries)
        reader.waitUntilDone()
    }

    private var read: [String] {
        log.withLock { log in defer { log.read = [] }; return log.read.sorted() }
    }
    private var texts: [String: String] {
        log.withLock { Dictionary(uniqueKeysWithValues: $0.texts.map { (URL(fileURLWithPath: $0).lastPathComponent, $1.text) }) }
    }
    private var files: Int { ((try? FileManager.default.contentsOfDirectory(atPath: kept.path)) ?? []).filter { $0.count == 69 }.count }

    @Test func whatWasReadIsKept() throws {
        try write("a.png", "one")
        try write("b.pdf", "two")
        try write("copy.png", "one")
        try write("Note.md", "three")
        try write("bad.png", "bad")
        let first = reader()
        update(first)
        #expect(read.count == 3 && texts == ["a.png": "ONE", "b.pdf": "TWO", "copy.png": "ONE"] && files == 2)
        update(first)
        #expect(read.isEmpty)
        // At the next launch, and under another name.
        try FileManager.default.moveItem(at: root.appendingPathComponent("a.png"), to: root.appendingPathComponent("c.png"))
        let second = reader()
        update(second)
        #expect(read == ["bad.png"] && texts == ["c.png": "ONE", "b.pdf": "TWO", "copy.png": "ONE"])
        #expect(try String(contentsOf: kept.appendingPathComponent(".gitignore"), encoding: .utf8) == "*\n")
    }

    @Test func itGoesWithTheFile() throws {
        try write("a.png", "one")
        try write("b.png", "two")
        let reader = reader()
        update(reader)
        try write("a.png", "changed")
        update(reader)
        #expect(files == 2 && texts == ["a.png": "CHANGED", "b.png": "TWO"])
        try FileManager.default.removeItem(at: root.appendingPathComponent("a.png"))
        update(reader)
        #expect(files == 1 && texts == ["b.png": "TWO"])
        #expect(try !String(contentsOf: kept.appendingPathComponent("files.json"), encoding: .utf8).contains("a.png"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("b.png"))
        update(reader)
        #expect(texts.isEmpty && !FileManager.default.fileExists(atPath: kept.path))
    }

    @Test func otherFilesInTheFolderStay() throws {
        try write("a.png", "one")
        let reader = reader()
        update(reader)
        try write(FileTextReader.folderName + "/mine.json", "{}")
        try FileManager.default.removeItem(at: root.appendingPathComponent("a.png"))
        update(reader)
        #expect(FileManager.default.fileExists(atPath: kept.appendingPathComponent("mine.json").path) && files == 0)
    }

    @Test func withoutWritingItsInMemory() throws {
        try write("a.png", "one")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
        let reader = reader()
        update(reader)
        #expect(texts == ["a.png": "ONE"] && !FileManager.default.fileExists(atPath: kept.path))
        update(reader)
        #expect(read == ["a.png"])
    }

    @Test func gitDoesntSeeIt() throws {
        try write("a.png", "one")
        func git(_ arguments: String...) throws -> String {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", root.path] + arguments
            process.standardOutput = pipe
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: output, as: UTF8.self)
        }
        _ = try git("init", "-q")
        update(reader())
        #expect(files == 1)
        #expect(try git("status", "--porcelain", "-uall") == "?? a.png\n")
    }

    @Test func boxesAreOfTheMatch() throws {
        let text = FileText("leeks and\ngarlic", words: [
            .init(range: NSRange(location: 0, length: 5), box: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.1)),
            .init(range: NSRange(location: 6, length: 3), box: CGRect(x: 0.7, y: 0.1, width: 0.2, height: 0.1)),
            .init(range: NSRange(location: 10, length: 6), box: CGRect(x: 0.1, y: 0.3, width: 0.6, height: 0.1)),
        ])
        let part = text.boxes(for: NSRange(location: 1, length: 2))
        #expect(part.count == 1 && abs(part[0].minX - 0.2) < 1e-9 && abs(part[0].width - 0.2) < 1e-9)
        let line = text.boxes(for: NSRange(location: 0, length: 9))
        #expect(line.count == 1 && abs(line[0].maxX - 0.9) < 1e-9)
        #expect(text.boxes(for: NSRange(location: 6, length: 10)).count == 2)
        #expect(try JSONDecoder().decode(FileText.self, from: JSONEncoder().encode(text)) == text)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(FileText.self, from: Data(#"{"version":0,"text":"a"}"#.utf8)) }
    }

    @Test func pagesHaveTheirLines() {
        let text = FileText("a\nb\nc", pages: [0, 2, 2])
        #expect((0..<3).map { text.page(ofLine: $0) } == [1, 1, 3])
        #expect(FileText("a").page(ofLine: 0) == nil)
        #expect(FileText.lines(of: "one\r\n\ntwo") == [NSRange(location: 0, length: 3), NSRange(location: 5, length: 0), NSRange(location: 6, length: 3)])
    }

    @Test func filesComeAfterNotes() {
        func entry(_ path: String) -> NoteEntry {
            let url = URL(fileURLWithPath: "/notes/" + path)
            return NoteEntry(url: url, relativePath: path, kind: NoteKind(url: url), modified: .now, size: 1, title: url.deletingPathExtension().lastPathComponent, preview: "")
        }
        let entries = ["scan.png", "leeks.png", "garlic.pdf", "a.md"].map(entry)
        let hits = NoteSearch.search(.init("leeks"), entries: entries, texts: ["/notes/a.md": "leeks"],
                                     fileTexts: ["/notes/scan.png": .init("some leeks"), "/notes/leeks.png": .init(""), "/notes/garlic.pdf": .init("x")])
        #expect(hits.map(\.id) == ["/notes/leeks.png", "/notes/a.md", "/notes/scan.png"])
        #expect(hits.last?.snippet == "some leeks")
    }

    // MARK: The real thing

    private func picture(width: Int = 1200, height: Int, lines: [(String, Int)]) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        for (text, top) in lines { (text as NSString).draw(at: NSPoint(x: 60, y: height - top - 34), withAttributes: [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black]) }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    /// On GitHub's virtual Macs, Vision fails for any picture.
    private static let canRecognise = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == nil

    /// Vision waits for work that it has Swift's own threads do. Tests run on
    /// those, one for each core, so with few cores they could all be waiting,
    /// for good: this waits on another thread.
    private func recognised(_ picture: Data) async -> FileText? {
        await withCheckedContinuation { done in
            Thread.detachNewThread { done.resume(returning: FileText.read(picture, kind: .image)) }
        }
    }

    @Test(.enabled(if: Self.canRecognise, "Vision doesn't work on GitHub's Macs")) func wordsInPicturesAreRecognised() async throws {
        let text = try #require(await recognised(picture(height: 800, lines: [("Garlic and leeks", 100), ("from the harbour", 600)])))
        #expect(text.text == "Garlic and leeks\nfrom the harbour")
        let box = try #require(text.boxes(for: (text.text as NSString).range(of: "harbour")).first)
        #expect(box.minX > 0.1 && box.maxX < 0.3 && box.minY > 0.74 && box.maxY < 0.8)
        #expect(FileText.read(Data("nothing".utf8), kind: .image) == nil)
    }

    @Test(.enabled(if: Self.canRecognise, "Vision doesn't work on GitHub's Macs")) func tallPicturesAreReadInPieces() async throws {
        let rows = (0..<200).map { ("Row number \($0 + 1000) of the list", $0 * 60 + 10) }
        let text = try #require(await recognised(picture(height: 12_020, lines: rows)))
        let lines = text.text.components(separatedBy: "\n")
        #expect(lines.count == 200)
        #expect(lines == rows.map(\.0))
        let box = try #require(text.boxes(for: (text.text as NSString).range(of: "1150")).first)
        #expect(abs(box.midY - (150 * 60 + 27) / 12_020) < 0.002)
    }

    @Test(.enabled(if: Self.canRecognise, "Vision doesn't work on GitHub's Macs")) func screensOfTextAreReadInColumns() async throws {
        let rows = (0..<70).map { ("Row \($0 + 1000) " + String(repeating: "of the garlic list ", count: 18), $0 * 40 + 4) }
        let text = try #require(await recognised(picture(width: 5120, height: 2880, lines: rows)))
        // Nothing's missing where the pieces meet, or there twice.
        let count = text.text.components(separatedBy: "garlic").count - 1
        #expect(abs(count - 70 * 18) < 40)
        #expect(!text.boxes(for: (text.text as NSString).range(of: "1060")).isEmpty)
    }

    @Test func pdfsHaveTheirText() throws {
        let data = NSMutableData()
        var frame = CGRect(x: 0, y: 0, width: 400, height: 400)
        let context = try #require(CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &frame, nil))
        for page in [["Garlic soup", "for four"], [], ["Lantern"]] {
            context.beginPDFPage(nil)
            for (i, line) in page.enumerated() {
                context.textPosition = CGPoint(x: 40, y: 300 - i * 40)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: [.font: NSFont(name: "Helvetica", size: 20)!])), context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        let text = try #require(FileText.read(data as Data, kind: .pdf))
        #expect(text == FileText("Garlic soup\nfor four\nLantern", pages: [0, 2, 2]))
        // What the PDF view highlights.
        let page = try #require(PDFDocument(data: data as Data)?.page(at: 0))
        let range = try #require(SearchPattern("four").ranges(in: page.string ?? "").first)
        #expect(page.selection(for: range)?.string == "four")
    }
}
