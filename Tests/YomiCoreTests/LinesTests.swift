import Foundation
import Testing
@testable import YomiCore

@Suite struct LinesTests {
    private let odd = "one\u{2028}still one\r\ntwo\u{85}\r two\n\nfour"

    @Test func endOnlyAtLineFeeds() {
        #expect(Lines.of(odd) == ["one\u{2028}still one", "two\u{85}\r two", "", "four"])
        #expect(Lines.of("a\n") == ["a", ""])
        #expect(Lines.of("") == [""])
        #expect(Lines.of("a\r") == ["a\r"])
        for text in [odd, "", "a\n", "\r\n\r\n", "\n", "a\r", "\u{1F600}\r\n\u{E9}"] {
            let ns = text as NSString
            #expect(Lines.ranges(in: ns).map(ns.substring(with:)) == Lines.of(text))
        }
    }

    @Test func numbersAndPlacesAgree() {
        let text = odd as NSString
        for (i, range) in Lines.ranges(in: text).enumerated() {
            #expect(Lines.start(of: i, in: text) == range.location)
            for index in range.location...range.upperBound {
                #expect(Lines.number(at: index, in: text) == i)
                #expect(Lines.range(at: index, in: text) == range)
            }
        }
        #expect(Lines.start(of: 9, in: text) == text.length)
    }

    @Test func searchNumbersThemTheSame() {
        let text = "a\u{2028}b\u{2028}c\nAnother line.\nThe budget."
        let entry = NoteEntry(url: URL(filePath: "/n/a.md"), relativePath: "a.md", kind: .markdown, modified: .now, size: 0, title: "a", preview: "")
        let lines = NoteSearch.search(.init("budget"), in: entry, text: text)?.lines
        #expect(lines == [2])
        #expect(SearchExcerpt.make(text: text, matchLines: lines ?? [], pattern: .init("budget"), markdown: true).groups.last?.lines.last?.text == "The budget.")
    }

    private func isCode(_ text: String) -> [Bool] {
        SearchExcerpt.classify(text.components(separatedBy: "\n")).map { if case .code = $0 { true } else { false } }
    }

    @Test func fencesEndWhereTheyShould() {
        #expect(isCode("```\r\nx\r\n```\r\nafter") == [true, true, true, false])
        #expect(isCode("```npm install```\nafter") == [false, false])
        #expect(isCode("````\n```\n````\nafter") == [true, true, true, false])
        #expect(isCode("~~~ a`b\n```\n~~~~\nafter") == [true, true, true, false])
    }

    @Test func frontMatterHasToEnd() {
        #expect(SearchExcerpt.classify(["---", "text", "# Head"]) == [.text, .text, .heading(level: 1)])
        #expect(SearchExcerpt.classify(["---\r", "a: b\r", "---\r", "text"]) == [.frontMatter, .frontMatter, .frontMatter, .text])
        #expect(NotePlace.heading("Head").line(in: "---\r\na: b\r\n---\r\n```\r\n# Not\r\n```\r\n# Head\r\n", isMarkdown: true) == 6)
    }

    @Test func titlesSkipCodeWithFencesInIt() {
        let summary = NoteText.summarizeMarkdown("````\n```\ncode\n````\n```one``` line\nTwo", fallbackTitle: "x")
        #expect(summary.title.contains("line") && summary.preview == "Two")
    }
}
