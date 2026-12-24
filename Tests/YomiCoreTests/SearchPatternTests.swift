import Foundation
import Testing
@testable import YomiCore

@Suite struct SearchPatternTests {
    private func found(_ text: String, _ mode: SearchQuery.Mode, in string: String) -> [String] {
        SearchPattern(text, mode: mode).ranges(in: string).map { (string as NSString).substring(with: $0) }
    }

    private func entry(_ path: String, title: String = "Untitled") -> NoteEntry {
        NoteEntry(url: URL(fileURLWithPath: "/notes/" + path), relativePath: path, kind: .markdown, modified: .now, size: 0, title: title, preview: "")
    }

    private func byID(_ texts: [String: String]) -> [String: String] { Dictionary(uniqueKeysWithValues: texts.map { ("/notes/" + $0, $1) }) }
    private func path(_ hit: NoteSearch.Hit) -> String { String(hit.id.dropFirst("/notes/".count)) }

    @Test func regexMatchesLineByLine() {
        #expect(found("^- .*milk$", .regex, in: "- oat milk\n- milk jug\r\n- Milk\nmilk") == ["- oat milk", "- Milk"])
        #expect(found("a\\s+b", .regex, in: "a\nb a  b") == ["a  b"])
        #expect(found("[^x]+", .regex, in: "ab\ncd") == ["ab", "cd"])
        // Spaces are part of it, and empty matches are nothing.
        #expect(found("b c", .regex, in: "ab cd b  c") == ["b c"])
        #expect(found("z*", .regex, in: "azz b") == ["zz"])
        // Emoji take two UTF-16 units.
        #expect(found("\\d+", .regex, in: "🧄 12\n🧄🧄 345") == ["12", "345"])
    }

    @Test func invalidRegexIsAProblemNotAMiss() {
        let pattern = SearchPattern("(a", mode: .regex)
        #expect(pattern.problem == .invalid)
        #expect(!pattern.isEmpty)
        #expect(pattern.ranges(in: "(a").isEmpty)
        #expect(NoteSearch.search(pattern, entries: [entry("(a.md")], texts: [:]).isEmpty)
        #expect(SearchPattern("(a)", mode: .regex).problem == nil)
        #expect(SearchPattern("", mode: .regex).problem == nil)
        #expect(SearchPattern("(a").problem == nil)
    }

    @Test func slowRegexGivesUpOnce() {
        let pattern = SearchPattern("(a|aa)+$", mode: .regex)
        let line = String(repeating: "a", count: 60) + "b"
        let start = Date()
        _ = pattern.ranges(in: Array(repeating: line, count: 50).joined(separator: "\n"))
        #expect(pattern.problem == .tooSlow)
        #expect(Date().timeIntervalSince(start) < 3)
    }

    @Test func fuzzyAllowsTyposInLongerWords() {
        #expect(found("garlc", .fuzzy, in: "Garlic, garlics and gravel") == ["Garlic"])
        #expect(found("lihgthouse", .fuzzy, in: "two lighthouses by the light") == ["lighthouses"])
        #expect(found("harbor", .fuzzy, in: "harbour Harbours harbor arbour") == ["harbour", "Harbours", "harbor"])
        #expect(found("cafes", .fuzzy, in: "CAFÉ") == ["CAFÉ"])
        // As typed, it's found inside words too.
        #expect(found("light", .fuzzy, in: "moonlight") == ["light"])
    }

    @Test func fuzzyLeavesShortWordsNumbersAndPhrasesAlone() {
        #expect(found("sea", .fuzzy, in: "see set seat") == ["sea"])
        #expect(found("2026", .fuzzy, in: "2025 2026") == ["2026"])
        #expect(found("\"low tide\"", .fuzzy, in: "low tides, low side") == ["low tide"])
        #expect(found("tide", .fuzzy, in: "side tides toad") == ["tides"])
    }

    @Test func termsCanEachBeSomethingElse() {
        #expect(SearchTerm.parse("sea ~harbuor /wav.* [0-9]+/ \"low tide\"")
            == [.init("sea"), .init("harbuor", .fuzzy), .init("wav.* [0-9]+", .regex), .init("low tide")])
        #expect(SearchTerm.parse("sea ~harbuor /x/ \"tide\"", fuzzy: true)
            == [.init("sea", .fuzzy), .init("harbuor", .fuzzy), .init("x", .regex), .init("tide")])
        // Quotes take slashes and tildes as they are, and slashes take quotes.
        #expect(SearchTerm.parse("\"/x/\" \"~sea\" \"a /b/ c\"") == [.init("/x/"), .init("~sea"), .init("a /b/ c")])
        #expect(SearchTerm.parse("/\"[a-z]+\"/ a") == [.init("\"[a-z]+\"", .regex), .init("a")])
        #expect(SearchTerm.parse("/a\\/b/") == [.init("a\\/b", .regex)])
        #expect(SearchTerm.parse("~\"low tide\"") == [.init("low tide")])
    }

    @Test func otherSlashesAndTildesAreOrdinary() {
        for text in ["/usr/bin", "~/Notes", "~5", "~", "/", "//", "and/or", "/wav.*", "/wav\\/", "https://a.b/c/"] {
            #expect(SearchTerm.parse(text) == [.init(text)], "\(text)")
        }
        #expect(SearchTerm.parse("a / b / c").allSatisfy { $0.kind == .exact })
        // In regex mode it's all one expression.
        #expect(SearchPattern("/a/ ~b", mode: .regex).terms == [.init("/a/ ~b", .regex)])
    }

    @Test func mixedTermsAllHaveToMatch() {
        #expect(found("~harbuor /\\d+/ sea", .words, in: "Harbour 12, seaside, harbuo") == ["Harbour", "12", "sea", "harbuo"])
        let texts = ["a.md": "harbour 12", "b.md": "harbour", "c.md": "harbuor 7"]
        let entries = ["a.md", "b.md", "c.md"].map { entry($0) }
        #expect(NoteSearch.search(.init("~harbuor /^\\w+ \\d+$/"), entries: entries, texts: byID(texts)).map(path) == ["c.md", "a.md"])
        #expect(SearchPattern("sea /(/").problem == .invalid)
        #expect(SearchPattern("sea \"/(/\"").problem == nil)
        #expect(SearchPattern("\"garlci\"", mode: .fuzzy).ranges(in: "garlic").isEmpty)
    }

    @Test func fuzzyPutsExactMatchesFirst() {
        let texts = ["a.md": "garlick", "b.md": "garlci", "c.md": "garlic"]
        let entries = ["b.md", "a.md", "c.md"].map { entry($0) }
        let hits = NoteSearch.search(.init("garlic", mode: .fuzzy), entries: entries, texts: byID(texts))
        #expect(hits.map(path) == ["a.md", "c.md", "b.md"])
    }

    @Test func aCommonTermLeavesRoomForTheOthers() {
        let text = String(repeating: "the ", count: 50) + "tide the tide"
        func counts(_ query: String, _ limit: Int) -> [Int] {
            let runs = SearchPattern(query).runs(in: text, limit: limit)
            return [runs.count { $0.term == 0 }, runs.count { $0.term == 1 }]
        }
        #expect(counts("the tide", 10) == [8, 2])
        #expect(counts("tide the", 10) == [2, 8])
        #expect(counts("the tide", 100) == [51, 2])
        #expect(SearchPattern("the tide").runs(in: text, limit: 1).count == 1)
        #expect(SearchPattern("gone the").ranges(in: text, limit: 5).count == 5)
    }

    @Test func literalsAreWhatMatched() {
        #expect(SearchPattern("low tide").literals(in: "") == ["low", "tide"])
        #expect(SearchPattern("wav\\w*", mode: .regex).literals(in: "Wave waves wave waving") == ["waving", "waves", "Wave"])
    }

    @Test func oneNoteGivesEveryLineButNotItsName() {
        let text = (0..<500).map { "tide \($0)" }.joined(separator: "\n")
        #expect(NoteSearch.search(.init("tide"), in: entry("a.md"), text: text)?.lines.count == 500)
        #expect(NoteSearch.search(.init("tide"), in: entry("tide.md", title: "Tide"), text: "sea") == nil)
    }

    @Test func markupMatchesShowTheLineAsWritten() {
        let hits = NoteSearch.search(.init("^- \\[x\\]", mode: .regex), entries: [entry("a.md")], texts: byID(["a.md": "One\n- [x] eggs"]))
        #expect(hits.first?.snippet?.contains("eggs") == true)
        #expect(hits.first?.lines == [1])
    }
}
