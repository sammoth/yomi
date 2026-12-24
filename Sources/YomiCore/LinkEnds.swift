import Foundation

/// The hidden ends in a note's text, `|…` in `[[Name|…]]`, and what tells the
/// text without them from any other. For every change to a note, so it's one
/// pass over the bytes, without making the text anew.
public struct LinkEnds: Equatable, Sendable {
    /// Of the text as it shows.
    public let key: Int
    /// One for each link, in order; nil for one without.
    public let ends: [String?]

    /// `text` is as it's saved. Links are those of the engine's
    /// `WikiLinkService.storagePattern`.
    public init(in text: String) {
        var text = text
        (key, ends) = text.withUTF8 { bytes in
            var shown: [UInt8] = []
            shown.reserveCapacity(bytes.count)
            var ends: [String?] = []
            /// Up to where it's in `shown`, and where to look on from.
            var copied = 0, next = 0
            while let open = bytes[next...].firstIndex(of: UInt8(ascii: "[")) {
                guard let end = Self.end(ofLinkAt: open, in: bytes) else { next = open + 1; continue }
                ends.append(end.isEmpty ? nil : String(decoding: bytes[end], as: UTF8.self))
                if !end.isEmpty {
                    shown += bytes[copied..<(end.lowerBound - 1)]
                    copied = end.upperBound
                }
                next = end.upperBound + 2
            }
            shown += bytes[copied...]
            return (Self.key(of: shown), ends)
        }
    }

    /// The key of a text that's as it shows already.
    public static func key(ofShown text: String) -> Int { key(of: Array(text.utf8)) }

    private static func key(of bytes: [UInt8]) -> Int {
        var hasher = Hasher()
        bytes.withUnsafeBytes { hasher.combine(bytes: $0) }
        return hasher.finalize()
    }

    /// What's after the `|` of the link that starts here; if it has none, the
    /// empty range before the `]]`.
    private static func end(ofLinkAt open: Int, in bytes: UnsafeBufferPointer<UInt8>) -> Range<Int>? {
        func isClosed(at i: Int) -> Bool { i + 1 < bytes.count && bytes[i] == UInt8(ascii: "]") && bytes[i + 1] == UInt8(ascii: "]") }
        guard open + 1 < bytes.count, bytes[open + 1] == UInt8(ascii: "[") else { return nil }
        var bar: Int?
        for i in (open + 2)..<max(open + 2, bytes.count) {
            switch bytes[i] {
            case UInt8(ascii: "\n"), UInt8(ascii: "\r"): return nil
            case UInt8(ascii: "|"): if bar == nil { bar = i }
            case UInt8(ascii: "]"):
                guard isClosed(at: i), bar != i - 1 else { return nil }
                return (bar.map { $0 + 1 } ?? i)..<i
            default: break
            }
        }
        return nil
    }
}
