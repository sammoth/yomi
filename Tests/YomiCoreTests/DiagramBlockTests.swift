import Foundation
import Testing
@testable import YomiCore

@Suite struct DiagramBlockTests {
    static func block(_ code: String) -> String { "```mermaid\n\(code)\n```" }
    static let plan = "flowchart TD\n  idea[New idea] --> check{Worth it}\n  check --> build[Build]"
    static let trip = "flowchart LR\n  pack[Pack] --> train[Train]\n  train --> hotel[Hotel]"
    let note = "# Plan\n\n\(block(plan))\n\nSome words.\n\n\(block(trip))\n\nThe end.\n"

    private func tracker(_ note: String, _ index: Int) throws -> DiagramBlockTracker { try #require(DiagramBlockTracker(note: note, index: index)) }

    @Test func finding() {
        #expect(DiagramBlock.all(in: note).map { $0.text(in: note) } == [Self.plan + "\n", Self.trip + "\n"])
        #expect(DiagramBlock.all(in: "```swift\nlet a\n```\n```Mermaid title\nx\n```  \n```mermaid\nopen").count == 1)
        // One shown in a longer fence is an example, not a diagram.
        #expect(DiagramBlock.all(in: "````md\n```mermaid\nx\n```\n````\n").isEmpty)
        let windows = "```mermaid\r\npie\r\n```\r\n"
        #expect(DiagramBlock.all(in: windows).map { $0.text(in: windows) } == ["pie\r\n"])
        let empty = "```mermaid\n```"
        #expect(DiagramBlock.all(in: empty).map { $0.text(in: empty) } == [""])
    }

    @Test func editsAround() throws {
        var second = try tracker(note, 1)
        second.noteChanged(to: "Intro 👩‍👩‍👧\n" + note)
        #expect(second.code == Self.trip + "\n")
        second.noteChanged(to: note + "more")
        #expect(second.index == 1)
        // Inside it.
        second.noteChanged(to: note.replacingOccurrences(of: "[Hotel]", with: "[Tent]"))
        #expect(second.code.contains("[Tent]"))
        // Another above it.
        second.noteChanged(to: Self.block("pie") + "\n" + note.replacingOccurrences(of: "[Hotel]", with: "[Tent]"))
        #expect(second.index == 2 && second.code.contains("[Tent]"))
    }

    @Test func cutAndPasted() throws {
        var first = try tracker(note, 0)
        let without = note.replacingOccurrences(of: Self.block(Self.plan), with: "")
        first.noteChanged(to: without)
        // Not the other one.
        #expect(first.block == nil && first.code == Self.plan + "\n")
        let written = first.replaceCode(with: "pie")
        #expect(written == nil)
        first.noteChanged(to: without + Self.block(Self.plan))
        #expect(first.index == 1 && first.block != nil)
    }

    @Test func fenceBeingTyped() throws {
        var second = try tracker(note, 1)
        // Until it's closed, everything after it is in it.
        second.noteChanged(to: "```\n" + note)
        second.noteChanged(to: "```\n```\n" + note)
        #expect(second.index == 1 && second.code == Self.trip + "\n")
    }

    @Test func rewritten() throws {
        var first = try tracker(note, 0)
        let changed = "Other words\n\n\(Self.block(Self.trip))\n\n\(Self.block(Self.plan + "\n  build --> ship[Ship]"))\n"
        first.noteChanged(to: changed)
        #expect(first.index == 1 && first.code.contains("Ship"))
        // Nothing like it.
        first.noteChanged(to: "Words\n\n\(Self.block("flowchart TD\n  x --> y"))\n")
        #expect(first.block == nil)
    }

    @Test func copies() throws {
        let twice = "a\n\(Self.block(Self.plan))\nb\n\(Self.block(Self.plan))\nc\n"
        var second = try tracker(twice, 1)
        let changed = second.replaceCode(with: Self.trip)
        #expect(changed == "a\n\(Self.block(Self.plan))\nb\n\(Self.block(Self.trip))\nc\n")
        let broken = second.replaceCode(with: "a\n```\nb")
        #expect(broken == nil)
        #expect(second.code == Self.trip + "\n")
        // Without it, the other isn't it, though it's the same.
        var first = try tracker(twice, 0)
        first.noteChanged(to: "a\nb\n\(Self.block(Self.plan))\nc\n")
        #expect(first.block == nil)
    }

    @Test func laterSession() throws {
        let arranged = Self.plan + "\n%% graph:positions {\"idea\":{\"x\":1}}"
        let fingerprint = try tracker(Self.block(arranged), 0).fingerprint
        // Moving boxes doesn't count, and nor does another place in the note.
        #expect(DiagramBlockTracker(note: note, fingerprint: fingerprint, index: 7)?.index == 0)
        let twice = Self.block(Self.plan) + "\n" + Self.block(Self.plan) + "\n"
        #expect(DiagramBlockTracker(note: twice, fingerprint: fingerprint, index: 1)?.index == 1)
        #expect(DiagramBlockTracker(note: twice, fingerprint: fingerprint, index: 7) == nil)
        #expect(DiagramBlockTracker(note: "nothing", fingerprint: fingerprint, index: 0) == nil)
    }

    /// Random edits, with each block told apart by a name of its own: it's
    /// always that one, or none, and what's written goes to it alone.
    @Test(arguments: 0..<100) func neverTheWrongOne(seed: Int) throws {
        var random = SplitMix(state: UInt64(seed) &* 7919 &+ 1)
        // Alike, but for their names.
        func code(_ i: Int) -> String { "flowchart TD\n  own\(i)[Start] --> a[Check]\n  a --> b[Done]\n  b --> own\(i)" }
        var note = "Top\n\n" + (0..<4).map { "Words \($0)\n\n\(Self.block(code($0)))\n\n" }.joined() + "End\n"
        let mine = Int.random(in: 0..<4, using: &random)
        var tracker = try tracker(note, mine)
        var writes = 0
        for step in 0..<60 {
            let blocks = DiagramBlock.all(in: note)
            let ns = note as NSString
            switch Int.random(in: 0..<7, using: &random) {
            case 0, 1:
                // Typing between the blocks.
                let at = blocks.randomElement(using: &random)?.range.location ?? 0
                note = ns.replacingCharacters(in: NSRange(location: at, length: 0), with: ["x\n", "```\n", "é\n\n"].randomElement(using: &random)!)
            case 2:
                // Deleting one.
                if let block = blocks.randomElement(using: &random), blocks.count > 1 { note = ns.replacingCharacters(in: block.range, with: "") }
            case 3:
                // Moving one to the end.
                if let block = blocks.randomElement(using: &random) {
                    let text = ns.substring(with: block.range)
                    note = ns.replacingCharacters(in: block.range, with: "") + "\n" + text + "\n"
                }
            case 4:
                // A line in one.
                if let block = blocks.randomElement(using: &random) {
                    note = ns.replacingCharacters(in: NSRange(location: block.code.upperBound, length: 0), with: "  b --> n\(step)\n")
                }
            case 5:
                // Any stretch of it.
                let start = Int.random(in: 0...ns.length, using: &random)
                note = ns.replacingCharacters(in: NSRange(location: start, length: min(Int.random(in: 0..<30, using: &random), ns.length - start)), with: "")
            default:
                if tracker.block != nil, let changed = tracker.replaceCode(with: tracker.code + "  b --> w\(step)\n") {
                    let before = DiagramBlock.all(in: note).map { $0.text(in: note) }, after = DiagramBlock.all(in: changed).map { $0.text(in: changed) }
                    #expect(before.count == after.count && zip(before, after).filter { $0 != $1 }.count == 1)
                    note = changed
                    writes += 1
                }
            }
            tracker.noteChanged(to: note)
            if let block = tracker.block {
                #expect(DiagramBlock.all(in: note).contains(block))
                let others = (0..<4).filter { $0 != mine && tracker.code.contains("own\($0)[") }
                #expect(others.isEmpty || tracker.code.contains("own\(mine)"), "seed \(seed), step \(step)")
            }
        }
    }

    /// Ordinary edits: it's never lost.
    @Test(arguments: 0..<100) func neverLost(seed: Int) throws {
        var random = SplitMix(state: UInt64(seed) &* 104_729 &+ 3)
        func code(_ i: Int) -> String { "flowchart TD\n  own\(i)[Start] --> a[Check]\n  a --> b[Done]\n  b --> own\(i)" }
        var note = "Top\n\n" + (0..<4).map { "Words \($0)\n\n\(Self.block(code($0)))\n\n" }.joined() + "End\n"
        let mine = Int.random(in: 0..<4, using: &random)
        var tracker = try tracker(note, mine)
        for step in 0..<60 {
            let blocks = DiagramBlock.all(in: note)
            let ns = note as NSString
            let block = try #require(blocks.randomElement(using: &random))
            switch Int.random(in: 0..<5, using: &random) {
            case 0:
                note = ns.replacingCharacters(in: NSRange(location: block.range.location, length: 0), with: ["x\n", "é\n\n", "```js\nlet a\n```\n"].randomElement(using: &random)!)
            case 1:
                if blocks.count > 2, block != tracker.block { note = ns.replacingCharacters(in: block.range, with: "") }
            case 2:
                note = ns.replacingCharacters(in: block.range, with: "") + "\n" + ns.substring(with: block.range) + "\n"
            case 3:
                note = ns.replacingCharacters(in: NSRange(location: block.code.upperBound, length: 0), with: "  b --> n\(step)\n")
            default:
                let changed = tracker.replaceCode(with: tracker.code + "  b --> w\(step)\n")
                note = try #require(changed)
            }
            tracker.noteChanged(to: note)
            #expect(tracker.block != nil && tracker.code.contains("own\(mine)["), "seed \(seed), step \(step)")
        }
    }

    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
