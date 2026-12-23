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
        let lines = text.components(separatedBy: "\n")
        let kinds = markdown ? classify(lines) : Array(repeating: Kind.text, count: lines.count)
        let shown = { (i: Int) -> Bool in
            // Blank lines, fences and front matter delimiters carry nothing.
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { return false }
            if markdown, trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { return false }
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
        var inFrontMatter = lines.first?.trimmingCharacters(in: .whitespaces) == "---"
        var fence: (marker: String, language: String?)?
        for (i, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if inFrontMatter {
                kinds.append(.frontMatter)
                if i > 0, trimmed == "---" || trimmed == "..." { inFrontMatter = false }
                continue
            }
            if let open = fence {
                kinds.append(.code(language: open.language))
                if trimmed.hasPrefix(open.marker), trimmed.allSatisfy({ $0 == open.marker.first }) {
                    fence = nil
                }
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let marker = String(trimmed.prefix(3))
                let language = trimmed.drop(while: { $0 == "`" || $0 == "~" }).trimmingCharacters(in: .whitespaces)
                fence = (marker, language.isEmpty ? nil : language)
                kinds.append(.code(language: fence!.language))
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
            var end = contextLength
            while end < ns.length, !isSpace(ns.character(at: end)) { end += 1 }
            out.text = ns.substring(to: end).trimmingCharacters(in: .whitespaces)
            out.trimmedEnd = end < ns.length
            return out
        }
        // A window around each match, widened to whole words; overlapping
        // windows merge.
        var windows: [NSRange] = []
        for match in matches {
            var start = max(0, match.location - window)
            var end = min(ns.length, match.upperBound + window)
            while start > 0, !isSpace(ns.character(at: start - 1)) { start -= 1 }
            while end < ns.length, !isSpace(ns.character(at: end)) { end += 1 }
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

    private static func isSpace(_ c: unichar) -> Bool {
        c == 32 || c == 9
    }
}
