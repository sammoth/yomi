import Foundation
import Testing
@testable import YomiCore

@Suite struct NoteTextTests {
    @Test func headingIsTitleAndRestIsPreview() {
        let s = NoteText.summarizeMarkdown("# Groceries\n\n- [ ] **Milk**\n- [x] [Eggs](https://x.y)\n", fallbackTitle: "f")
        #expect(s.title == "Groceries")
        #expect(s.preview == "Milk Eggs")
    }

    @Test func frontMatterAndFencesAreSkipped() {
        let text = "---\ntags: [a]\n---\n\n```swift\nlet x = 1\n```\nFirst line\nSecond `code` line\n"
        let s = NoteText.summarizeMarkdown(text, fallbackTitle: "f")
        #expect(s.title == "First line")
        #expect(s.preview == "Second code line")
    }

    @Test func wikiLinksAndImagesAreCleaned() {
        let s = NoteText.summarizeMarkdown("Title\nSee [[Plan|Work/Plan.md]] ![[photo.png|200]] and ![alt](a.png) ==now==", fallbackTitle: "f")
        #expect(s.preview == "See Plan and now")
    }

    @Test func longTitlesAreCut() {
        let long = String(repeating: "word ", count: 1000)
        for summary in [NoteText.summarizeMarkdown("# " + long, fallbackTitle: "x"), NoteText.summarizePlain(long, fallbackTitle: "x"),
                        NoteText.summarizeHTML("<title>\(long)</title>", fallbackTitle: "x")] {
            #expect(summary.title.count == 200 && summary.title.hasPrefix("word word"))
        }
    }

    @Test func emptyNoteFallsBackToFileName() {
        let s = NoteText.summarizeMarkdown("\n\n", fallbackTitle: "Untitled")
        #expect(s.title == "Untitled")
        #expect(s.preview.isEmpty)
    }

    @Test func tablesLoseTheirRules() {
        let s = NoteText.summarizeMarkdown("T\n| a | b |\n|---|:-:|\n| 1 | 2 |", fallbackTitle: "f")
        #expect(s.preview == "a b 1 2")
    }

    @Test func htmlUsesTitleTag() {
        let html = "<html><head><title>Recipe &amp; notes</title><style>p{}</style></head><body><h1>Recipe</h1><p>Mix <b>well</b>.</p></body></html>"
        let s = NoteText.summarizeHTML(html, fallbackTitle: "f")
        #expect(s.title == "Recipe & notes")
        #expect(s.preview == "Recipe Mix well .")
    }

    @Test func scannerSkipsHiddenAndCachesUnchangedFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("yomi-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Work/.hidden"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try "# Plan\nDo things".write(to: root.appendingPathComponent("Work/Plan.md"), atomically: true, encoding: .utf8)
        try "secret".write(to: root.appendingPathComponent("Work/.hidden/x.md"), atomically: true, encoding: .utf8)
        try "x".write(to: root.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
        try "plain".write(to: root.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)

        let scanner = FolderScanner(root: root)
        let first = scanner.scan()
        #expect(Set(first.entries.map(\.relativePath)) == ["Work/Plan.md", "a.txt"])
        #expect(first.folders == ["Work"])
        #expect(first.entries.first { $0.relativePath == "Work/Plan.md" }?.title == "Plan")
        #expect(first.texts[first.entries.first { $0.relativePath == "Work/Plan.md" }!.id] == "# Plan\nDo things")

        try "# Plan v2\nMore".write(to: root.appendingPathComponent("Work/Plan.md"), atomically: true, encoding: .utf8)
        let second = scanner.scan()
        #expect(second.entries.first { $0.relativePath == "Work/Plan.md" }?.title == "Plan v2")
    }

    @Test func diagrams() {
        let text = "flowchart TD\n  a[\"New idea\"] -->|yes| b[Plan]\n%% graph:positions {\"a\":{\"x\":1}}\n  b --> c"
        let shown = NoteText.diagramWithoutLayout(text)
        #expect(!shown.contains("positions"))
        // Lines keep their numbers.
        #expect(shown.components(separatedBy: "\n").count == 4)
        let summary = NoteText.summarizeDiagram(shown, fallbackTitle: "Flow")
        #expect(summary.title == "Flow")
        #expect(summary.preview == "New idea yes Plan")
        #expect(NoteKind(url: URL(fileURLWithPath: "/a/Flow.MMD")) == .diagram)
    }
}
