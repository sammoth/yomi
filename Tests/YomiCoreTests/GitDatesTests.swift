import Foundation
import Testing
@testable import YomiCore

struct GitDatesTests {
    private let root: URL
    private let dates: GitDates

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("yomi-dates-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        dates = GitDates(root: root)
    }

    @discardableResult
    private func git(_ arguments: String...) throws -> String {
        let result = GitRepository.run(["-c", "user.name=T", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false"] + arguments, in: root)
        guard result.status == 0 else { throw GitRepository.Failure(command: arguments[0], output: result.output) }
        return result.output
    }

    private func write(_ text: String, _ path: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func commit(_ day: Int) throws {
        try git("add", "-A")
        try git("commit", "-q", "-m", "x", "--date=2020-01-\(day < 10 ? "0" : "")\(day)T12:00:00Z")
    }

    /// The day in January 2020 for each file, 0 for its own date (of today).
    private func days(_ reader: GitDates? = nil) -> [String: Int] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let entries = (reader ?? dates).dated(FolderScanner(root: root).scan()).entries
        return Dictionary(uniqueKeysWithValues: entries.map {
            ($0.relativePath, calendar.component(.year, from: $0.modified) == 2020 ? calendar.component(.day, from: $0.modified) : 0)
        })
    }

    /// Reading only what's new gives what reading everything does.
    private func check(_ expected: [String: Int], _ location: SourceLocation = #_sourceLocation) {
        #expect(days() == expected, sourceLocation: location)
        #expect(days(GitDates(root: root)) == expected, sourceLocation: location)
    }

    @Test func commitsAndChanges() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try write("a", "A.md")
        try write("é", "Été/[b] É.md")
        check(["A.md": 0, "Été/[b] É.md": 0])
        try git("init", "-q", "-b", "main")
        check(["A.md": 0, "Été/[b] É.md": 0])
        try commit(1)
        check(["A.md": 1, "Été/[b] É.md": 1])
        try write("a2", "A.md")
        try write("i", "Ignored.md")
        try write("Ignored.md\n", ".gitignore")
        check(["A.md": 0, "Été/[b] É.md": 1, "Ignored.md": 0])
        try commit(3)
        check(["A.md": 3, "Été/[b] É.md": 1, "Ignored.md": 0])
        // Amended: the commit that was read is gone.
        try git("commit", "-q", "--amend", "-m", "y", "--date=2020-01-04T12:00:00Z")
        check(["A.md": 4, "Été/[b] É.md": 1, "Ignored.md": 0])
        try FileManager.default.removeItem(at: root.appendingPathComponent(".git"))
        check(["A.md": 0, "Été/[b] É.md": 0, "Ignored.md": 0])
    }

    @Test func renames() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try git("init", "-q", "-b", "main")
        try write("one", "Old/A.md")
        try write("two", "Old/B.md")
        try commit(1)
        check(["Old/A.md": 1, "Old/B.md": 1])
        try git("mv", "Old", "New")
        try commit(2)
        check(["New/A.md": 1, "New/B.md": 1])
        // The first is renamed again, and another file takes its name.
        try git("mv", "New/A.md", "C.md")
        try commit(2)
        try write("three", "New/A.md")
        try commit(3)
        check(["C.md": 1, "New/A.md": 3, "New/B.md": 1])
        // Gone, then there again.
        try git("rm", "-q", "C.md")
        try commit(4)
        try write("one", "C.md")
        try commit(5)
        check(["C.md": 5, "New/A.md": 3, "New/B.md": 1])
    }

    @Test func mergesAndPackages() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try git("init", "-q", "-b", "main")
        try write("a", "A.md")
        try write("p", "P.rtfd/TXT.rtf")
        try write("q", "P.rtfd/image.txt")
        try commit(1)
        try git("checkout", "-q", "-b", "side")
        try write("b", "B.md")
        try commit(2)
        try git("checkout", "-q", "main")
        try write("p2", "P.rtfd/TXT.rtf")
        try commit(3)
        check(["A.md": 1, "P.rtfd": 3])
        try git("merge", "-q", "--no-edit", "side")
        check(["A.md": 1, "B.md": 2, "P.rtfd": 3])
        try write("q2", "P.rtfd/image.txt")
        check(["A.md": 1, "B.md": 2, "P.rtfd": 0])
    }
}
