import Foundation

/// A ` ```mermaid ` block in a Markdown note. Ranges are in UTF-16 offsets.
public struct DiagramBlock: Equatable, Sendable {
    /// From the opening fence to the end of the closing one.
    public var range: NSRange
    /// The lines between the fences, with their last line break.
    public var code: NSRange

    /// The blocks in a note, in order. One without a closing fence isn't one,
    /// and nor is one with a fence in it: that's two, with the end of the first
    /// or the start of the second broken.
    public static func all(in text: String) -> [DiagramBlock] {
        guard text.contains("```") else { return [] }
        let ns = text as NSString
        var blocks: [DiagramBlock] = []
        /// The fence that's open: how many backticks, whether it's Mermaid's,
        /// where it starts, and where its code does.
        var open: (ticks: Int, isDiagram: Bool, start: Int, code: Int)?
        var location = 0
        while location < ns.length {
            var next = 0, end = 0
            ns.getLineStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: location, length: 0))
            defer { location = next }
            var ticks = 0
            while location + ticks < end, ns.character(at: location + ticks) == 0x60 { ticks += 1 }
            guard ticks >= 3 else { continue }
            let rest = ns.substring(with: NSRange(location: location + ticks, length: end - location - ticks)).trimmingCharacters(in: .whitespaces)
            if let fence = open {
                guard ticks >= fence.ticks, rest.isEmpty else {
                    open?.isDiagram = false
                    continue
                }
                if fence.isDiagram {
                    blocks.append(DiagramBlock(range: NSRange(location: fence.start, length: location + ticks - fence.start),
                                               code: NSRange(location: fence.code, length: location - fence.code)))
                }
                open = nil
            } else if !rest.contains("`") {
                open = (ticks, isDiagram(language: rest), location, next)
            }
        }
        return blocks
    }

    /// `language` is what follows an opening fence.
    public static func isDiagram(language: String?) -> Bool {
        language?.split(whereSeparator: \.isWhitespace).first?.lowercased() == "mermaid"
    }

    func text(in note: String) -> String { (note as NSString).substring(with: code) }
}

/// Follows one diagram in a note while the note changes, here or elsewhere.
/// Better none than the wrong one: what's drawn is written back to it.
public struct DiagramBlockTracker: Equatable, Sendable {
    /// Nil while the block isn't in the note.
    public private(set) var block: DiagramBlock?
    /// Its text, or what it was when it was last there.
    public private(set) var code: String
    /// Which of the note's diagrams it is or was, from 0.
    public private(set) var index: Int
    private var note: String
    /// The code of the note's other diagrams.
    private var others: [String]
    /// And of those that have gone, which may come back.
    private var gone: [String] = []

    public init?(note: String, index: Int) {
        let blocks = DiagramBlock.all(in: note)
        guard blocks.indices.contains(index) else { return nil }
        self.note = note
        self.index = index
        block = blocks[index]
        code = blocks[index].text(in: note)
        others = Self.others(than: index, in: blocks, of: note)
    }

    /// To look for one that was in the note in an earlier session.
    public init?(note: String, fingerprint: String, index: Int) {
        let blocks = DiagramBlock.all(in: note)
        let same = blocks.indices.filter { Self.fingerprint(of: blocks[$0].text(in: note)) == fingerprint }
        guard let found = same.contains(index) ? index : same.count == 1 ? same[0] : nil else { return nil }
        self.init(note: note, index: found)
    }

    public var fingerprint: String { Self.fingerprint(of: code) }

    /// The same in every session. (FNV-1a)
    static func fingerprint(of code: String) -> String {
        let lines = NoteText.diagramWithoutLayout(code).split(whereSeparator: \.isNewline).joined(separator: "\n")
        return String(lines.utf8.reduce(0xcbf2_9ce4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }, radix: 16)
    }

    /// The note has changed.
    public mutating func noteChanged(to new: String) {
        guard let change = TextChange.between(note, new) else { return }
        let blocks = DiagramBlock.all(in: new)
        let found = place(after: change, in: blocks) ?? search(blocks, of: new)
        note = new
        let nowOthers = Self.others(than: found, in: blocks, of: new)
        if nowOthers.count < others.count {
            gone = (gone + others.filter { !nowOthers.contains($0) }).suffix(50)
        }
        gone.removeAll(where: nowOthers.contains)
        guard let found else { block = nil; others = nowOthers; return }
        take(found, of: blocks)
    }

    /// The note with other code in the block. Nil if it isn't in the note, or
    /// the code would end the block early.
    public mutating func replaceCode(with new: String) -> String? {
        guard let block else { return nil }
        let new = new.isEmpty || new.hasSuffix("\n") ? new : new + "\n"
        let changed = (note as NSString).replacingCharacters(in: block.code, with: new)
        let blocks = DiagramBlock.all(in: changed)
        guard blocks.indices.contains(index), blocks[index].code == NSRange(location: block.code.location, length: (new as NSString).length) else { return nil }
        note = changed
        take(index, of: blocks)
        return changed
    }

    private mutating func take(_ found: Int, of blocks: [DiagramBlock]) {
        index = found
        block = blocks[found]
        code = blocks[found].text(in: note)
        others = Self.others(than: found, in: blocks, of: note)
    }

    private static func others(than index: Int?, in blocks: [DiagramBlock], of note: String) -> [String] {
        blocks.indices.filter { $0 != index }.map { blocks[$0].text(in: note) }
    }

    /// Where the block must be if the change left its fences alone, and it's
    /// one there.
    private func place(after change: TextChange, in blocks: [DiagramBlock]) -> Int? {
        guard let block else { return nil }
        let growth = (change.replacement as NSString).length - change.range.length
        var expected = block
        if change.range.upperBound <= block.range.location {
            expected.range.location += growth
            expected.code.location += growth
        } else if change.range.location >= block.code.location, change.range.upperBound <= block.code.upperBound {
            expected.range.length += growth
            expected.code.length += growth
        } else if change.range.location < block.range.upperBound {
            return nil
        }
        return blocks.firstIndex(of: expected)
    }

    /// The one with the same code, or else the one that's most like it.
    private func search(_ blocks: [DiagramBlock], of new: String) -> Int? {
        let codes = blocks.map { $0.text(in: new) }
        let same = codes.indices.filter { codes[$0] == code }
        if !same.isEmpty {
            let copies = (others + gone).filter { $0 == code }.count
            if copies == 0 { return same.count == 1 ? same[0] : nil }
            // The same one of the copies, if none came or went.
            let before = DiagramBlock.all(in: note).prefix(index).filter { $0.text(in: note) == code }.count
            return block != nil && same.count == copies + 1 ? same[before] : nil
        }
        // The others were there before, and aren't it.
        var left = others
        let candidates = codes.indices.filter { index in
            guard let known = left.firstIndex(of: codes[index]) else { return true }
            left.remove(at: known)
            return false
        }
        // One of the others may have changed as well: then each has to be more
        // like this one than like any of those.
        let names = Self.names(in: code), otherNames = (left + gone).map(Self.names(in:))
        let likeness = candidates.map { (index: $0, value: Self.likeness(names, Self.names(in: codes[$0]))) }.sorted { $0.value > $1.value }
        guard let best = likeness.first, best.value >= 0.5, likeness.count == 1 || likeness[1].value <= best.value / 2 else { return nil }
        let found = Self.names(in: codes[best.index])
        return otherNames.allSatisfy { Self.likeness($0, found) < best.value } ? best.index : nil
    }

    private static func names(in code: String) -> Set<Substring> {
        // Without the first line, which says what kind of diagram it is.
        let body = NoteText.diagramWithoutLayout(code).split(separator: "\n").dropFirst().joined(separator: "\n")
        return Set(body.matches(of: #/[\p{L}\p{N}_]+/#).map(\.output)).subtracting(["end", "subgraph", "participant", "class", "style"])
    }

    /// How much of both sets they share.
    private static func likeness(_ a: Set<Substring>, _ b: Set<Substring>) -> Double {
        let all = a.union(b).count
        return all == 0 ? 0 : Double(a.intersection(b).count) / Double(all)
    }
}
