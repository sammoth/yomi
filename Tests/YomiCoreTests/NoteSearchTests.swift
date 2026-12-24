import Foundation
import Testing
@testable import YomiCore

@Suite struct NoteSearchTests {
    func entry(_ path: String, title: String) -> NoteEntry {
        NoteEntry(url: URL(fileURLWithPath: "/notes/" + path), relativePath: path, kind: NoteKind(url: URL(fileURLWithPath: path)),
                  modified: .now, size: 0, title: title, preview: "")
    }

    private func byID(_ texts: [String: String]) -> [String: String] { Dictionary(uniqueKeysWithValues: texts.map { ("/notes/" + $0, $1) }) }
    private func path(_ hit: NoteSearch.Hit) -> String { String(hit.id.dropFirst("/notes/".count)) }

    @Test func termsSplitOnSpacesAndKeepQuotes() {
        #expect(SearchTerm.parse("  sea  lighthouse ").map(\.text) == ["sea", "lighthouse"])
        #expect(SearchTerm.parse("\"low tide\" causeway").map(\.text) == ["low tide", "causeway"])
        #expect(SearchTerm.parse("\"unterminated quote").map(\.text) == ["unterminated quote"])
        #expect(SearchTerm.parse("").isEmpty)
        #expect(SearchTerm.parse("\"\" \" \"").isEmpty)
    }

    @Test func allLinesAreFoundWhenAskedFor() throws {
        let texts = byID(["a.md": String(repeating: "word\n", count: 11_000)])
        func lines(_ most: Int) throws -> Int {
            try #require(NoteSearch.search(.init("word"), entries: [entry("a.md", title: "A")], texts: texts, maxLinesPerFile: most).first).lines.count
        }
        #expect(try lines(10) == 10 && lines(.max) == 11_000)
    }

    @Test func everyTermMustMatchIgnoringCaseAndAccents() {
        let entries = [entry("a.md", title: "A"), entry("b.md", title: "B")]
        let texts = ["a.md": "Coffee at the CAFÉ by the Lighthouse", "b.md": "A lighthouse, no coffee shop"]
        #expect(NoteSearch.search(.init("cafe"), entries: entries, texts: byID(texts)).map(path) == ["a.md"])
        #expect(NoteSearch.search(.init("LIGHTHOUSE"), entries: entries, texts: byID(texts)).map(path) == ["a.md", "b.md"])
        #expect(NoteSearch.search(.init("lighthouse café"), entries: entries, texts: byID(texts)).map(path) == ["a.md"])
        #expect(NoteSearch.search(.init("lighthouse missing"), entries: entries, texts: byID(texts)).isEmpty)
    }

    @Test func fileNamesMatchEvenWithoutText() {
        let entries = [entry("Reference/harbour.jpg", title: "harbour")]
        #expect(NoteSearch.search(.init("harbour"), entries: entries, texts: [:]).count == 1)
    }

    @Test func linesAndSnippetSkipTheTitle() {
        let text = "# Lighthouse keepers\n\nNotes.\nThe last generation of lighthouse keepers worked in rotations.\nNothing here."
        let hit = NoteSearch.search(.init("lighthouse"), entries: [entry("k.md", title: "Lighthouse keepers")], texts: byID(["k.md": text]))[0]
        #expect(hit.lines == [0, 3])
        #expect(hit.matchCount == 2)
        #expect(hit.snippet == "The last generation of lighthouse keepers worked in rotations.")
    }

    @Test func longSnippetsStartNearTheMatch() {
        let line = String(repeating: "filler words here ", count: 10) + "the lighthouse at the end"
        let hit = NoteSearch.search(.init("lighthouse"), entries: [entry("x.md", title: "X")], texts: byID(["x.md": "X\n" + line]))[0]
        #expect(hit.snippet!.hasPrefix("…"))
        #expect(hit.snippet!.contains("the lighthouse at the end"))
        #expect(hit.snippet!.count < 70)
    }

    @Test func notesWithAllTermsOnOneLineComeFirst() {
        let entries = [entry("apart.md", title: "Apart"), entry("line.md", title: "Line"), entry("Fence/garlic.md", title: "Beds"), entry("also apart.md", title: "Also")]
        let texts = ["apart.md": "garlic\nfence", "line.md": "garlic\nA fence\nThe fence by the garlic", "also apart.md": "fence\n\ngarlic"]
        let hits = NoteSearch.search(.init("garlic fence"), entries: entries, texts: byID(texts))
        #expect(hits.map(path) == ["line.md", "Fence/garlic.md", "apart.md", "also apart.md"])
        // The line shown is the one with both.
        #expect(hits[0].snippet == "The fence by the garlic")
        #expect(hits[2].snippet == "garlic")
        #expect(NoteSearch.search(.init("garlic"), entries: entries, texts: byID(texts)).map(path) == entries.map(\.relativePath))
    }

    @Test func typosComeAfterExactMatchesEvenOnOneLine() {
        let entries = [entry("typo.md", title: "T"), entry("exact.md", title: "E")]
        let texts = ["typo.md": "garlci fence", "exact.md": "garlic\nfence"]
        #expect(NoteSearch.search(.init("garlic fence", mode: .fuzzy), entries: entries, texts: byID(texts)).map(path) == ["exact.md", "typo.md"])
    }

    @Test func rangesMergeOverlapsAndSort() {
        let runs = SearchPattern("sea seaside side").runs(in: "the seaside sea side")
        #expect(runs.map(\.range) == [NSRange(location: 4, length: 7), NSRange(location: 12, length: 3), NSRange(location: 16, length: 4)])
        #expect(runs.map(\.term) == [1, 0, 2])
        // The second has what's left.
        let overlapping = SearchPattern("abc cde").runs(in: "abcde")
        #expect(overlapping.map(\.range) == [NSRange(location: 0, length: 3), NSRange(location: 3, length: 2)])
        #expect(overlapping.map(\.term) == [0, 1])
        let ranges = SearchPattern("sea seaside").ranges(in: "the seaside sea")
        #expect(ranges == [NSRange(location: 4, length: 7), NSRange(location: 12, length: 3)])
    }
}
