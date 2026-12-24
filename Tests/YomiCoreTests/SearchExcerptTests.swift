import Foundation
import Testing
@testable import YomiCore

@Suite struct SearchExcerptTests {
    @Test func classifiesMarkdownLines() {
        let lines = ["---", "title: x", "---", "# Head", "- item", "1. one", "> quote", "| a |", "```swift", "let x", "```", "text", "#hashtag"]
        let kinds = SearchExcerpt.classify(lines)
        #expect(kinds == [.frontMatter, .frontMatter, .frontMatter, .heading(level: 1), .listItem, .listItem, .quote, .tableRow,
                          .code(language: "swift"), .code(language: "swift"), .code(language: "swift"), .text, .text])
    }

    @Test func contextSkipsBlanksAndStopsAtHeadings() {
        let text = "# Title\n\nIntro.\n\n## Part\n\nAlpha line.\n\nBeta sidebar.\n\nGamma.\n\n## Next\nDelta."
        let excerpt = SearchExcerpt.make(text: text, matchLines: [8], pattern: .init("sidebar"), markdown: true)
        #expect(excerpt.groups.count == 1)
        let group = excerpt.groups[0]
        #expect(group.lines.map(\.index) == [6, 8, 10])
        #expect(group.lines.map(\.isMatch) == [false, true, false])
        #expect(group.section?.text == "## Part")
    }

    @Test func nearbyMatchesMergeAndDistantOnesSplit() {
        var lines = (0..<30).map { "line \($0)" }
        lines[3] = "hit"; lines[5] = "hit"; lines[20] = "hit"
        let excerpt = SearchExcerpt.make(text: lines.joined(separator: "\n"), matchLines: [3, 5, 20], pattern: .init("hit"), markdown: false)
        #expect(excerpt.groups.map { $0.lines.map(\.index) } == [[2, 3, 4, 5, 6], [19, 20, 21]])
    }

    @Test func headingMatchHasNoContextAbove() {
        let text = "Before.\n## Sidebar\nAfter."
        let excerpt = SearchExcerpt.make(text: text, matchLines: [1], pattern: .init("sidebar"), markdown: true)
        #expect(excerpt.groups.map { $0.lines.map(\.index) } == [[1, 2]])
        #expect(excerpt.groups[0].section == nil)
    }

    @Test func longLinesAreTrimmedAroundTheMatch() {
        let words = (0..<200).map { "word\($0)" }
        var withMatch = words
        withMatch[150] = "needle"
        let excerpt = SearchExcerpt.make(text: withMatch.joined(separator: " "), matchLines: [0], pattern: .init("needle"), markdown: false)
        let line = excerpt.groups[0].lines[0]
        #expect(line.text.contains("needle"))
        #expect(line.trimmedStart && line.trimmedEnd)
        #expect(line.text.count <= 2 * SearchExcerpt.window + 30)
        #expect(!line.text.hasPrefix("ord"))
    }

    @Test func everyMatchInALongLineIsKept() {
        var words = (0..<300).map { "word\($0)" }
        words[20] = "needle"; words[250] = "needle"
        let line = SearchExcerpt.make(text: words.joined(separator: " "), matchLines: [0], pattern: .init("needle"), markdown: false).groups[0].lines[0]
        #expect(line.text.components(separatedBy: "needle").count == 3)
        #expect(line.text.contains(" … "))
    }

    @Test func longContextLinesAreCutToTheirStart() {
        let long = (0..<100).map { "ctx\($0)" }.joined(separator: " ")
        let excerpt = SearchExcerpt.make(text: "\(long)\nneedle", matchLines: [1], pattern: .init("needle"), markdown: false)
        let context = excerpt.groups[0].lines[0]
        #expect(context.text.hasPrefix("ctx0 ctx1"))
        #expect(context.trimmedEnd && !context.trimmedStart)
        #expect(context.text.count <= SearchExcerpt.contextLength + 10)
    }

    @Test func linesWithoutSpacesAreCutToo() {
        let filler = String(repeating: "\u{732B}\u{1F469}\u{200D}\u{1F4BB}\u{304C}", count: 2_000)
        let text = filler + "needle" + filler + "\n" + filler
        let lines = SearchExcerpt.make(text: text, matchLines: [0], pattern: .init("needle"), markdown: false).groups[0].lines
        #expect(lines[0].text.contains("needle") && lines[0].trimmedStart && lines[0].trimmedEnd)
        #expect(lines[1].trimmedEnd && filler.hasPrefix(lines[1].text))
        for line in lines { #expect(line.text.utf16.count < 400 && line.text.utf16.count > 100 && !line.text.contains("\u{FFFD}")) }
        let entry = NoteEntry(url: URL(filePath: "/n/a.md"), relativePath: "a.md", kind: .markdown, modified: .now, size: 0, title: "a", preview: "")
        let snippet = NoteSearch.search(.init("needle"), in: entry, text: text)?.snippet ?? ""
        #expect(snippet.contains("needle") && snippet.hasPrefix("\u{2026}") && snippet.utf16.count < 1_200)
    }
}
