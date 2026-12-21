import Foundation

/// Full-text search over the in-memory note texts.
///
/// A note matches when every term appears somewhere in its title, file name
/// or text, ignoring case and accents ("cafe" finds "café"). Words are
/// separate terms; `"quoted words"` are one term.
public enum NoteSearch {
    public static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    /// One matching file.
    public struct Hit: Sendable, Equatable {
        public let relativePath: String
        /// Zero-based lines of the text that contain at least one term.
        public let lines: [Int]
        /// Total term occurrences in the text, capped.
        public let matchCount: Int
        /// The first matching line as plain text, trimmed to show the match.
        public let snippet: String?
    }

    /// Splits a query into terms: whitespace separates, quotes group.
    public static func terms(_ query: String) -> [String] {
        var terms: [String] = []
        var current = ""
        var quoted = false
        for char in query {
            if char == "\"" {
                if quoted, !current.isEmpty { terms.append(current); current = "" }
                quoted.toggle()
            } else if char.isWhitespace && !quoted {
                if !current.isEmpty { terms.append(current); current = "" }
            } else {
                current.append(char)
            }
        }
        let last = current.trimmingCharacters(in: .whitespaces)
        if !last.isEmpty { terms.append(quoted ? last : current) }
        return terms
    }

    /// Every file whose title, name or text contains all the terms, in the
    /// order given. Returns early (with what it has) if the task is cancelled.
    public static func search(_ terms: [String], entries: [NoteEntry], texts: [String: String],
                              maxLinesPerFile: Int = 200) -> [Hit] {
        guard !terms.isEmpty else { return [] }
        var hits: [Hit] = []
        for entry in entries {
            if Task.isCancelled { break }
            let text = texts[entry.relativePath] ?? ""
            let name = entry.title + "\n" + entry.relativePath
            let all = terms.allSatisfy { term in
                name.range(of: term, options: options) != nil || text.range(of: term, options: options) != nil
            }
            guard all else { continue }
            hits.append(hit(for: entry, text: text, terms: terms, maxLines: maxLinesPerFile))
        }
        return hits
    }

    static func hit(for entry: NoteEntry, text: String, terms: [String], maxLines: Int) -> Hit {
        var lines: [Int] = []
        var count = 0
        var snippet: String?
        var fallbackSnippet: String?
        var index = 0
        text.enumerateLines { line, stop in
            let found = ranges(of: terms, in: line)
            if !found.isEmpty {
                count += found.count
                if lines.count < maxLines { lines.append(index) }
                let plain = NoteText.plainText(ofLine: line)
                // Prefer a line other than the title, which the row already shows.
                if snippet == nil, !ranges(of: terms, in: plain).isEmpty {
                    if plain == entry.title { fallbackSnippet = fallbackSnippet ?? plain }
                    else { snippet = trimmed(plain, around: terms) }
                }
                if count > 10_000 { stop = true }
            }
            index += 1
        }
        return Hit(relativePath: entry.relativePath, lines: lines, matchCount: count,
                   snippet: snippet ?? fallbackSnippet.map { trimmed($0, around: terms) })
    }

    /// Ranges of every occurrence of every term, sorted, not overlapping.
    public static func ranges(of terms: [String], in string: String, limit: Int = 1000) -> [NSRange] {
        let ns = string as NSString
        var found: [NSRange] = []
        for term in terms where !term.isEmpty {
            var search = NSRange(location: 0, length: ns.length)
            while search.length > 0, found.count < limit {
                let r = ns.range(of: term, options: options, range: search)
                if r.location == NSNotFound || r.length == 0 { break }
                found.append(r)
                search = NSRange(location: r.upperBound, length: ns.length - r.upperBound)
            }
        }
        found.sort { $0.location < $1.location }
        var merged: [NSRange] = []
        for r in found {
            if let last = merged.last, r.location < last.upperBound {
                merged[merged.count - 1] = NSUnionRange(last, r)
            } else {
                merged.append(r)
            }
        }
        return merged
    }

    /// Cuts the start of a long line so the first match is near the front.
    static func trimmed(_ line: String, around terms: [String], lead: Int = 30) -> String {
        guard let first = ranges(of: terms, in: line).first else { return line }
        let ns = line as NSString
        guard first.location > lead else { return line }
        var start = first.location - lead
        // Start at a word boundary.
        while start < first.location, let scalar = UnicodeScalar(ns.character(at: start)),
              !CharacterSet.whitespaces.contains(scalar) {
            start += 1
        }
        return "…" + ns.substring(from: start).trimmingCharacters(in: .whitespaces)
    }
}
