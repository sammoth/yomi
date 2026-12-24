import Foundation
import Testing
@testable import YomiCore

@Suite struct TextFileTests {
    @Test(arguments: [TextFile.Encoding.utf8, .markedUTF8, .utf16LittleEndian, .utf16BigEndian])
    func comesBackAsItWas(_ encoding: TextFile.Encoding) {
        let data = TextFile.data("# café 👍\r\n", as: encoding)
        let file = TextFile(data)
        #expect(file.text == "# café 👍\r\n" && file.encoding == encoding)
        #expect(TextFile.data(file.text, as: file.encoding) == data)
    }

    @Test func saysWhenItCanOnlyGuess() {
        #expect(TextFile(Data("café".utf8) + [0xFF]).encoding == .unknown)
        #expect(TextFile(Data([0x63, 0x61, 0x66, 0xE9])) .text == "café")
        #expect(TextFile(Data([0xFF, 0xFE, 0x41])).encoding == .unknown)
        #expect(TextFile(Data()).encoding == .utf8)
    }

    @Test func missingIsntUnreadable() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("yomi-text-\(UUID().uuidString).md")
        #expect(TextFile.read(url) == .missing)
        try Data("x".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        #expect(TextFile.read(url) == .unreadable)
    }
}
