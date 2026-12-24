import Foundation
import os

/// What someone searches for: the text typed, how to read it, and where.
public struct SearchQuery: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable {
        /// Every word as typed, but for those marked as something else: see
        /// `SearchTerm.parse`.
        case words
        /// The whole text is one regular expression.
        case regex
        /// The same, but allowing for typos in the unmarked words.
        case fuzzy
    }

    public var text: String
    public var mode: Mode
    /// Only in this note, by its `NoteEntry.id`.
    public var note: String?
    /// Only in this notes folder, by its path.
    public var folder: String?

    public init(_ text: String, mode: Mode = .words, note: String? = nil, folder: String? = nil) {
        self.text = text
        self.mode = mode
        self.note = note
        self.folder = folder
    }

    public var pattern: SearchPattern { SearchPattern(text, mode: mode) }
}

/// A search ready to run on texts. Case and accents never matter to words;
/// case doesn't to a regular expression. Nothing matches across lines
/// except a quoted phrase that has a line break in it.
public struct SearchPattern: Sendable, Equatable {
    public enum Problem: Sendable {
        /// Not a regular expression, or not yet.
        case invalid
        /// It took so long on some line that it was given up.
        case tooSlow
    }

    public static let none = SearchPattern("")

    public let mode: SearchQuery.Mode
    public let terms: [SearchTerm]
    let matchers: [Matcher]
    private let slowness = Slowness()

    public init(_ text: String, mode: SearchQuery.Mode = .words) {
        self.mode = mode
        terms = mode != .regex ? SearchTerm.parse(text, fuzzy: mode == .fuzzy) : text.isEmpty ? [] : [.init(text, .regex)]
        matchers = terms.compactMap { term in
            switch term.kind {
            case .exact: .literal(term.text)
            case .fuzzy: FuzzyWord(term.text).map { .fuzzy($0) } ?? .literal(term.text)
            case .regex: try? .regex(NSRegularExpression(pattern: term.text, options: .caseInsensitive))
            }
        }
    }

    public static func == (a: Self, b: Self) -> Bool { a.mode == b.mode && a.terms == b.terms }

    /// Some or all of it is a regular expression.
    public var hasRegex: Bool { terms.contains { $0.kind == .regex } }

    /// There's nothing to look for.
    public var isEmpty: Bool { terms.isEmpty }

    /// Why it can't find anything, or not everything.
    public var problem: Problem? {
        if terms.count != matchers.count { return .invalid }
        return slowness.isTooSlow ? .tooSlow : nil
    }

    /// Every match with the number of its term, sorted: the longest first of
    /// those that start together. If there are more than `limit`, the common
    /// terms are cut short before the rarer ones.
    private func found(in string: String, limit: Int) -> [(range: NSRange, term: Int)] {
        guard limit > 0 else { return [] }
        let each = matchers.enumerated().map { term, matcher in
            var found: [(range: NSRange, term: Int)] = []
            find(matcher, in: string) { found.append(($0, term)); return found.count < limit }
            return found
        }
        var found: [(range: NSRange, term: Int)] = []
        for (i, matches) in each.sorted(by: { $0.count < $1.count }).enumerated() {
            found += matches.prefix((limit - found.count) / (each.count - i))
        }
        if matchers.count > 1 || found.count > 1 {
            found.sort { ($0.range.location, -$0.range.length, $0.term) < ($1.range.location, -$1.range.length, $1.term) }
        }
        return found
    }

    /// Every match with the number of its term, to give each its own colour.
    /// Where two overlap, the second has only what's left of it.
    public func runs(in string: String, limit: Int = 1000) -> [(range: NSRange, term: Int)] {
        var end = 0
        return found(in: string, limit: limit).compactMap { range, term in
            let start = max(range.location, end)
            guard start < range.upperBound else { return nil }
            end = range.upperBound
            return (NSRange(location: start, length: end - start), term)
        }
    }

    /// Ranges of every match, sorted, not overlapping.
    public func ranges(in string: String, limit: Int = 1000) -> [NSRange] {
        let found = found(in: string, limit: limit).map(\.range)
        guard found.count > 1 else { return found }
        var merged: [NSRange] = []
        for range in found {
            if let last = merged.last, range.location < last.upperBound {
                merged[merged.count - 1] = NSUnionRange(last, range)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    /// The matches in `text` as plain strings, each once, for views that
    /// can only look for those. Longest first: of two that start alike,
    /// the first is taken.
    public func literals(in text: @autoclosure () -> String, limit: Int = 50) -> [String] {
        if terms.allSatisfy({ $0.kind == .exact }) { return terms.map(\.text) }
        let text = text()
        let ns = text as NSString
        var seen: Set<String> = [], found: [String] = []
        for range in ranges(in: text, limit: 2000) where found.count < limit {
            let match = ns.substring(with: range)
            if seen.insert(match.lowercased()).inserted { found.append(match) }
        }
        return found.sorted { $0.utf16.count > $1.utf16.count }
    }

    // MARK: Matching

    enum Matcher: @unchecked Sendable {
        case literal(String)
        case fuzzy(FuzzyWord)
        case regex(NSRegularExpression)
    }

    /// Whether every term is in one or other of `strings`.
    func matches(_ strings: [String]) -> Bool {
        !matchers.isEmpty && problem == nil && matchers.allSatisfy { matcher in strings.contains { has(matcher, in: $0) } }
    }

    /// The same without allowing for typos.
    func matchesExactly(_ strings: [String]) -> Bool {
        terms.allSatisfy { term in term.kind != .fuzzy || strings.contains { has(.literal(term.text), in: $0) } }
    }

    private func has(_ matcher: Matcher, in string: String) -> Bool {
        var found = false
        find(matcher, in: string) { _ in found = true; return false }
        return found
    }

    /// Calls `body` with each match until it returns false.
    private func find(_ matcher: Matcher, in string: String, _ body: (NSRange) -> Bool) {
        switch matcher {
        case .literal(let term): Self.findLiteral(term, in: string as NSString, body)
        case .fuzzy(let word):
            var goOn = true
            Self.findLiteral(word.text, in: string as NSString) { goOn = body($0); return goOn }
            if goOn { word.findSimilar(in: string, body) }
        case .regex(let regex): find(regex, in: string as NSString, body)
        }
    }

    private static func findLiteral(_ term: String, in string: NSString, _ body: (NSRange) -> Bool) {
        var rest = NSRange(location: 0, length: string.length)
        while rest.length > 0 {
            let range = string.range(of: term, options: NoteSearch.options, range: rest)
            if range.location == NSNotFound || range.length == 0 || !body(range) { return }
            rest = NSRange(location: range.upperBound, length: string.length - range.upperBound)
        }
    }

    /// Longest a regular expression may spend on one line.
    static let patience: TimeInterval = 0.5

    /// Line by line, so `^` and `$` are a line's ends and `\s` or `[^a]`
    /// don't run on into the next.
    private func find(_ regex: NSRegularExpression, in string: NSString, _ body: (NSRange) -> Bool) {
        var next = 0, goOn = true
        while goOn, next < string.length, !slowness.isTooSlow {
            var start = 0, contentsEnd = 0
            let line = next
            string.getLineStart(&start, end: &next, contentsEnd: &contentsEnd, for: NSRange(location: line, length: 0))
            var began: Date?
            regex.enumerateMatches(in: string as String, options: .reportProgress,
                                   range: NSRange(location: start, length: contentsEnd - start)) { match, _, stop in
                if let match {
                    if match.range.length > 0 { goOn = body(match.range) }
                } else if Task.isCancelled {
                    goOn = false
                } else if let began {
                    if Date().timeIntervalSince(began) > Self.patience { slowness.isTooSlow = true; goOn = false }
                } else {
                    began = Date()
                }
                if !goOn { stop.pointee = true }
            }
        }
    }

    /// Remembers that a regular expression was too slow, so that it isn't
    /// tried on line after line.
    private final class Slowness: Sendable {
        private let flag = OSAllocatedUnfairLock(initialState: false)
        var isTooSlow: Bool {
            get { flag.withLock { $0 } }
            set { flag.withLock { $0 = newValue } }
        }
    }
}

/// A word that also matches words a typo or two away: the longer it is, the
/// more. They must start with the same letter.
struct FuzzyWord: Sendable {
    let text: String
    private let letters: [UInt16]
    /// Letters that may be missing, extra, wrong or swapped with the next.
    private let allowed: Int
    /// A long word also matches the start of a longer one.
    private var matchesPrefix: Bool { letters.count >= 6 }

    /// Nil for what's too short to be recognised with a typo in it, and for
    /// phrases, numbers and symbols.
    init?(_ text: String) {
        letters = Self.folded(text)
        guard letters.count >= 4, text.allSatisfy(\.isLetter) else { return nil }
        self.text = text
        allowed = letters.count >= 8 ? 2 : 1
    }

    /// Calls `body` with each word in `string` that's close to this one,
    /// until it returns false.
    func findSimilar(in string: String, _ body: (NSRange) -> Bool) {
        let units = Array(string.utf16)
        var i = 0
        while i < units.count {
            guard Self.isLetter(units[i]) else { i += 1; continue }
            let start = i
            var isASCII = true
            while i < units.count, Self.isLetter(units[i]) {
                if units[i] >= 128 { isASCII = false }
                i += 1
            }
            guard i - start >= letters.count - allowed, matchesPrefix || !isASCII || i - start <= letters.count + allowed else { continue }
            let word: [UInt16]
            if isASCII {
                guard units[start] | 0x20 == letters[0] else { continue }
                word = units[start..<min(i, start + letters.count + allowed)].map { $0 | 0x20 }
            } else {
                word = Self.folded(String(decoding: units[start..<i], as: UTF16.self))
            }
            if isClose(word, isWhole: !isASCII || word.count == i - start), !body(NSRange(location: start, length: i - start)) { return }
        }
    }

    /// Edit distance, counting two swapped letters as one mistake.
    private func isClose(_ word: [UInt16], isWhole: Bool) -> Bool {
        guard word.first == letters[0], word.count >= letters.count - allowed, isWhole || matchesPrefix else { return false }
        let length = min(word.count, letters.count + allowed)
        guard matchesPrefix || word.count <= length else { return false }
        var beforeLast: [Int] = [], last = Array(0...length)
        for i in 1...letters.count {
            var row = [i]
            row.reserveCapacity(length + 1)
            var best = i
            for j in 1...length {
                var cost = min(last[j] + 1, row[j - 1] + 1, last[j - 1] + (letters[i - 1] == word[j - 1] ? 0 : 1))
                if i > 1, j > 1, letters[i - 1] == word[j - 2], letters[i - 2] == word[j - 1] { cost = min(cost, beforeLast[j - 2] + 1) }
                row.append(cost)
                best = min(best, cost)
            }
            if best > allowed { return false }
            (beforeLast, last) = (last, row)
        }
        return matchesPrefix ? last.contains { $0 <= allowed } : last[length] <= allowed
    }

    private static func folded(_ text: String) -> [UInt16] {
        Array(text.folding(options: NoteSearch.options, locale: nil).lowercased().utf16)
    }

    private static func isLetter(_ unit: UInt16) -> Bool {
        if unit < 128 { return (unit | 0x20) >= 97 && (unit | 0x20) <= 122 }
        guard let scalar = UnicodeScalar(unit) else { return false }
        // Accents may be characters of their own.
        return CharacterSet.letters.contains(scalar) || (0x300...0x36F).contains(unit)
    }
}
