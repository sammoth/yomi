import Foundation
import Testing
@testable import YomiCore

@Suite struct NoteJumpTests {
    private func entry(_ path: String, title: String = "") -> NoteEntry {
        let url = URL(fileURLWithPath: "/notes/" + path)
        return NoteEntry(url: url, relativePath: path, kind: NoteKind(url: url), modified: .now, size: 0, title: title, preview: "")
    }

    private func paths(_ query: String, _ entries: [NoteEntry]) -> [String] {
        NoteJump(entries).matches(query).map(\.entry.relativePath)
    }

    @Test func nothingTypedKeepsTheOrder() {
        #expect(paths(" ", [entry("b.md"), entry("a.md")]) == ["b.md", "a.md"])
    }

    @Test func lettersInOrder() {
        let entries = [entry("Groceries.md"), entry("Work/Meeting notes.txt"), entry("Plan.md")]
        #expect(paths("mn", entries) == ["Work/Meeting notes.txt"])
        #expect(paths("nalp", entries) == [])
        #expect(paths("GRO", entries) == ["Groceries.md"])
    }

    @Test func wholeWordsAndNamesComeFirst() {
        let entries = [entry("Explanation.md"), entry("Plan/Other.md"), entry("Plan for the whole year.md"), entry("Plan.md")]
        #expect(paths("plan", entries) == ["Plan.md", "Plan for the whole year.md", "Plan/Other.md", "Explanation.md"])
    }

    @Test func foldersTellNotesApart() {
        let entries = [entry("Projects/Yomi/Plan.md"), entry("Projects/Garden/Plan.md")]
        #expect(paths("plan gar", entries) == ["Projects/Garden/Plan.md"])
        #expect(paths("garden/plan", entries) == ["Projects/Garden/Plan.md"])
        #expect(paths("plan", entries).first == "Projects/Yomi/Plan.md")
    }

    @Test func titlesAndAccents() {
        let entries = [entry("n1.md", title: "Café opening hours"), entry("n2.md", title: "Other")]
        let match = NoteJump(entries).matches("cafe").first
        #expect(match?.entry.relativePath == "n1.md")
        #expect(match?.title == [0, 1, 2, 3])
    }

    @Test func saysWhatMatched() {
        let match = NoteJump([entry("Garden/My plan.md")]).matches("pla gar").first
        #expect(match?.name == [3, 4, 5])
        #expect(match?.folder == [0, 1, 2])
    }
}
