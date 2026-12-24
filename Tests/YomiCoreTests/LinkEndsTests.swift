import Foundation
import Testing
@testable import YomiCore

struct LinkEndsTests {
    /// As the engine has it: the text without the ends, and the ends.
    private func expected(_ text: String) -> (shown: String, ends: [String?]) {
        let regex = try! NSRegularExpression(pattern: #"!?\[\[([^\|\]\r\n]*)(?:\|([^\]\r\n]+))?\]\]"#)
        let ns = text as NSString
        var shown = "", ends: [String?] = [], cursor = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let end = match.range(at: 2)
            ends.append(end.location == NSNotFound ? nil : ns.substring(with: end))
            let cut = end.location == NSNotFound ? NSMaxRange(match.range) : end.location - 1
            shown += ns.substring(with: NSRange(location: cursor, length: cut - cursor))
            cursor = end.location == NSNotFound ? cut : NSMaxRange(end)
        }
        return (shown + ns.substring(from: cursor), ends)
    }

    @Test func findsThem() {
        let ends = LinkEnds(in: "See [[Plan|Work/Plan.md]], ![[é.png|200]] and [[Trip]].\n[[ $a || $b ]]")
        #expect(ends.ends == ["Work/Plan.md", "200", nil, "| $b "])
        #expect(ends.key == LinkEnds.key(ofShown: "See [[Plan]], ![[é.png]] and [[Trip]].\n[[ $a ]]"))
        #expect(LinkEnds(in: "").ends.isEmpty)
        #expect(LinkEnds(in: "").key == LinkEnds.key(ofShown: ""))
    }

    @Test func sameAsTheEngine() {
        var random = SystemRandomNumberGenerator()
        let pieces = ["[", "[", "[[", "]", "]]", "]]", "|", "|", "!", "a", "é", "👩‍👩‍👧", "\n", "\r\n", " "]
        for _ in 0..<20_000 {
            let text = (0..<Int.random(in: 0...16, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
            let (shown, ends) = expected(text)
            let found = LinkEnds(in: text)
            #expect(found.ends == ends && found.key == LinkEnds.key(ofShown: shown), "\(text.debugDescription)")
        }
    }
}
