import Foundation

/// A place in a note, as links have it after the `#`: `Note.md#a-heading`,
/// `[[Note#A heading]]`, `[[Note#^id]]` (a paragraph marked in Obsidian), or
/// `Note.md#:~:text=first%20words,last%20words`, as browsers write a passage.
///
/// A passage is found by its words, whatever their case and what's between
/// them, so nothing has to be written in the note to link to it.
public enum NotePlace: Equatable, Sendable {
    case heading(String)
    case block(String)
    /// `end` is nil when `start` is all of it. What's right before and after
    /// it is only there to tell it from the same words elsewhere.
    case passage(start: String, end: String?, before: String?, after: String?)

    /// From what's after the `#` of a link. `isEscaped` in `[text](path#…)`.
    public init?(fragment: String, isEscaped: Bool) {
        if let directive = fragment.range(of: ":~:text=") {
            // Only the first of several.
            let parts = fragment[directive.upperBound...].prefix { $0 != "&" }.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            func plain(_ text: String) -> String { text.removingPercentEncoding ?? text }
            var words = parts[...]
            var before: String?, after: String?
            if words.count > 1, let first = words.first, first.hasSuffix("-") { before = plain(String(first.dropLast())); words.removeFirst() }
            if words.count > 1, let last = words.last, last.hasPrefix("-") { after = plain(String(last.dropFirst())); words.removeLast() }
            guard let start = words.first.map(plain), !start.isEmpty else { return nil }
            self = .passage(start: start, end: words.count > 1 ? plain(words[words.startIndex + 1]) : nil, before: before, after: after)
            return
        }
        let text = (isEscaped ? fragment.removingPercentEncoding ?? fragment : fragment).trimmingCharacters(in: .whitespaces)
        guard let last = text.split(separator: "#").last.map(String.init) else { return nil }
        self = last.hasPrefix("^") ? .block(String(last.dropFirst())) : .heading(text)
    }

    /// What goes after the `#` in `[text](path#…)`.
    public var fragment: String {
        switch self {
        case .heading(let text): Self.slug(text).split(separator: "-", omittingEmptySubsequences: false).map { Self.escaped(String($0)) }.joined(separator: "-")
        case .block(let id): "^" + id
        case .passage(let start, let end, let before, let after):
            ":~:text=" + [before.map { Self.escaped($0) + "-" }, Self.escaped(start), end.map(Self.escaped), after.map { "-" + Self.escaped($0) }]
                .compactMap { $0 }.joined(separator: ",")
        }
    }

    /// Commas and dashes mean something in it. Other scripts stay readable.
    private static func escaped(_ text: String) -> String {
        text.unicodeScalars.map { scalar in
            !scalar.isASCII && !scalar.properties.isWhitespace || scalar == "." || CharacterSet.asciiWord.contains(scalar) ? String(scalar)
                : String(scalar).utf8.map { String(format: "%%%02X", $0) }.joined()
        }.joined()
    }

    // MARK: Finding it

    /// Where it is in a note's text; nil if it isn't there (any more).
    public func range(in text: String, isMarkdown: Bool) -> NSRange? {
        switch self {
        case .heading(let name): isMarkdown ? Self.range(ofHeading: name, in: text) : nil
        case .block(let id): isMarkdown ? Self.range(ofBlock: id, in: text) : nil
        case .passage: range(among: Self.words(in: text))
        }
    }

    /// The line it's on, counted from 0.
    public func line(in text: String, isMarkdown: Bool) -> Int? {
        range(in: text, isMarkdown: isMarkdown).map { range in
            Lines.number(at: range.location, in: text as NSString)
        }
    }

    private func range(among words: [Word]) -> NSRange? {
        guard case .passage(let startText, let endText, let beforeText, let afterText) = self else { return nil }
        func texts(_ text: String?) -> [String] { text.map { Self.words(in: $0).map(\.text) } ?? [] }
        let (start, end, before, after) = (texts(startText), texts(endText), texts(beforeText), texts(afterText))
        guard !start.isEmpty else { return nil }
        func has(_ part: [String], at index: Int) -> Bool {
            index >= 0 && index + part.count <= words.count && part.indices.allSatisfy { words[index + $0].text == part[$0] }
        }
        for first in words.indices where words[first].text == start[0] && has(start, at: first) && has(before, at: first - before.count) {
            var next = first + start.count
            if !end.isEmpty {
                while next < words.count, !(has(end, at: next) && has(after, at: next + end.count)) { next += 1 }
                guard next < words.count else { continue }
                next += end.count
            } else if !has(after, at: next) { continue }
            let location = words[first].range.location
            return NSRange(location: location, length: NSMaxRange(words[next - 1].range) - location)
        }
        return nil
    }

    // MARK: Making one

    /// For what's selected in a note, or for the words it touches. Nil if
    /// there are none, or it wouldn't be found again: the same
    /// is there before it, in the same words.
    public init?(selection: NSRange, in text: String, isMarkdown: Bool) {
        if isMarkdown, let heading = Self.headings(in: text).first(where: {
            $0.line.location <= selection.location && NSMaxRange(selection) <= NSMaxRange($0.line)
        }), case let slug = Self.slug(heading.text), !slug.isEmpty, Self.range(ofHeading: slug, in: text) == heading.line {
            self = .heading(heading.text)
            return
        }
        let words = Self.words(in: text)
        guard let first = words.firstIndex(where: { NSMaxRange($0.range) > selection.location }),
              let last = words.lastIndex(where: { $0.range.location < NSMaxRange(selection) }), first <= last else { return nil }
        let ns = text as NSString
        func written(_ range: ClosedRange<Int>) -> String {
            let start = words[range.lowerBound].range.location
            var text = ns.substring(with: NSRange(location: start, length: NSMaxRange(words[range.upperBound].range) - start))
            // Without marks, but words with only marks between them stay two.
            text = text.replacingOccurrences(of: #"(?<=[\p{L}\p{M}\p{N}])[*`]+(?=[\p{L}\p{N}])"#, with: " ", options: .regularExpression)
            return text.filter { !"*`".contains($0) }.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let whole = NSRange(location: words[first].range.location, length: NSMaxRange(words[last].range) - words[first].range.location)
        var place: NotePlace?
        // With more words, until it's the first place that has them.
        for (edge, context) in [(4, 0), (7, 0), (4, 3), (7, 6), (12, 12)] {
            let isShort = last - first < edge * 2
            place = .passage(start: written(first...(isShort ? last : first + edge - 1)), end: isShort ? nil : written((last - edge + 1)...last),
                             before: context > 0 && first > 0 ? written(max(0, first - context)...(first - 1)) : nil,
                             after: context > 0 && last + 1 < words.count ? written((last + 1)...min(words.count - 1, last + context)) : nil)
            if place?.range(among: words) == whole { break }
        }
        // Better a link to the note than to nowhere in it, or somewhere else.
        guard let place, place.range(among: words) == whole else { return nil }
        self = place
    }

    // MARK: Words

    private struct Word { let text: String; let range: NSRange }

    /// Letters and digits in a row. In scripts without spaces, each character.
    private static func words(in text: String) -> [Word] {
        var words: [Word] = []
        var current = String.UnicodeScalarView()
        var start = 0, offset = 0
        func finish() {
            guard !current.isEmpty else { return }
            words.append(Word(text: String(current).precomposedStringWithCanonicalMapping.lowercased(), range: NSRange(location: start, length: offset - start)))
            current = .init()
        }
        for scalar in text.unicodeScalars {
            let isWord = scalar.isASCII ? CharacterSet.asciiWord.contains(scalar) : CharacterSet.alphanumerics.contains(scalar)
            if !isWord { finish() } else {
                let isMark = scalar.properties.canonicalCombiningClass != .notReordered
                if !isMark, let last = current.last, isUnspaced(last) || isUnspaced(scalar) { finish() }
                if current.isEmpty { start = offset }
                current.append(scalar)
            }
            offset += scalar.utf16.count
        }
        finish()
        return words
    }

    private static func isUnspaced(_ scalar: Unicode.Scalar) -> Bool {
        (0x0E00...0x0EFF).contains(scalar.value) || (0x3040...0x30FF).contains(scalar.value) || scalar.properties.isIdeographic
    }

    // MARK: Headings and paragraphs

    private struct Heading { let text: String; let line: NSRange }

    private static let heading = try! NSRegularExpression(pattern: #"^ {0,3}#{1,6}[ \t]+(.+?)(?:[ \t]+#+)?[ \t]*$"#)

    private static func headings(in text: String) -> [Heading] {
        let ns = text as NSString
        let ranges = Lines.ranges(in: ns), lines = ranges.map(ns.substring(with:))
        let kinds = SearchExcerpt.classify(lines)
        var found: [Heading] = []
        for (range, (line, kind)) in zip(ranges, zip(lines, kinds)) {
            if case .code = kind { continue }
            guard kind != .frontMatter, line.contains("#"), let match = heading.firstMatch(in: line, range: NSRange(location: 0, length: range.length)) else { continue }
            found.append(Heading(text: (line as NSString).substring(with: match.range(at: 1)), line: range))
        }
        return found
    }

    /// A heading can have a `#` itself, and Obsidian writes `#Chapter#Section`:
    /// all of it is looked for first, then what's after each `#`.
    private static func range(ofHeading name: String, in text: String) -> NSRange? {
        let headings = headings(in: text)
        var names = [name]
        var rest = name[...]
        while let hash = rest.firstIndex(of: "#") {
            rest = rest[rest.index(after: hash)...]
            let name = rest.trimmingCharacters(in: .whitespaces)
            if name.contains(where: { $0 != "#" }) { names.append(name) }
        }
        for isLoose in [false, true] {
            for name in names { if let found = range(ofHeading: name, among: headings, isLoose: isLoose) { return found } }
        }
        return nil
    }

    /// By its text, or as GitHub and others write it: `my-heading`, and
    /// `my-heading-1` for the second with that text. `isLoose` is by its
    /// words, whatever is between them.
    private static func range(ofHeading name: String, among headings: [Heading], isLoose: Bool) -> NSRange? {
        if isLoose {
            let wanted = words(in: name).map(\.text)
            return wanted.isEmpty ? nil : headings.first { words(in: $0.text).map(\.text) == wanted }?.line
        }
        if let same = headings.first(where: { $0.text.lowercased() == name.lowercased() }) { return same.line }
        var counts: [String: Int] = [:]
        for heading in headings {
            let slug = slug(heading.text)
            let count = counts[slug, default: 0]
            counts[slug] = count + 1
            if name.lowercased() == (count == 0 ? slug : "\(slug)-\(count)") { return heading.line }
        }
        return nil
    }

    private static func slug(_ heading: String) -> String {
        String(heading.lowercased().filter { $0.isLetter || $0.isNumber || "-_ ".contains($0) }.map { $0 == " " ? "-" : $0 })
    }

    /// The paragraph that ends in `^id`, or has it on a line below.
    private static func range(ofBlock id: String, in text: String) -> NSRange? {
        guard let regex = try? NSRegularExpression(pattern: #"(?:^|[ \t])\^"# + NSRegularExpression.escapedPattern(for: id) + #"[ \t]*$"#, options: [.anchorsMatchLines, .caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) else { return nil }
        let ns = text as NSString
        var found = Lines.range(at: match.range.location, in: ns)
        // On a line of its own it's about what's above.
        while found.location > 0, ns.substring(with: found).trimmingCharacters(in: .whitespaces).lowercased() == "^" + id.lowercased() || found.length == 0 {
            found = Lines.range(at: found.location - 1, in: ns)
        }
        return found
    }
}

private extension CharacterSet {
    static let asciiWord = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
}
