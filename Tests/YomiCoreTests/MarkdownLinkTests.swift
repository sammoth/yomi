import Foundation
import Testing
@testable import YomiCore

@Suite struct MarkdownLinkTests {
    private let folder = URL(fileURLWithPath: "/notes/Work", isDirectory: true)

    @Test func imageBesideAndAboveTheNote() {
        #expect(MarkdownLink.image(URL(fileURLWithPath: "/notes/Work/attachments/pic.png"), from: folder) == "![pic](attachments/pic.png)")
        #expect(MarkdownLink.image(URL(fileURLWithPath: "/notes/Art/pic.png"), from: folder) == "![pic](../Art/pic.png)")
    }

    @Test func escapesWhatWouldBreakTheLink() {
        let image = MarkdownLink.image(URL(fileURLWithPath: "/notes/Work/Shot [1] (100%) café.png"), from: folder)
        #expect(image == "![Shot 1 (100%) café](Shot%20[1]%20%28100%25%29%20café.png)")
        let path = String(image.dropFirst("![Shot 1 (100%) café](".count).dropLast())
        #expect(path.removingPercentEncoding == "Shot [1] (100%) café.png")
    }

    @Test func findsTheLinkAroundAnIndex() {
        let text = "One\nSee [[Plan]] or [it](a.md), `x y`." as NSString
        func end(_ part: String, _ offset: Int) -> Int? { MarkdownLink.end(ofSpanAround: text.range(of: part).location + offset, in: text) }
        let plan = NSMaxRange(text.range(of: "[[Plan]]"))
        #expect(end("[[Plan]]", 0) == nil)
        #expect(end("[[Plan]]", 1) == plan)
        #expect(end("[[Plan]]", 7) == plan)
        #expect(end("[[Plan]]", 8) == nil)
        #expect(end("[it]", 2) == NSMaxRange(text.range(of: "(a.md)")))
        #expect(end("`x y`", 2) == NSMaxRange(text.range(of: "`x y`")))
        #expect(MarkdownLink.end(ofSpanAround: text.length, in: text) == nil)
    }

    @Test func namesFitForWikiLinks() {
        #expect(MarkdownLink.linkableName("a [b]|c.pdf") == "a -b--c.pdf")
    }
}
