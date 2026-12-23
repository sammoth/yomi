import Foundation

/// Writing references to files into markdown.
public enum MarkdownLink {
    /// `![name](path)`, with the path from the note's folder.
    public static func image(_ file: URL, from folder: URL) -> String {
        let name = file.deletingPathExtension().lastPathComponent.filter { !"[]\\".contains($0) }
        return "![\(name)](\(escaped(relativePath(of: file, from: folder))))"
    }

    /// The path from `folder` to `file`, going up with `..` if need be.
    public static func relativePath(of file: URL, from folder: URL) -> String {
        let target = file.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let base = folder.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let shared = zip(target, base).prefix { $0 == $1 }.count
        return (Array(repeating: "..", count: base.count - shared) + target.dropFirst(shared)).joined(separator: "/")
    }

    /// Escapes only what would end or change the link, so other scripts
    /// stay readable.
    static func escaped(_ path: String) -> String {
        path.unicodeScalars.map { scalar in
            scalar.value < 0x21 || "%()<>#?\\".unicodeScalars.contains(scalar) ? String(format: "%%%02X", scalar.value) : String(scalar)
        }.joined()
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

    /// A file name that can go in `[[…]]`.
    public static func linkableName(_ name: String) -> String {
        String(name.map { "[]|".contains($0) ? "-" : $0 })
    }
}
