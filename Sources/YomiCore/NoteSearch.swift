import Foundation

/// Full-text search over the in-memory texts of notes, pictures and PDFs.
///
/// A note matches a search for words when every term appears somewhere in its title, file name
/// or text, ignoring case and accents ("cafe" finds "café"). Words are
/// separate terms; `"quoted words"` are one term. `SearchPattern` has the
/// other ways to search.
public enum NoteSearch {
    public static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    /// One matching file.
    public struct Hit: Sendable, Equatable {
        /// The note's `NoteEntry.id`.
        public let id: String
        /// Zero-based lines of the text that contain a match.
        public let lines: [Int]
        /// Total matches in the text, capped.
        public let matchCount: Int
        /// The first matching line as plain text, trimmed to show the match.
        public let snippet: String?
        /// All the terms are on one line, or in the title or path. Always so
        /// for a single term.
        public let isTogether: Bool
    }

    /// Every file whose title, name or text contains all that `pattern`
    /// looks for. First those with all of it on one line, then the others;
    /// those that match only by allowing for typos come after both, in the
    /// same way. Pictures and PDFs found by the text in them come after all
    /// those. Otherwise in the order given. Returns early (with what it
    /// has) if the task is cancelled.
    public static func search(_ pattern: SearchPattern, entries: [NoteEntry], texts: [String: String], fileTexts: [String: FileText] = [:],
                              maxLinesPerFile: Int = 200) -> [Hit] {
        var ranked: [[Hit]] = Array(repeating: [], count: 8)
        for entry in entries {
            if Task.isCancelled { break }
            let inFile = texts[entry.id] == nil ? fileTexts[entry.id]?.text : nil
            let text = texts[entry.id] ?? inFile ?? ""
            let name = entry.title + "\n" + entry.relativePath
            let places = [name, text]
            guard pattern.matches(places) else { continue }
            let hit = hit(for: entry, text: text, pattern: pattern, maxLines: maxLinesPerFile)
            let isByText = inFile != nil && !pattern.matches([name])
            ranked[(isByText ? 4 : 0) + (pattern.matchesExactly(places) ? 0 : 2) + (hit.isTogether ? 0 : 1)].append(hit)
        }
        return ranked.flatMap { $0 }
    }

    /// Every match in one note's text; nil without any.
    public static func search(_ pattern: SearchPattern, in entry: NoteEntry, text: String, maxLines: Int = 10_000) -> Hit? {
        guard pattern.problem == nil else { return nil }
        let hit = hit(for: entry, text: text, pattern: pattern, maxLines: maxLines)
        return hit.lines.isEmpty ? nil : hit
    }

    static func hit(for entry: NoteEntry, text: String, pattern: SearchPattern, maxLines: Int) -> Hit {
        var lines: [Int] = []
        var count = 0
        var snippet: String?
        var fallbackSnippet: String?
        let isSingle = pattern.terms.count < 2
        var isTogether = isSingle || pattern.matches([entry.title]) || pattern.matches([entry.relativePath])
        // Until a line has all the terms, which is the one to show.
        var isLooking = !isSingle
        // Somewhere it's enough, unless all are asked for.
        let most = max(10_000, maxLines)
        Lines.each(in: text) { line, index in
            let found = pattern.ranges(in: line)
            if !found.isEmpty {
                count += found.count
                if lines.count < maxLines { lines.append(index) }
                // Only until there's a snippet: it takes a while.
                lazy var plain = NoteText.plainText(ofLine: line)
                if isLooking, pattern.matches([line]) {
                    isTogether = true
                    if plain != entry.title, pattern.matches([plain]) {
                        isLooking = false
                        snippet = trimmed(plain, around: pattern)
                    }
                }
                // Prefer a line other than the title, which the row already shows.
                if snippet != nil { return count <= most }
                if !pattern.ranges(in: plain).isEmpty {
                    if plain == entry.title { fallbackSnippet = fallbackSnippet ?? plain }
                    else { snippet = trimmed(plain, around: pattern) }
                } else if fallbackSnippet == nil, pattern.hasRegex {
                    // It's about the markup, `^- ` say.
                    fallbackSnippet = line.trimmingCharacters(in: .whitespaces)
                }
            }
            return count <= most
        }
        return Hit(id: entry.id, lines: lines, matchCount: count,
                   snippet: snippet ?? fallbackSnippet.map { trimmed($0, around: pattern) }, isTogether: isTogether)
    }

    /// A line as it's written, or the part of a long one that has a match.
    public static func excerpt(_ line: String, around pattern: SearchPattern, length: Int = 300) -> String {
        let line = line.trimmingCharacters(in: .whitespaces)
        if line.count <= length { return line }
        let part = trimmed(line, around: pattern, lead: length / 3)
        return part.count > length ? part.prefix(length) + "…" : part
    }

    /// Cuts the start of a long line so the first match is near the front.
    /// What's far past it goes too: a line can be an embedded picture.
    static func trimmed(_ line: String, around pattern: SearchPattern, lead: Int = 30) -> String {
        let ns = line as NSString
        guard let first = pattern.ranges(in: line, limit: 20).first else { return ns.length > maxSnippet ? ns.substring(to: SearchExcerpt.end(near: maxSnippet, in: ns)) + "…" : line }
        let start = first.location > lead ? SearchExcerpt.start(near: first.location - lead, in: ns, forwardTo: first.location) : 0
        let end = SearchExcerpt.end(near: first.upperBound + maxSnippet, in: ns)
        if start == 0, end == ns.length { return line }
        let part = ns.substring(with: NSRange(location: start, length: end - start))
        return (start > 0 ? "…" + part.trimmingCharacters(in: .whitespaces) : part) + (end < ns.length ? "…" : "")
    }

    /// More than is shown anywhere.
    private static let maxSnippet = 1000
}
