import Foundation
import Testing
@testable import Yomi

/// One at a time: they write and remove the same file.
@Suite(.serialized) struct NeovimSetupTests {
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

    nonisolated static let nvim = ["/opt/homebrew/bin/nvim", "/usr/local/bin/nvim"].first(where: FileManager.default.isExecutableFile(atPath:))

    /// Quitting asks about both kinds of what it can't save.
    @Test(.enabled(if: nvim != nil)) func buffersWithoutANameAreLeft() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("yomi-nvim-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder); NeovimSetup.remove() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: try #require(Self.nvim))
        process.currentDirectoryURL = folder
        process.arguments = ["--clean", "-n", "--headless", "--cmd", "source \(NeovimSetup.write())", "-c", """
            set hidden | call setline(1, ['', 'Buy "milk"']) | enew | call setline(1, 'x') | call setline(1, '') \
            | enew | setlocal buftype=nofile | call setline(1, 'plugin') | edit there.md | call setline(1, 'saved') \
            | edit none/such.md | call setline(1, 'left') | call writefile([YomiLast()], 'left.json')
            """, "-c", "qa!"]
        // It would read a note from there.
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        // Waiting at an error, say.
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { if process.isRunning { process.terminate() } }
        process.waitUntilExit()
        let left = try JSONDecoder().decode(NeovimSession.Left.self, from: Data(contentsOf: folder.appendingPathComponent("left.json")))
        #expect(left.unnamed == ["Buy \"milk\""])
        #expect(left.files.map(\.url.lastPathComponent) == ["such.md"])
        try #expect(String(contentsOf: folder.appendingPathComponent("there.md"), encoding: .utf8) == "saved\n")
    }
}
