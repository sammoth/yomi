import Foundation

/// The one replacement that turns an old text into a new one, in UTF-16
/// offsets (what text views use): `range` of the old text became `replacement`.
public struct TextChange: Equatable, Sendable {
    public let range: NSRange
    public let replacement: String

    public init(range: NSRange, replacement: String) {
        self.range = range
        self.replacement = replacement
    }

    /// The smallest change between two texts (what's left between their
    /// common start and common end), nil when they're equal. Never splits a
    /// surrogate pair.
    public static func between(_ old: String, _ new: String) -> TextChange? {
        let a = Array(old.utf16), b = Array(new.utf16)
        let shorter = min(a.count, b.count)
        var start = 0
        while start < shorter, a[start] == b[start] { start += 1 }
        if start == a.count, start == b.count { return nil }
        if start > 0, UTF16.isLeadSurrogate(a[start - 1]) { start -= 1 }
        var end = 0
        while end < shorter - start, a[a.count - 1 - end] == b[b.count - 1 - end] { end += 1 }
        if end > 0, UTF16.isTrailSurrogate(a[a.count - end]) { end -= 1 }
        return TextChange(range: NSRange(location: start, length: a.count - start - end),
                          replacement: String(decoding: b[start..<(b.count - end)], as: UTF16.self))
    }

    /// Where a selection in the old text ends up in the new one: text after
    /// the change moves with it, a caret at the change stays before what was
    /// inserted, and an end inside replaced text goes to the nearest edge.
    public func map(_ selection: NSRange) -> NSRange {
        let start = map(selection.location)
        return NSRange(location: start, length: max(0, map(selection.upperBound) - start))
    }

    private func map(_ offset: Int) -> Int {
        let length = (replacement as NSString).length
        if offset <= range.location { return offset }
        if offset >= range.upperBound { return offset + length - range.length }
        return min(offset, range.location + length)
    }
}
