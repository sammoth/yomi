import Foundation
import Testing
@testable import YomiCore

@Suite struct FolderScannerTests {
    private func inFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("yomi-scan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    @Test func noticesWhatsWrittenInAPackage() throws {
        try inFolder { folder in
            let package = folder.appendingPathComponent("a.rtfd"), text = package.appendingPathComponent("TXT.rtf")
            try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
            try Data("{\\rtf1\\ansi one}".utf8).write(to: text)
            let past = Date(timeIntervalSinceNow: -1000)
            for url in [text, package] { try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: url.path) }
            let scanner = FolderScanner(root: folder)
            #expect(scanner.scan().texts.values.map { $0 } == ["one"])
            // In place, and as long as it was.
            try Data("{\\rtf1\\ansi two}".utf8).write(to: text)
            let after = scanner.scan()
            #expect(after.texts.values.map { $0 } == ["two"])
            #expect(try #require(after.entries.first).modified > past.addingTimeInterval(500))
        }
    }

    @Test func linksAddNothingTwice() throws {
        try inFolder { folder in
            func url(_ path: String) -> URL { folder.appendingPathComponent(path) }
            func link(_ path: String, to target: String) throws { try FileManager.default.createSymbolicLink(at: url(path), withDestinationURL: url(target)) }
            for path in ["Sub", ".hidden"] { try FileManager.default.createDirectory(at: url(path), withIntermediateDirectories: true) }
            for path in ["Sub/z.md", ".hidden/x.md"] { try "text".write(to: url(path), atomically: true, encoding: .utf8) }
            // Before and after what they go to.
            for path in ["a.md", "Sub/zz.md"] { try link(path, to: "Sub/z.md") }
            try link("Folder", to: "Sub")
            try link("gone.md", to: "nothing.md")
            // Listed nowhere else.
            try link("x.md", to: ".hidden/x.md")
            let scanner = FolderScanner(root: folder)
            for _ in 0..<2 {
                let found = scanner.scan()
                #expect(found.entries.map(\.relativePath).sorted() == [".hidden/x.md", "Sub/z.md"])
                #expect(found.folders == ["Sub"])
            }
        }
    }
}
