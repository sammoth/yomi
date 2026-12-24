import Foundation
import Testing
@testable import Yomi

@Suite struct NeovimSetupTests {
    @Test func itsThereForEachNeovimThatStarts() throws {
        defer { NeovimSetup.remove() }
        let first = try String(contentsOfFile: NeovimSetup.write(), encoding: .utf8)
        #expect(first.contains("function! YomiSave()"))
        // As macOS does after a few days.
        try FileManager.default.removeItem(atPath: NeovimSetup.write())
        let path = NeovimSetup.write()
        try #expect(String(contentsOfFile: path, encoding: .utf8) == first)
        NeovimSetup.remove()
        #expect(!FileManager.default.fileExists(atPath: path))
    }
}
