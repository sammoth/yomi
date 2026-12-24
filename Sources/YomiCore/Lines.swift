import Foundation

/// The lines of a text, as everything here counts them: they end at `\n`, and
/// nowhere else. Foundation also ends them at U+2028 and others, which text
/// from web pages can have, so its line functions number them differently.
public enum Lines {
    /// Where they are, without what ends them (`\n`, or `\r\n`). One more than
    /// there are `\n`, so the last is empty if the text ends in one.
    public static func ranges(in text: NSString) -> [NSRange] {
        var ranges: [NSRange] = []
        var start = 0
        while true {
            let next = end(ofLineAt: start, in: text)
            ranges.append(contents(from: start, to: next, in: text))
            guard let next else { return ranges }
            start = next
        }
    }

    /// Without what ends them.
    public static func of(_ text: String) -> [String] {
        var lines: [String] = []
        each(in: text) { line, _ in lines.append(line); return true }
        return lines
    }

    /// One after the other, until `body` returns false.
    public static func each(in text: String, _ body: (_ line: String, _ number: Int) -> Bool) {
        var rest = text.utf8[...], number = 0
        while let end = rest.firstIndex(of: 0x0A) {
            guard body(string(rest[..<end], isEnded: true), number) else { return }
            rest = rest[rest.index(after: end)...]
            number += 1
        }
        _ = body(string(rest, isEnded: false), number)
    }

    private static func string(_ line: Substring.UTF8View, isEnded: Bool) -> String {
        String(Substring(isEnded && line.last == 0x0D ? line.dropLast() : line))
    }

    /// The line that `index` is on, without what ends it.
    public static func range(at index: Int, in text: NSString) -> NSRange {
        let index = min(index, text.length)
        let before = text.range(of: "\n", options: [.backwards, .literal], range: NSRange(location: 0, length: index))
        let start = before.location == NSNotFound ? 0 : before.upperBound
        return contents(from: start, to: end(ofLineAt: index, in: text), in: text)
    }

    /// The number of the line that `index` is on, from 0.
    public static func number(at index: Int, in text: NSString) -> Int {
        let index = min(index, text.length)
        var number = 0, start = 0
        while let next = end(ofLineAt: start, in: text), next <= index { number += 1; start = next }
        return number
    }

    /// Where a line starts, counted from 0, or the end of the text if it has
    /// fewer.
    public static func start(of line: Int, in text: NSString) -> Int {
        var start = 0
        for _ in 0..<max(line, 0) {
            guard let next = end(ofLineAt: start, in: text) else { return text.length }
            start = next
        }
        return start
    }

    /// Where the next line starts. Nil on the last.
    private static func end(ofLineAt index: Int, in text: NSString) -> Int? {
        let found = text.range(of: "\n", options: .literal, range: NSRange(location: index, length: text.length - index))
        return found.location == NSNotFound ? nil : found.upperBound
    }

    private static func contents(from start: Int, to next: Int?, in text: NSString) -> NSRange {
        var end = next.map { $0 - 1 } ?? text.length
        if next != nil, end > start, text.character(at: end - 1) == 0x0D { end -= 1 }
        return NSRange(location: start, length: end - start)
    }
}

/// The start of fenced code in Markdown, and what ends it.
struct CodeFence {
    let marker: Character
    let count: Int
    /// What follows it: the language, mostly.
    let info: String
    var language: String? { info.isEmpty ? nil : info }

    /// Nil if the line doesn't start code. ` ```this``` ` is code in a line.
    init?(opening line: some StringProtocol) {
        let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = line.first, first == "`" || first == "~" else { return nil }
        let count = line.prefix { $0 == first }.count
        let info = line.dropFirst(count).trimmingCharacters(in: .whitespaces)
        guard count >= 3, first == "~" || !info.contains("`") else { return nil }
        (marker, self.count, self.info) = (first, count, info)
    }

    /// Whether a line is only the same marker, at least as long.
    func isClosed(by line: some StringProtocol) -> Bool {
        let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return line.count >= count && line.allSatisfy { $0 == marker }
    }
}

enum FrontMatter {
    /// The number of its lines at the start of a note, with those around it.
    /// None if nothing ends it: then `---` is a line across the page.
    static func count(in lines: some Collection<some StringProtocol>) -> Int {
        guard lines.first?.trimmingCharacters(in: .whitespacesAndNewlines) == "---" else { return 0 }
        for (i, line) in lines.enumerated().dropFirst() where line.hasPrefix("---") || line.hasPrefix("...") {
            if ["---", "..."].contains(line.trimmingCharacters(in: .whitespacesAndNewlines)) { return i + 1 }
        }
        return 0
    }
}
