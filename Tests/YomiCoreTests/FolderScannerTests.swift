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
}
