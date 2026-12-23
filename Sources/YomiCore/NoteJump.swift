import Foundation

/// Finding a note from a few letters of its name. Each word typed must be in
/// the file's name, its title or its folder, letters in order but not
/// necessarily together: `gpl` finds `Garden/Plan`.
public struct NoteJump: Sendable {
    public struct Match: Sendable {
        public let entry: NoteEntry
        /// The folder it's in, as shown.
        public let place: String
        /// What matched, as character offsets into `name`, the title and
        /// `place`.
        public var name: [Int] = []
        public var title: [Int] = []
        public var folder: [Int] = []
        var score = 0
    }

    private struct Candidate: Sendable {
        let entry: NoteEntry
        let place: String
        let name, title, folder: Text
    }

    private let candidates: [Candidate]

    /// `entries` in the order equally good matches should come.
    public init(_ entries: [NoteEntry], place: (NoteEntry) -> String = \.folderPath) {
        candidates = entries.map {
            let place = place($0)
            return Candidate(entry: $0, place: place, name: Text(Self.name(of: $0)), title: Text($0.title), folder: Text(place))
        }
    }

    /// The name a note goes by: other files keep their extension.
    public static func name(of entry: NoteEntry) -> String {
        entry.kind == .markdown ? entry.stem : entry.url.lastPathComponent
    }

    /// The best matches first. An empty query matches everything, in order.
    public func matches(_ query: String, limit: Int = 50) -> [Match] {
        let words = query.split { $0.isWhitespace || $0 == "/" }.map { Text(String($0)).folded }
        guard !words.isEmpty else { return candidates.prefix(limit).map { Match(entry: $0.entry, place: $0.place) } }
        let found = candidates.compactMap { match(words, $0) }
        return found.enumerated()
            .sorted { ($1.element.score, $0.offset) < ($0.element.score, $1.offset) }
            .prefix(limit).map(\.element)
    }

    private func match(_ words: [[Character]], _ candidate: Candidate) -> Match? {
        var match = Match(entry: candidate.entry, place: candidate.place)
        for word in words {
            let name = candidate.name.find(word), title = candidate.title.find(word), folder = candidate.folder.find(word)
            let best = max(name.map { $0.score + 6 } ?? .min, title.map { $0.score + 3 } ?? .min, folder?.score ?? .min)
            guard best > .min else { return nil }
            match.score += best
            if let name, name.score + 6 == best { match.name += name.offsets }
            else if let title, title.score + 3 == best { match.title += title.offsets }
            else if let folder { match.folder += folder.offsets }
        }
        // Of two names with the word in, the one with less else in it.
        match.score = match.score * 4 - min(candidate.name.folded.count, 40) / 4
        if candidate.entry.kind.isNote { match.score += 4 }
        return match
    }

    /// Text without case or accents, and where its words start.
    struct Text: Sendable {
        let folded: [Character]
        let starts: [Bool]

        init(_ string: String) {
            let original = Array(string)
            func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
            let whole = Array(fold(string))
            // Offsets must fit the original.
            folded = whole.count == original.count ? whole : original.map { fold(String($0)).first ?? $0 }
            starts = original.indices.map { i in
                guard i > 0 else { return true }
                let before = original[i - 1], here = original[i]
                return (here.isLetter || here.isNumber) && !(before.isLetter || before.isNumber)
                    || here.isUppercase && before.isLowercase
                    || here.isNumber != before.isNumber
            }
        }

        /// The best place for `word`'s letters, in order: together and at the
        /// starts of words is best.
        func find(_ word: [Character]) -> (score: Int, offsets: [Int])? {
            let count = folded.count
            guard !word.isEmpty, word.count <= count else { return nil }
            let none = Int.min / 2
            var scores = [Int](repeating: none, count: count)
            var previous: [[Int]] = []
            for (i, letter) in word.enumerated() {
                var row = [Int](repeating: none, count: count)
                var from = [Int](repeating: -1, count: count)
                // The best end of the letters so far, before the one just before here.
                var best = none, bestIndex = -1
                for j in 0..<count {
                    if j >= 2, scores[j - 2] > best { best = scores[j - 2]; bestIndex = j - 2 }
                    guard folded[j] == letter else { continue }
                    let here = 1 + (starts[j] ? 6 : 0)
                    if i == 0 { row[j] = here; continue }
                    let joined = j >= 1 && scores[j - 1] > none ? scores[j - 1] + 5 : none
                    let apart = best > none ? best - 3 : none
                    guard max(joined, apart) > none else { continue }
                    row[j] = here + max(joined, apart)
                    from[j] = joined >= apart ? j - 1 : bestIndex
                }
                scores = row
                previous.append(from)
            }
            guard let end = scores.indices.max(by: { scores[$0] < scores[$1] }), scores[end] > none else { return nil }
            var offsets = [end]
            for from in previous.dropFirst().reversed() { offsets.append(from[offsets.last!]) }
            return (scores[end], offsets.reversed())
        }
    }
}
