import Foundation
import Testing
@testable import YomiCore

struct NotePlaceTests {
    private let text = """
    ---
    title: x
    # Not this
    ---
    # Plan
    Plant the **leeks** in the long bed, then water them well.

    ```
    # Goals
    ```
    ## Goals & aims
    The cat sat. The cat ran away from the big dog. The cat sat. ^cats

    ## Notes
    One

    ^one
    ## Notes
    猫が庭で寝ている。犬も庭で寝ている。
    """

    private func found(_ fragment: String, isEscaped: Bool = true, isMarkdown: Bool = true) -> String? {
        NotePlace(fragment: fragment, isEscaped: isEscaped)?.range(in: text, isMarkdown: isMarkdown).map { (text as NSString).substring(with: $0) }
    }

    @Test func headings() {
        #expect(found("Plan") == "# Plan")
        #expect(found("goals--aims") == "## Goals & aims")
        #expect(found("Goals%20%26%20aims") == "## Goals & aims")
        #expect(found("Plan#Goals & aims", isEscaped: false) == "## Goals & aims")
        #expect(found("goals-aims") == "## Goals & aims")
        #expect(found("Not this") == nil)
        #expect(found("Goals") == nil)
        #expect(found("Plan", isMarkdown: false) == nil)
        #expect(NotePlace(fragment: "notes", isEscaped: true)?.line(in: text, isMarkdown: true) == 13)
        #expect(NotePlace(fragment: "notes-1", isEscaped: true)?.line(in: text, isMarkdown: true) == 17)
        #expect(NotePlace(fragment: "", isEscaped: true) == nil)
    }

    @Test func headingsWithAHash() {
        let text = "# Notes\n## C# notes\n## C#\n## Chapter\n### Section 2\n"
        func found(_ fragment: String, isEscaped: Bool = false) -> String? {
            NotePlace(fragment: fragment, isEscaped: isEscaped)?.range(in: text, isMarkdown: true).map { (text as NSString).substring(with: $0) }
        }
        #expect(found("C# notes") == "## C# notes")
        #expect(found("C%23%20notes", isEscaped: true) == "## C# notes")
        #expect(found("c-notes", isEscaped: true) == "## C# notes")
        #expect(found("C#") == "## C#")
        #expect(found("Chapter#C# notes") == "## C# notes")
        #expect(found("Chapter#Section 2") == "### Section 2")
        #expect(found("Chapter # Section: 2") == "### Section 2")
        #expect(found("#Notes") == "# Notes")
        #expect(found("Notes#Gone") == nil)
        #expect(found("#") == nil)
    }

    @Test func blocks() {
        #expect(found("^cats")?.hasPrefix("The cat sat.") == true)
        #expect(found("^one") == "One")
        #expect(found("^two") == nil)
    }

    @Test func passages() {
        #expect(found(":~:text=plant%20the%20leeks") == "Plant the **leeks")
        #expect(found(":~:text=the%20long,them") == "the long bed, then water them")
        #expect(found(":~:text=away%20from-,the,dog,-the%20cat") == "the big dog")
        #expect(found("goals:~:text=ran") == "ran")
        #expect(found(":~:text=gone") == nil)
    }

    @Test func marksInsideWords() throws {
        let text = "Here are two `NSString`s from a **b**c *d*. And _x_ more"
        for selected in ["two `NSString`s from", "**b**c *d", "x_ more", text] {
            let range = (text as NSString).range(of: selected)
            let place = try #require(NotePlace(selection: range, in: text, isMarkdown: true))
            let found = try #require(NotePlace(fragment: place.fragment, isEscaped: true)?.range(in: text, isMarkdown: true))
            #expect(NSIntersectionRange(found, range).length > 0 && abs(found.location - range.location) < 3)
        }
    }

    @Test(arguments: ["Plant the **leeks**", "Plant the **leeks** in the long bed, then water them well.", "ran", "The cat sat. ^", "dog. The cat sat.",
                      "犬も庭で寝ている", "庭で寝ている。", "in the long bed, then water them well.\n\n```\n# Goals\n```\n## Goals & aims\nThe cat sat."])
    func madeOnesAreFoundAgain(_ selected: String) throws {
        // The last place with these words, which others can have too.
        let range = (text as NSString).range(of: selected, options: .backwards)
        try #require(range.location != NSNotFound)
        let place = try #require(NotePlace(selection: range, in: text, isMarkdown: true))
        let again = try #require(NotePlace(fragment: place.fragment, isEscaped: true))
        #expect(again == place)
        let result = try #require(again.range(in: text, isMarkdown: true))
        // But for what isn't a word at its ends.
        #expect(result.location >= range.location && NSMaxRange(result) <= NSMaxRange(range))
        #expect(result.length >= range.length - 6)
        #expect(!place.fragment.contains(where: { " ()<>[]|*".contains($0) }))
    }

    /// Rather none than one that goes to another place with the same words.
    @Test func passagesThatAreThereTwice() throws {
        let paragraph = (1...40).map { "word\($0)" }.joined(separator: " ")
        let text = [paragraph, paragraph, paragraph].joined(separator: "\n\n") as NSString
        let first = text.range(of: "word20"), last = text.range(of: "word20", options: .backwards)
        #expect(NotePlace(selection: last, in: text as String, isMarkdown: true) == nil)
        let place = try #require(NotePlace(selection: first, in: text as String, isMarkdown: true))
        #expect(place.range(in: text as String, isMarkdown: true) == first)
    }

    @Test func ofHeadingsAndNothing() {
        let ns = text as NSString
        #expect(NotePlace(selection: ns.range(of: "aims"), in: text, isMarkdown: true) == .heading("Goals & aims"))
        #expect(NotePlace(selection: ns.range(of: "aims"), in: text, isMarkdown: false) != .heading("Goals & aims"))
        // The second heading with that text can't be told by it.
        if case .heading = NotePlace(selection: ns.range(of: "Notes", options: .backwards), in: text, isMarkdown: true) { Issue.record("a heading") }
        #expect(NotePlace(selection: NSRange(location: 0, length: 3), in: "...", isMarkdown: true) == nil)
        #expect(NotePlace(selection: NSRange(location: 0, length: 3), in: "... a", isMarkdown: true) == nil)
    }

    @Test func linksAndQuotes() {
        #expect(MarkdownLink.link("My [new] plan", path: "In box/Plan.md", place: .heading("Goals & aims")) == "[My new plan](In%20box/Plan.md#goals--aims)")
        #expect(MarkdownLink.link("Plan", path: "Plan.md", place: .passage(start: "a-b, c", end: "d", before: nil, after: "e")) == "[Plan](Plan.md#:~:text=a%2Db%2C%20c,d,-e)")
        #expect(MarkdownLink.quote("\nOne\n\nTwo\n", link: "[P](P.md)") == "> One\n>\n> Two\n>\n> \u{2014} [P](P.md)")
    }

    @Test func selectionsBesideHiddenMarkers() {
        func balanced(_ selected: String, _ text: String) -> String {
            (text as NSString).substring(with: MarkdownLink.balanced((text as NSString).range(of: selected), in: text as NSString))
        }
        #expect(balanced("leeks* in", "the *leeks* in") == "*leeks* in")
        #expect(balanced("the **le", "the **leeks** in") == "the **le")
        #expect(balanced("the **leeks", "the **leeks** in") == "the **leeks**")
        #expect(balanced("the *leeks", "the *leeks* in") == "the *leeks*")
        #expect(balanced("leeks", "the *leeks* in") == "leeks")
    }

    @Test func placesToDrop() {
        func inline(_ text: String) -> String { drop(text) { MarkdownLink.inline("L", at: $0, in: $1) } }
        #expect(inline("a |b") == "a L b")
        #expect(inline("a| b") == "a L b")
        #expect(inline("(|)") == "(L)")
        #expect(inline("|") == "L")
        #expect(inline("see [t|x](y) now") == "see [tx](y) L now")
        func block(_ text: String) -> String { drop(text) { MarkdownLink.block("> Q", at: $0, in: $1) } }
        #expect(block("|") == "> Q")
        #expect(block("on|e\ntwo") == "one\n\n> Q\n\ntwo")
        #expect(block("one\n|\ntwo") == "one\n\n> Q\n\ntwo")
        #expect(block("one\n\n|\n\ntwo") == "one\n\n> Q\n\ntwo")
        #expect(block("| a| |\n| b |\nx") == "| a |\n| b |\n\n> Q\n\nx")
        #expect(block("```\nx|\n```\n\ny") == "```\nx\n```\n\n> Q\n\ny")
    }

    /// Drops at the last `|` that isn't part of a table.
    private func drop(_ text: String, _ place: (Int, NSString) -> (index: Int, text: String)) -> String {
        let marked = text.hasPrefix("| ") ? (text as NSString).range(of: "a|").location + 1 : (text as NSString).range(of: "|").location
        let result = NSMutableString(string: text)
        result.deleteCharacters(in: NSRange(location: marked, length: 1))
        let (index, new) = place(marked, result.copy() as! NSString)
        result.insert(new, at: index)
        return result as String
    }
}
