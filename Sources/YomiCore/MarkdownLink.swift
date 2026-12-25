import Foundation

/// Writing references to files into markdown.
public enum MarkdownLink {
    /// `![name](path)`, with the path from the note's folder.
    public static func image(_ file: URL, from folder: URL) -> String {
        let name = file.deletingPathExtension().lastPathComponent.filter { !"[]\\|".contains($0) }
        return "![\(name)](\(escaped(relativePath(of: file, from: folder))))"
    }

    /// `[text](path#place)`.
    public static func link(_ text: String, path: String, place: NotePlace?) -> String {
        "[\(text.filter { !"[]\\\n".contains($0) })](\(escaped(path))\(place.map { "#" + $0.fragment } ?? ""))"
    }

    /// Where to put a link dropped at `index`, and with which spaces: not in
    /// another link, or against a word.
    public static func inline(_ link: String, at index: Int, in text: NSString) -> (index: Int, text: String) {
        let index = end(ofSpanAround: index, in: text) ?? min(index, text.length)
        func character(_ i: Int) -> Unicode.Scalar? { i >= 0 && i < text.length ? Unicode.Scalar(text.character(at: i)) : nil }
        let before = character(index - 1).map { !CharacterSet.whitespacesAndNewlines.contains($0) && !"([{\"'\u{201C}\u{2018}".unicodeScalars.contains($0) } ?? false
        let after = character(index).map { CharacterSet.alphanumerics.contains($0) || "[(!`*".unicodeScalars.contains($0) } ?? false
        return (index, (before ? " " : "") + link + (after ? " " : ""))
    }

    /// Where to put lines dropped at `index`: below the line it's in, or the
    /// table or code, with empty lines around them.
    public static func block(_ block: String, at index: Int, in text: NSString) -> (index: Int, text: String) {
        let lines = (text as String).components(separatedBy: "\n")
        let kinds = SearchExcerpt.classify(lines)
        var line = text.substring(to: min(index, text.length)).utf16.reduce(0) { $1 == 10 ? $0 + 1 : $0 }
        func isOneBlock(_ a: Int, _ b: Int) -> Bool {
            switch (kinds[a], kinds[b]) {
            // One that's closed can have another right below, but seldom does.
            case (.code, .code), (.tableRow, .tableRow), (.frontMatter, .frontMatter), (.quote, .quote): true
            default: false
            }
        }
        while line + 1 < lines.count, isOneBlock(line, line + 1) { line += 1 }
        func isEmpty(_ i: Int) -> Bool { !lines.indices.contains(i) || lines[i].allSatisfy(\.isWhitespace) }
        let end = lines[...line].reduce(-1) { $0 + $1.utf16.count + 1 }
        let before = !isEmpty(line) ? "\n\n" : isEmpty(line - 1) ? "" : "\n"
        return (end, before + block + (isEmpty(line + 1) ? "" : "\n"))
    }

    /// A selection with the `*` and such that are hidden right beside it, if it
    /// has only one of the two around bold text or the like.
    public static func balanced(_ selection: NSRange, in text: NSString) -> NSRange {
        let markers = "*_~=`"
        func isMarker(_ i: Int) -> Bool { i >= 0 && i < text.length && Unicode.Scalar(text.character(at: i)).map(markers.unicodeScalars.contains) == true }
        var start = selection.location, end = NSMaxRange(selection)
        while isMarker(start - 1) { start -= 1 }
        while isMarker(end) { end += 1 }
        return [selection, NSRange(location: start, length: NSMaxRange(selection) - start), NSRange(location: selection.location, length: end - selection.location),
                NSRange(location: start, length: end - start)].first { range in
            let part = text.substring(with: range)
            // `**` counts as one.
            return markers.allSatisfy { marker in part.split(omittingEmptySubsequences: true) { $0 != marker }.count % 2 == 0 }
        } ?? selection
    }

    /// Text from another note as a quote, with the link to it below.
    public static func quote(_ text: String, link: String) -> String {
        let lines = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines)
        return (lines + ["", "\u{2014} " + link]).map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
    }

    /// The path from `folder` to `file`, going up with `..` if need be.
    public static func relativePath(of file: URL, from folder: URL) -> String {
        let target = file.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let base = folder.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let shared = zip(target, base).prefix { $0 == $1 }.count
        return (Array(repeating: "..", count: base.count - shared) + target.dropFirst(shared)).joined(separator: "/")
    }

    /// Escapes only what would end or change the link, so other scripts
    /// stay readable. A colon only where what's before it would be taken for
    /// the start of a web address.
    static func escaped(_ path: String) -> String {
        let path = path.unicodeScalars.map { scalar in
            scalar.value < 0x21 || "%()<>[]#?\\".unicodeScalars.contains(scalar) ? String(format: "%%%02X", scalar.value) : String(scalar)
        }.joined()
        guard let colon = path.firstIndex(of: ":"), !path[..<colon].contains("/") else { return path }
        return path.replacingCharacters(in: colon...colon, with: "%3A")
    }

    /// Where the link, image or code that `index` is inside ends: text put in
    /// at `index` would break it. Nil if it's in none.
    public static func end(ofSpanAround index: Int, in text: NSString) -> Int? {
        guard index <= text.length else { return nil }
        let line = text.lineRange(for: NSRange(location: index, length: 0))
        return spans.matches(in: text as String, range: line).map(\.range)
            .first { $0.location < index && index < NSMaxRange($0) }.map(NSMaxRange)
    }

    private static let spans = try! NSRegularExpression(pattern: #"`[^`\n]+`|!?\[\[[^\]\n]*\]\]|!?\[[^\]\n]*\]\([^)\n]*\)"#)

    /// What's in the parentheses of a link whose text ends at `index`, without
    /// its title.
    public static func destination(after index: Int, in text: NSString) -> String? {
        guard index <= text.length else { return nil }
        let line = NSRange(location: index, length: NSMaxRange(text.lineRange(for: NSRange(location: index, length: 0))) - index)
        guard let match = destination.firstMatch(in: text as String, options: .anchored, range: line) else { return nil }
        let range = match.range(at: 1).location == NSNotFound ? match.range(at: 2) : match.range(at: 1)
        return range.length == 0 ? nil : text.substring(with: range)
    }

    /// As far as the title or the end.
    static let destinationPattern = #"(?:<([^>\n]*)>|([^()\s]*(?:\([^()\s]*\)[^()\s]*)*))"#
    private static let destination = try! NSRegularExpression(pattern: #"\]\("# + destinationPattern)

    /// Whether it starts like `https:` or `mailto:`, and isn't a path.
    public static func hasScheme(_ destination: String) -> Bool {
        destination.range(of: "^[a-zA-Z][a-zA-Z0-9+.-]*:", options: .regularExpression) != nil
    }

    /// A file name that can go in `[[…]]`.
    public static func linkableName(_ name: String) -> String {
        String(name.map { "[]|".contains($0) ? "-" : $0 })
    }
}
