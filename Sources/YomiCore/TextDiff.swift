import Foundation

/// How one version of a text differs from another: all of its lines, and
/// within a changed line the words that did.
public struct TextDiff: Equatable, Sendable {
    public struct Line: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case same, removed, added }
        public let kind: Kind
        public let text: String
        /// Zero-based, in the version it's in; the newer one if both.
        public let number: Int
        /// The changed words, in UTF-16. Empty if it's all new or gone.
        public internal(set) var changed: [NSRange] = []
    }

    public private(set) var lines: [Line]
    public var isEmpty: Bool { lines.allSatisfy { $0.kind == .same } }

    /// From git's unified diff with the whole file as context.
    init(unified: String) {
        lines = []
        var (old, new) = (0, 0)
        var isInHunk = false
        for line in Self.split(unified) {
            if !isInHunk { isInHunk = line.hasPrefix("@@"); continue }
            let text = String(line.dropFirst())
            switch line.first {
            case " ": lines.append(.init(kind: .same, text: text, number: new)); old += 1; new += 1
            case "-": lines.append(.init(kind: .removed, text: text, number: old)); old += 1
            case "+": lines.append(.init(kind: .added, text: text, number: new)); new += 1
            // "\ No newline at end of file", and the end.
            default: break
            }
        }
        markWords()
    }

    /// Between two texts, as git sees it. Blocking.
    public init(from old: String, to new: String) throws {
        if old == new { self.init(new, kind: .same); return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("yomi-diff-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try old.write(to: folder.appendingPathComponent("old"), atomically: false, encoding: .utf8)
        try new.write(to: folder.appendingPathComponent("new"), atomically: false, encoding: .utf8)
        // Whatever the user's settings for diffs in a terminal.
        let result = GitRepository.run(["diff", "--no-index", "--no-color", "--no-ext-diff", "--no-textconv", "--text", "--histogram",
                                        "-U1000000", "--", "old", "new"], in: folder)
        // 1 is for a difference.
        guard result.status == 0 || result.status == 1 else { throw GitRepository.Failure(command: "diff", output: result.output) }
        self.init(unified: result.output)
    }

    /// A text that's all there in only one of the versions, or in both.
    public init(_ text: String, kind: Line.Kind) {
        var all = Self.split(text).map(String.init)
        if all.last == "" { all.removeLast() }
        lines = all.enumerated().map { .init(kind: kind, text: $1, number: $0) }
    }

    /// Windows line ends are one character in Swift, unlike the "\n" in them.
    private static func split(_ text: String) -> [Substring] {
        text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
    }

    /// Removed lines followed by as many added ones are taken to be the same
    /// lines, changed.
    private mutating func markWords() {
        var i = 0
        while i < lines.count {
            guard lines[i].kind == .removed else { i += 1; continue }
            var middle = i
            while middle < lines.count, lines[middle].kind == .removed { middle += 1 }
            var end = middle
            while end < lines.count, lines[end].kind == .added { end += 1 }
            if middle - i == end - middle {
                for k in 0..<(middle - i) {
                    let (old, new) = Self.changedWords(lines[i + k].text, lines[middle + k].text)
                    lines[i + k].changed = old
                    lines[middle + k].changed = new
                }
            }
            i = end
        }
    }

    /// Longer lines are only marked whole.
    private static let maxWords = 2000

    /// Empty when little is the same, and marking words would say nothing.
    static func changedWords(_ old: String, _ new: String) -> (old: [NSRange], new: [NSRange]) {
        let (a, b) = (words(old), words(new))
        guard a.count <= maxWords, b.count <= maxWords else { return ([], []) }
        var (removed, added) = (IndexSet(), IndexSet())
        for change in b.map(\.text).difference(from: a.map(\.text)) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }
        func length(_ words: [(text: Substring, range: NSRange)], _ skipped: IndexSet) -> Int {
            words.indices.filter { !skipped.contains($0) && !words[$0].text.allSatisfy(\.isWhitespace) }.reduce(0) { $0 + words[$1].range.length }
        }
        guard length(a, removed) * 3 >= max(length(a, []), length(b, [])) else { return ([], []) }
        func ranges(_ words: [(text: Substring, range: NSRange)], _ marked: IndexSet) -> [NSRange] {
            marked.rangeView.map { NSUnionRange(words[$0.lowerBound].range, words[$0.upperBound - 1].range) }
        }
        return (ranges(a, removed), ranges(b, added))
    }

    /// Runs of letters and digits, runs of spaces, and single others.
    private static func words(_ line: String) -> [(text: Substring, range: NSRange)] {
        func kind(_ c: Character) -> Int { c.isLetter || c.isNumber ? 1 : c.isWhitespace ? 2 : 0 }
        var words: [(Substring, NSRange)] = []
        var (start, offset) = (line.startIndex, 0)
        while start < line.endIndex {
            let first = kind(line[start])
            var end = line.index(after: start)
            while first != 0, end < line.endIndex, kind(line[end]) == first { end = line.index(after: end) }
            let text = line[start..<end]
            words.append((text, NSRange(location: offset, length: text.utf16.count)))
            offset += text.utf16.count
            start = end
        }
        return words
    }
}
