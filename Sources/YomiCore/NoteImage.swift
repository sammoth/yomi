import Foundation

/// An image in a markdown note: `![text|600](path)` or `![[name|600]]`, where
/// the number, as in Obsidian, is how wide it shows, in points.
public struct NoteImage: Equatable, Sendable {
    /// All of it, in UTF-16.
    public let range: NSRange
    /// What's in the parentheses, without a title, or the name in the brackets.
    public let target: String
    public let isEmbed: Bool
    /// Not known for `![[name]]` in the editor, which hides what's after the `|`.
    public let width: Double?

    /// Code, which comes first so that images in it aren't found.
    private static let pattern = try! NSRegularExpression(
        pattern: #"`[^`\n]+`|!\[\[([^\]|\n]+)(?:\|([^\]\n]*))?\]\]|!\[([^\]\n]*)\]\("# + MarkdownLink.destinationPattern + #"([^)\n]*)\)"#)
    /// `600`, or `600x400`, whose height isn't used.
    private static let size = try! NSRegularExpression(pattern: #"^\s*([0-9]+(?:\.[0-9]+)?)(?:x[0-9]+)?\s*$"#)

    /// Those in a note, in order, except in code.
    public static func all(in text: String) -> [NoteImage] {
        guard text.contains("![") else { return [] }
        let ns = text as NSString
        let code = codeRanges(in: text)
        return pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            func group(_ i: Int) -> String? { match.range(at: i).location == NSNotFound ? nil : ns.substring(with: match.range(at: i)) }
            if code.contains(where: { NSLocationInRange(match.range.location, $0) }) { return nil }
            if let name = group(1) {
                return NoteImage(range: match.range, target: name.trimmingCharacters(in: .whitespaces), isEmbed: true, width: width(inEnd: group(2) ?? ""))
            }
            guard let alt = group(3), var target = group(4) ?? group(5) else { return nil }
            // A path with a space in it, not a title.
            if let rest = group(6), group(4) == nil, let first = rest.trimmingCharacters(in: .whitespaces).first, !"\"'(".contains(first) { target += rest }
            return NoteImage(range: match.range, target: target, isEmbed: false, width: split(alt).width)
        }
    }

    /// The text with other widths for some of its images, by their number in
    /// it. Nil is for none, so that an image shows at its own size.
    public static func setting(_ widths: [Int: Double?], in text: String) -> String {
        let result = NSMutableString(string: text)
        for (i, image) in all(in: text).enumerated().reversed() {
            guard let width = widths[i] else { continue }
            let old = result.substring(with: image.range)
            result.replaceCharacters(in: image.range, with: image.isEmbed ? embed(old, width: width) : link(old, width: width))
        }
        return result as String
    }

    private static func link(_ markdown: String, width: Double?) -> String {
        guard let end = markdown.range(of: "](") else { return markdown }
        let text = split(String(markdown[markdown.index(markdown.startIndex, offsetBy: 2)..<end.lowerBound])).text
        return "![" + text + (width.map { "|" + number($0) } ?? "") + markdown[end.lowerBound...]
    }

    private static func embed(_ markdown: String, width: Double?) -> String {
        var parts = markdown.dropFirst(3).dropLast(2).components(separatedBy: "|")
        parts = [parts[0]] + parts.dropFirst().filter { value(of: $0) == nil }
        if let width { parts.append(number(width)) }
        return "![[" + parts.joined(separator: "|") + "]]"
    }

    private static func number(_ width: Double) -> String { String(Int(width.rounded())) }

    private static func value(of part: String) -> Double? {
        size.firstMatch(in: part, range: NSRange(location: 0, length: (part as NSString).length))
            .flatMap { Double((part as NSString).substring(with: $0.range(at: 1))) }
    }

    private static func width(inEnd end: String) -> Double? { end.components(separatedBy: "|").lazy.compactMap(value(of:)).first }

    private static func split(_ alt: String) -> (text: String, width: Double?) {
        guard let bar = alt.lastIndex(of: "|"), let width = value(of: String(alt[alt.index(after: bar)...])) else { return (alt, nil) }
        return (String(alt[..<bar]), width)
    }

    private static func codeRanges(in text: String) -> [NSRange] {
        guard text.contains("```") || text.contains("~~~") else { return [] }
        let lines = text.components(separatedBy: "\n")
        var at = 0
        return zip(lines, SearchExcerpt.classify(lines)).compactMap { line, kind in
            defer { at += line.utf16.count + 1 }
            if case .code = kind { return NSRange(location: at, length: line.utf16.count + 1) }
            return nil
        }
    }
}
