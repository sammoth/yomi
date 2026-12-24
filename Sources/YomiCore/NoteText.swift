import Foundation

/// Titles and previews for the sidebar, from a note's raw text.
public enum NoteText {
    public struct Summary: Equatable, Sendable {
        public var title: String
        public var preview: String
    }

    static let previewLimit = 240
    /// A whole paragraph can be on the first line.
    static let titleLimit = 200

    /// Title = the first line of content (a heading's text, or the first
    /// line with markdown symbols removed); preview = the lines after it.
    /// Front matter, code fences and table rules are skipped. Falls back to
    /// the file name when the note is empty.
    public static func summarizeMarkdown(_ text: String, fallbackTitle: String) -> Summary {
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)[...]
        // Skip YAML front matter.
        lines = lines.dropFirst(FrontMatter.count(in: lines))

        var title: String?
        var preview = ""
        var fence: CodeFence?
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if open.isClosed(by: line) { fence = nil }
                continue
            }
            fence = CodeFence(opening: line)
            if fence != nil { continue }
            if isTableRule(line) || line == "---" || line == "***" || line == "___" { continue }
            let plain = plainText(ofLine: line)
            if plain.isEmpty { continue }
            if title == nil {
                title = plain
            } else {
                if !preview.isEmpty { preview += " " }
                preview += plain
                if preview.count >= previewLimit { break }
            }
        }
        return Summary(title: title.map { String($0.prefix(titleLimit)) } ?? fallbackTitle, preview: String(preview.prefix(previewLimit)))
    }

    /// Plain text gets the same first-line title, without markdown cleanup.
    public static func summarizePlain(_ text: String, fallbackTitle: String) -> Summary {
        var title: String?
        var preview = ""
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if title == nil { title = line; continue }
            if !preview.isEmpty { preview += " " }
            preview += line
            if preview.count >= previewLimit { break }
        }
        return Summary(title: title.map { String($0.prefix(titleLimit)) } ?? fallbackTitle,
                       preview: String(preview.prefix(previewLimit)))
    }

    /// A Mermaid file's text for search: without what the diagram editor adds
    /// to it, but with the same lines.
    public static func diagramWithoutLayout(_ text: String) -> String {
        text.components(separatedBy: "\n").map { $0.hasPrefix("%% graph:") ? "" : $0 }.joined(separator: "\n")
    }

    /// A Mermaid file: its name, and the words in its boxes and on its lines.
    public static func summarizeDiagram(_ text: String, fallbackTitle: String) -> Summary {
        let quoted = text.matches(of: #/"([^"]+)"|\[([^\[\]"]+)\]|\|([^|"]+)\|/#).map { String($0.1 ?? $0.2 ?? $0.3 ?? "") }
        return Summary(title: fallbackTitle, preview: String(collapseSpaces(quoted.joined(separator: " ")).prefix(previewLimit)))
    }

    /// HTML: `<title>`, else the first text; preview from the body's text.
    public static func summarizeHTML(_ html: String, fallbackTitle: String) -> Summary {
        let titleTag = firstMatch(#"(?is)<title[^>]*>(.*?)</title>"#, in: html).map(decodeEntities)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let text = htmlToText(html)
        let summary = summarizePlain(text, fallbackTitle: fallbackTitle)
        if let titleTag, !titleTag.isEmpty {
            var body = text.replacingOccurrences(of: "\n", with: " ")
            if body.hasPrefix(titleTag) { body = String(body.dropFirst(titleTag.count)) }
            return Summary(title: String(titleTag.prefix(titleLimit)), preview: String(collapseSpaces(body).prefix(previewLimit)))
        }
        return summary
    }

    /// Visible text of an HTML document, one line per block-ish element.
    public static func htmlToText(_ html: String) -> String {
        var s = html
        for pattern in [#"(?is)<head[^>]*>.*?</head>"#, #"(?is)<script[^>]*>.*?</script>"#, #"(?is)<style[^>]*>.*?</style>"#, #"(?s)<!--.*?-->"#] {
            s = s.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: #"(?i)<(br|/p|/div|/h[1-6]|/li|/tr|/title)[^>]*>"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        s = decodeEntities(s)
        return s.split(whereSeparator: \.isNewline)
            .map { collapseSpaces(String($0)) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// One markdown line with its syntax removed.
    public static func plainText(ofLine line: String) -> String {
        var s = line
        // Block prefixes: headings, quotes, callout markers, list bullets, task boxes.
        s = s.replacingOccurrences(of: #"^(\s*>)+\s*"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"^\[![A-Za-z-]+\][+-]?\s*"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"^([-*+]|\d+[.)])\s+"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"^\[[ xX]\]\s+"#, with: "", options: .regularExpression)
        // Inline: images go, links keep their text, wiki-links keep their name.
        s = s.replacingOccurrences(of: #"!\[\[[^\]]*\]\]"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"!\[[^\]]*\]\([^)]*\)"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\[\[([^\]|]+)(\|[^\]]*)?\]\]"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"%%.*?%%"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(\*\*|__|~~|==|\*|`)"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "|", with: " ")
        return collapseSpaces(s)
    }

    static func isTableRule(_ line: String) -> Bool {
        line.contains("-") && line.allSatisfy { "|-: ".contains($0) }
    }

    static func collapseSpaces(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    static func firstMatch(_ pattern: String, in s: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    static func decodeEntities(_ s: String) -> String {
        var out = s
        for (entity, char) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&amp;", "&")] {
            out = out.replacingOccurrences(of: entity, with: char)
        }
        return out
    }
}
