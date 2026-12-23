import Foundation
import os

/// The notes that link to a file, and those that only mention it.
public struct Backlinks: Sendable, Equatable {
    /// A note, with the lines that link or mention.
    public struct Source: Sendable, Equatable {
        public let entry: NoteEntry
        public let mentions: [Mention]
    }

    public struct Mention: Sendable, Equatable {
        /// Zero-based line in the note's text.
        public let line: Int
        /// The line as it reads, without its markdown.
        public let text: String
        /// The links or mentions, as UTF-16 ranges of `text`.
        public let ranges: [NSRange]
    }

    /// Notes with a link, `[[Name]]` or `[text](path)`, newest first.
    public var linked: [Source] = []
    /// Notes without one that have the file's name or title in their text.
    public var unlinked: [Source] = []

    public static func find(to target: NoteEntry, in snapshot: LibrarySnapshot) -> Backlinks {
        let mention = mentionPattern(of: target)
        // Every link to it has its name somewhere, but for `%20` and such.
        let name = try! NSRegularExpression(pattern: spellings(of: target.stem), options: .caseInsensitive)
        var found = Backlinks()
        for folder in snapshot.folders {
            let links = NoteLinks(snapshot: snapshot, root: folder.content.root)
            let entries = folder.content.entries.filter { $0.id != target.id }
            for (source, isLinked) in concurrently(entries, { entry -> (Source, Bool)? in
                guard let text = snapshot.texts[entry.id] else { return nil }
                let all = NSRange(location: 0, length: text.utf16.count)
                let isNamed = name.firstMatch(in: text, range: all) != nil
                if entry.kind == .markdown, isNamed || text.contains("%") {
                    let linked = lines(of: entry, text, linkingTo: target, links)
                    if !linked.isEmpty { return (.init(entry: entry, mentions: linked), true) }
                }
                let unlinked = mention.map { lines(text, mentioning: $0, isMarkdown: entry.kind == .markdown) } ?? []
                return unlinked.isEmpty ? nil : (.init(entry: entry, mentions: unlinked), false)
            }, isCancelled: { Task.isCancelled }) {
                if isLinked { found.linked.append(source) } else { found.unlinked.append(source) }
            }
        }
        found.linked.sort { isBefore($0.entry, $1.entry) }
        found.unlinked.sort { isBefore($0.entry, $1.entry) }
        return found
    }

    /// A note that a file is in, or that links to it.
    public struct Use: Sendable, Equatable {
        public let entry: NoteEntry
        /// Zero-based line of the first link.
        public let line: Int
    }

    /// The notes that link to each of `files`, by its `NoteEntry.id`, newest
    /// first. For many at once, unlike `find`, and without mentions.
    public static func uses(of files: [NoteEntry], in snapshot: LibrarySnapshot) -> [String: [Use]] {
        guard !files.isEmpty else { return [:] }
        let ids = Set(files.map(\.id))
        /// Finding where a link goes takes longer than seeing that it can't
        /// be one of these.
        func key(_ path: String) -> String {
            (((path.removingPercentEncoding ?? path) as NSString).lastPathComponent as NSString).precomposedStringWithCanonicalMapping.lowercased()
        }
        let keys = Set(files.map { key($0.url.lastPathComponent) })
        func isCandidate(_ piece: Piece) -> Bool {
            func isOne(_ link: String) -> Bool {
                let name = key(link).trimmingCharacters(in: .whitespaces)
                return keys.contains(name) || name.contains { $0 == "#" || $0 == "?" } && keys.contains { name.hasPrefix($0) }
            }
            return switch piece.kind {
            case .text, .code: false
            case .wiki(let name, let end): isOne(name) || end.map(isOne) == true
            case .path(let path, _): isOne(path)
            }
        }
        var uses: [String: [Use]] = [:]
        for folder in snapshot.folders {
            let links = NoteLinks(snapshot: snapshot, root: folder.content.root)
            let found = concurrently(folder.content.entries, { entry -> [(id: String, use: Use)]? in
                guard entry.kind == .markdown, let text = snapshot.texts[entry.id], text.contains("[[") || text.contains("](") else { return nil }
                let lines = text.components(separatedBy: "\n")
                var found: [(id: String, use: Use)] = []
                for (i, line) in lines.enumerated() where line.contains("[[") || line.contains("](") {
                    for piece in pieces(of: line) where isCandidate(piece) {
                        guard let id = destination(of: piece, from: entry, links), ids.contains(id) else { continue }
                        found.append((id, Use(entry: entry, line: i)))
                    }
                }
                if found.isEmpty { return nil }
                let kinds = SearchExcerpt.classify(lines)
                var seen: Set<String> = []
                return found.filter { id, use in
                    switch kinds[use.line] {
                    case .code, .frontMatter: false
                    default: seen.insert(id).inserted
                    }
                }
            }, isCancelled: { Task.isCancelled })
            for (id, use) in found.joined() { uses[id, default: []].append(use) }
        }
        return uses.mapValues { $0.sorted { isBefore($0.entry, $1.entry) } }
    }

    private static func isBefore(_ a: NoteEntry, _ b: NoteEntry) -> Bool { a.modified != b.modified ? a.modified > b.modified : a.id < b.id }

    /// On all cores, a stretch at a time, in order.
    private static func concurrently<T: Sendable, R: Sendable>(_ items: [T], _ work: @Sendable (T) -> R?, isCancelled: () -> Bool) -> [R] {
        let size = 64, stretches = (items.count + size - 1) / size
        let results = OSAllocatedUnfairLock(initialState: [[R]](repeating: [], count: stretches))
        // A few at a time, to stop soon after a newer search starts.
        let atOnce = 32
        for first in stride(from: 0, to: stretches, by: atOnce) {
            if isCancelled() { break }
            DispatchQueue.concurrentPerform(iterations: min(atOnce, stretches - first)) { i in
                let stretch = first + i
                let done = items[stretch * size..<min((stretch + 1) * size, items.count)].compactMap(work)
                results.withLock { $0[stretch] = done }
            }
        }
        return results.withLock { $0.flatMap { $0 } }
    }

    /// A pattern for a name, with its accents as one character or two: file
    /// names often have two.
    private static func spellings(of name: String) -> String {
        let forms = [name.precomposedStringWithCanonicalMapping, name.decomposedStringWithCanonicalMapping].map(NSRegularExpression.escapedPattern(for:))
        return Array(forms[0].utf16) == Array(forms[1].utf16) ? forms[0] : "(?:" + forms.joined(separator: "|") + ")"
    }

    // MARK: Links

    private static func lines(of entry: NoteEntry, _ text: String, linkingTo target: NoteEntry, _ links: NoteLinks) -> [Mention] {
        guard text.contains("[[") || text.contains("](") else { return [] }
        let lines = text.components(separatedBy: "\n")
        var found: [(Int, [Piece])] = []
        for (i, line) in lines.enumerated() where line.contains("[[") || line.contains("](") {
            let pieces = pieces(of: line).map { piece in
                var piece = piece
                piece.isMarked = destination(of: piece, from: entry, links) == target.id
                return piece
            }
            if pieces.contains(where: \.isMarked) { found.append((i, pieces)) }
        }
        return mentions(found, in: lines, isMarkdown: true)
    }

    /// The `NoteEntry.id` of what a link goes to.
    private static func destination(of piece: Piece, from entry: NoteEntry, _ links: NoteLinks) -> String? {
        switch piece.kind {
        case .text, .code: return nil
        case .wiki(let name, let end):
            // Yomi puts the path after the `|`; others put what to show.
            for link in [end, name].compactMap({ $0 }) {
                if let id = links.target(of: link, from: entry.folderPath)?.id { return links.url(forID: id)?.path }
            }
            return nil
        case .path(let path, let isImage):
            return links.url(forDestination: path, isImage: isImage, from: entry.folderPath)?.path
        }
    }

    // MARK: Mentions

    /// Finds the file's name or title as whole words. Nil when they're too
    /// short or common to mean it.
    private static func mentionPattern(of target: NoteEntry) -> NSRegularExpression? {
        let name = target.kind.isNote ? target.stem : target.url.lastPathComponent
        var names: [String] = []
        for name in [name, target.title].map({ $0.trimmingCharacters(in: .whitespaces) }) where isTelling(name) {
            if !names.contains(where: { $0.lowercased() == name.lowercased() }) { names.append(name) }
        }
        guard !names.isEmpty else { return nil }
        // The longest first, where one starts with the other.
        let patterns = names.sorted { $0.count > $1.count }.map { name in
            // Scripts written without spaces have no ends of words to go by.
            func edge(_ character: Character?, _ pattern: String) -> String {
                character.map { ($0.isLetter || $0.isNumber) && !isUnspaced($0) } == true ? pattern : ""
            }
            return edge(name.first, #"(?<![\p{L}\p{N}_])"#) + spellings(of: name) + edge(name.last, #"(?![\p{L}\p{N}_])"#)
        }
        return try? NSRegularExpression(pattern: patterns.joined(separator: "|"), options: .caseInsensitive)
    }

    private static func isTelling(_ name: String) -> Bool {
        if name.range(of: #"^untitled( \d+)?$"#, options: [.regularExpression, .caseInsensitive]) != nil { return false }
        if name.contains(where: isUnspaced) { return name.count >= 2 }
        return (name.contains(where: \.isLetter) ? 3 : 5)...100 ~= name.count
    }

    private static func isUnspaced(_ character: Character) -> Bool {
        character.unicodeScalars.first.map { (0x0E00...0x0EFF).contains($0.value) || (0x3040...0x30FF).contains($0.value) || $0.properties.isIdeographic } ?? false
    }

    private static func lines(_ text: String, mentioning pattern: NSRegularExpression, isMarkdown: Bool) -> [Mention] {
        guard pattern.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil else { return [] }
        let lines = text.components(separatedBy: "\n")
        var found: [(Int, [Piece])] = []
        for (i, line) in lines.enumerated() {
            guard pattern.firstMatch(in: line, range: NSRange(location: 0, length: line.utf16.count)) != nil else { continue }
            // Not in code, or in links to something else.
            let pieces = (isMarkdown ? pieces(of: line) : [Piece(line)]).flatMap { piece -> [Piece] in
                guard case .text = piece.kind else { return [piece] }
                let text = piece.text as NSString
                var parts: [Piece] = []
                var end = 0
                for match in pattern.matches(in: piece.text, range: NSRange(location: 0, length: text.length)) {
                    parts.append(Piece(text.substring(with: NSRange(location: end, length: match.range.location - end))))
                    parts.append(Piece(text.substring(with: match.range), isMarked: true))
                    end = NSMaxRange(match.range)
                }
                return parts + [Piece(text.substring(from: end))]
            }
            if pieces.contains(where: \.isMarked) { found.append((i, pieces)) }
        }
        return mentions(found, in: lines, isMarkdown: isMarkdown)
    }

    // MARK: Lines

    /// Part of a line, as it reads.
    private struct Piece {
        enum Kind {
            case text, code
            case wiki(name: String, end: String?)
            case path(String, isImage: Bool)
        }

        var text: String
        var kind: Kind
        var isMarked: Bool

        init(_ text: String, kind: Kind = .text, isMarked: Bool = false) {
            self.text = text
            self.kind = kind
            self.isMarked = isMarked
        }
    }

    private static let spans = try! NSRegularExpression(pattern: #"(`+)(?!`)(.+?)(?<!`)\1(?!`)"#
        + #"|!?\[\[([^\]\n|]+)(?:\|([^\]\n]*))?\]\]"#
        + #"|(!?)\[([^\]\n]*)\]\("# + MarkdownLink.destinationPattern + #"(?:\s+(?:"[^"\n]*"|'[^'\n]*'))?\s*\)"#)
    /// Of headings, lists, tasks and quotes.
    private static let lineStart = try! NSRegularExpression(pattern: #"^\s*(?:>\s*)*(?:#{1,6}\s+|[-*+]\s+(?:\[[ xX]\]\s+)?|\d{1,4}[.)]\s+)?"#)

    private static func pieces(of line: String) -> [Piece] {
        let ns = line as NSString
        let all = NSRange(location: 0, length: ns.length)
        var end = lineStart.firstMatch(in: line, range: all)?.range.length ?? 0
        var pieces: [Piece] = []
        func plain(to next: Int) {
            guard next > end else { return }
            var text = ns.substring(with: NSRange(location: end, length: next - end))
            for marker in ["**", "~~", "=="] { text = text.replacingOccurrences(of: marker, with: "") }
            pieces.append(Piece(text))
        }
        for match in spans.matches(in: line, range: all) where match.range.location >= end {
            func group(_ i: Int) -> String? { match.range(at: i).location == NSNotFound ? nil : ns.substring(with: match.range(at: i)) }
            plain(to: match.range.location)
            end = NSMaxRange(match.range)
            if let code = group(2) {
                pieces.append(Piece(code, kind: .code))
            } else if let name = group(3) {
                pieces.append(Piece(name, kind: .wiki(name: name, end: group(4))))
            } else {
                let path = group(7) ?? group(8) ?? ""
                pieces.append(Piece(group(6).flatMap { $0.isEmpty ? nil : $0 } ?? path, kind: .path(path, isImage: group(5) == "!")))
            }
        }
        plain(to: ns.length)
        return pieces
    }

    /// What's before the first link or mention is cut to about this much.
    private static let lead = 60
    private static let maxLength = 300

    private static func mentions(_ found: [(Int, [Piece])], in lines: [String], isMarkdown: Bool) -> [Mention] {
        guard !found.isEmpty else { return [] }
        let kinds = isMarkdown ? SearchExcerpt.classify(lines) : []
        return found.compactMap { line, pieces in
            if isMarkdown {
                if case .code = kinds[line] { return nil }
                if kinds[line] == .frontMatter { return nil }
            }
            var text = ""
            var ranges: [NSRange] = []
            for piece in pieces {
                var shown = piece.text
                if ranges.isEmpty, !piece.isMarked { shown = text.isEmpty ? String(shown.drop(while: \.isWhitespace)) : shown }
                if piece.isMarked {
                    if ranges.isEmpty, text.count > lead {
                        // From the start of a word.
                        let cut = text.suffix(lead)
                        text = "…" + (cut.firstIndex(where: \.isWhitespace).map { cut[$0...].drop(while: \.isWhitespace) } ?? cut)
                    }
                    ranges.append(NSRange(location: text.utf16.count, length: shown.utf16.count))
                }
                text += shown
                if !ranges.isEmpty, text.count > maxLength { break }
            }
            while text.last?.isWhitespace == true { text.removeLast() }
            if text.count > maxLength { text = text.prefix(maxLength) + "…" }
            let length = text.utf16.count
            return Mention(line: line, text: text, ranges: ranges.filter { NSMaxRange($0) <= length })
        }
    }
}
