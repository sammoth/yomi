import Foundation
import Testing
@testable import YomiCore

struct CaseRenameTests {
    private struct Refused: Error {}
    private let old = URL(fileURLWithPath: "/n/plan.md"), new = URL(fileURLWithPath: "/n/Plan.md")

    /// The names the file has had, if the moves with these numbers fail.
    private func names(failing: Set<Int>) -> (names: [String], error: Error?) {
        var names = ["plan.md"], count = 0
        do {
            try CaseRename.rename(old, to: new) { from, to in
                count += 1
                #expect(from.lastPathComponent == names.last)
                if failing.contains(count) { throw Refused() }
                names.append(to.lastPathComponent)
            }
            return (names, nil)
        } catch { return (names, error) }
    }

    @Test func goesByWayOfAnotherName() throws {
        let (names, error) = names(failing: [])
        #expect(names.count == 3 && names[1].hasPrefix(".yomi-rename-") && names[2] == "Plan.md")
        #expect(error == nil)
    }

    @Test func hasItsOldNameAgainIfItFails() {
        #expect(names(failing: [1]).names == ["plan.md"])
        let (names, error) = names(failing: [2])
        #expect(names.last == "plan.md" && error is Refused)
    }

    @Test func saysWhereItIsIfThatFailsToo() {
        let (names, error) = names(failing: [2, 3])
        #expect(names.count == 2 && error?.localizedDescription.contains(names[1]) == true)
    }

    @Test func realFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("yomi-case-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("x".utf8).write(to: folder.appendingPathComponent("plan.md"))
        try CaseRename.rename(folder.appendingPathComponent("plan.md"), to: folder.appendingPathComponent("Plan.md"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Plan.md"])
    }
}
