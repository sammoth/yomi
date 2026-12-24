import Foundation

/// What the search results view shows of one note: its matching lines with
/// a little context, each classified (heading, code, list item, …) so it can
/// be drawn the way the note looks, under the heading it belongs to.
public struct SearchExcerpt: Sendable, Equatable {
    public var groups: [Group]

    /// Lines close enough together to show as one block.
    public struct Group: Sendable, Equatable {
        /// The heading above the group, when it isn't among its lines.
        public var section: Line?
        public var lines: [Line]
    }

    public struct Line: Sendable, Equatable {
        /// Zero-based line in the note's text.
        public var index: Int
        /// The line's text, markers and all (`## `, `- `), trimmed around
        /// the match when long; `trimmedStart`/`trimmedEnd` say where.
        public var text: String
        public var kind: Kind
        public var isMatch: Bool
        public var trimmedStart = false
        public var trimmedEnd = false
    }

    public enum Kind: Sendable, Equatable {
        case heading(level: Int)
        case code(language: String?)
        case frontMatter
        case listItem
        case quote
        case tableRow
        case text
    }

    /// Context lines either side of a match (blank lines don't count).
    public static let context = 1
    /// Longer lines are cut to the text around their matches.
    public static let maxLength = 280

    /// The excerpt of `text` around `matchLines` (zero-based). Markdown lines
    /// are classified; other kinds are plain text.
    public static func make(text: String, matchLines: [Int], pattern: SearchPattern, markdown: Bool) -> SearchExcerpt {
        let lines = Lines.of(text)
        let kinds = markdown ? classify(lines) : Array(repeating: Kind.text, count: lines.count)
        let shown = { (i: Int) -> Bool in
            // Blank lines, fences and front matter delimiters carry nothing.
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { return false }
            if case .code = kinds[i], trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { return false }
            if markdown, kinds[i] == .frontMatter, trimmed == "---" || trimmed == "..." { return false }
            return true
        }
        let matches = Set(matchLines.filter { $0 < lines.count })

        // Each match with `context` shown lines either side; overlapping or
        // adjacent windows merge.
        var windows: [[Int]] = []
        for match in matches.sorted() {
            // Headings stop the context: the one above becomes the section.
            var window = [match]
            var i = match - 1
            while i >= 0, window.count <= context, !(markdown && isHeading(kinds[match])) {
                if markdown, isHeading(kinds[i]) { break }
                if shown(i) { window.insert(i, at: 0) }
                i -= 1
            }
            var after = 0
            i = match + 1
            while i < lines.count, after < context {
                if markdown, isHeading(kinds[i]) { break }
                if shown(i) { window.append(i); after += 1 }
                i += 1
            }
            // Merge with the previous window when nothing shown lies between.
            if let last = windows.last?.last, let first = window.first,
               first <= last + 1 || (last + 1..<first).allSatisfy({ !shown($0) && !(markdown && isHeading(kinds[$0])) }) {
                windows[windows.count - 1].append(contentsOf: window.filter { $0 > last })
            } else {
                windows.append(window)
            }
        }

        let groups = windows.map { window -> Group in
            let shownLines = window.map { i in
                trimmed(Line(index: i, text: lines[i], kind: kinds[i], isMatch: matches.contains(i)), pattern: pattern)
            }
            var section: Line?
            if markdown, let first = window.first, !isHeading(kinds[first]) {
                var i = first - 1
                while i >= 0, !isHeading(kinds[i]) { i -= 1 }
                if i >= 0 { section = Line(index: i, text: lines[i], kind: kinds[i], isMatch: matches.contains(i)) }
            }
            return Group(section: section, lines: shownLines)
        }
        return SearchExcerpt(groups: groups)
    }

    private static func isHeading(_ kind: Kind) -> Bool {
        if case .heading = kind { return true }
        return false
    }

    /// Markdown line kinds, tracking front matter and fenced code.
    public static func classify(_ lines: [String]) -> [Kind] {
        var kinds: [Kind] = []
        kinds.reserveCapacity(lines.count)
        let frontMatter = FrontMatter.count(in: lines)
        var fence: CodeFence?
        for (i, line) in lines.enumerated() {
            if i < frontMatter { kinds.append(.frontMatter); continue }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if let open = fence {
                kinds.append(.code(language: open.language))
                if open.isClosed(by: trimmed) { fence = nil }
                continue
            }
            if let open = CodeFence(opening: trimmed) {
                fence = open
                kinds.append(.code(language: open.language))
                continue
            }
            if let level = headingLevel(trimmed) {
                kinds.append(.heading(level: level))
            } else if trimmed.hasPrefix(">") {
                kinds.append(.quote)
            } else if trimmed.hasPrefix("|") {
                kinds.append(.tableRow)
            } else if isListItem(trimmed) {
                kinds.append(.listItem)
            } else {
                kinds.append(.text)
            }
        }
        return kinds
    }

    private static func headingLevel(_ line: String) -> Int? {
        let hashes = line.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        return rest.isEmpty || rest.first == " " ? hashes : nil
    }

    private static func isListItem(_ line: String) -> Bool {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") { return true }
        let digits = line.prefix(while: \.isNumber)
        guard !digits.isEmpty, digits.count <= 4 else { return false }
        let rest = line.dropFirst(digits.count)
        return rest.hasPrefix(". ") || rest.hasPrefix(") ")
    }

    /// A long line cut down: a matching line to the text around each of its
    /// matches (joined with " … "), a context line to its start. Cuts fall
    /// on word boundaries.
    static func trimmed(_ line: Line, pattern: SearchPattern) -> Line {
        let ns = line.text as NSString
        guard ns.length > (line.isMatch ? maxLength : contextLength + 40) else { return line }
        var out = line
        let matches = line.isMatch ? pattern.ranges(in: line.text, limit: 20) : []
        guard !matches.isEmpty else {
            let end = end(near: contextLength, in: ns)
            out.text = ns.substring(to: end).trimmingCharacters(in: .whitespaces)
            out.trimmedEnd = end < ns.length
            return out
        }
        // A window around each match, widened to whole words; overlapping
        // windows merge.
        var windows: [NSRange] = []
        for match in matches {
            let start = start(near: max(0, match.location - window), in: ns)
            let end = end(near: match.upperBound + window, in: ns)
            if let last = windows.last, start <= last.upperBound {
                windows[windows.count - 1] = NSRange(location: last.location, length: max(last.upperBound, end) - last.location)
            } else {
                windows.append(NSRange(location: start, length: end - start))
            }
        }
        out.text = windows.map { ns.substring(with: $0).trimmingCharacters(in: .whitespaces) }.joined(separator: " … ")
        out.trimmedStart = windows.first!.location > 0
        out.trimmedEnd = windows.last!.upperBound < ns.length
        return out
    }

    /// Characters kept either side of a match in a long line, and of a long
    /// context line.
    static let window = 90
    static let contextLength = 160

    /// The longest rest of a word that's kept whole. Some lines have no spaces
    /// at all: Japanese, or a picture in the text.
    private static let longestWord = 40

    /// Where to cut a line's end off: after the word there, if it's not long.
    static func end(near index: Int, in line: NSString) -> Int {
        guard index < line.length else { return line.length }
        var end = index
        while end < line.length, end - index <= longestWord, !isSpace(line.character(at: end)) { end += 1 }
        if end == line.length || isSpace(line.character(at: end)) { return end }
        return line.rangeOfComposedCharacterSequence(at: index).location
    }

    /// Where to cut its start off: before the word there, or after it if
    /// that's no further than `limit`.
    static func start(near index: Int, in line: NSString, forwardTo limit: Int? = nil) -> Int {
        guard index > 0 else { return 0 }
        var start = index
        if let limit {
            while start < limit, !isSpace(line.character(at: start)) { start += 1 }
            if start < limit { return start }
        } else {
            while start > 0, index - start <= longestWord, !isSpace(line.character(at: start - 1)) { start -= 1 }
            if start == 0 || isSpace(line.character(at: start - 1)) { return start }
        }
        return line.rangeOfComposedCharacterSequence(at: index).location
    }

    private static func isSpace(_ c: unichar) -> Bool {
        c == 32 || c == 9
    }
}
