import Foundation

extension String {
    /// Whether a file with one is the same as with the other. `==` also takes
    /// an é for an e with an accent after it.
    public func isExactly(_ other: String) -> Bool {
        var (a, b) = (self, other)
        return a.withUTF8 { a in b.withUTF8 { b in a.count == b.count && (a.isEmpty || memcmp(a.baseAddress!, b.baseAddress!, a.count) == 0) } }
    }
}

/// A text file's text, and how it's written, so that it can be saved the
/// same way.
public struct TextFile: Equatable, Sendable {
    public enum Encoding: Equatable, Sendable {
        case utf8
        /// With the mark some Windows apps put first.
        case markedUTF8
        case utf16LittleEndian, utf16BigEndian
        /// None of those. It's read as Latin-1, so that there's something to
        /// see, but some of it may be wrong.
        case unknown
    }

    public var text: String
    public var encoding: Encoding

    public init(text: String, encoding: Encoding) {
        self.text = text
        self.encoding = encoding
    }

    private static let marks: [(Encoding, [UInt8], String.Encoding)] = [
        (.markedUTF8, [0xEF, 0xBB, 0xBF], .utf8), (.utf16LittleEndian, [0xFF, 0xFE], .utf16LittleEndian), (.utf16BigEndian, [0xFE, 0xFF], .utf16BigEndian),
    ]

    public init(_ data: Data) {
        for (encoding, mark, foundation) in Self.marks where data.starts(with: mark) {
            // Half a character at the end would be dropped without a word.
            if foundation != .utf8, data.count % 2 != 0 { break }
            guard let text = String(data: Data(data.dropFirst(mark.count)), encoding: foundation) else { break }
            (self.text, self.encoding) = (text, encoding)
            return
        }
        if let text = String(data: data, encoding: .utf8) { (self.text, encoding) = (text, .utf8) }
        else { (text, encoding) = (String(data: data, encoding: .isoLatin1) ?? "", .unknown) }
    }

    /// To write. An unknown encoding becomes UTF-8.
    public static func data(_ text: String, as encoding: Encoding) -> Data {
        guard let (_, mark, foundation) = marks.first(where: { $0.0 == encoding }) else { return Data(text.utf8) }
        return Data(mark) + (text.data(using: foundation) ?? Data(text.utf8))
    }

    public enum Contents: Equatable, Sendable {
        case text(TextFile)
        /// There's no such file.
        case missing
        /// It's there, but can't be read (now).
        case unreadable
    }

    public static func read(_ url: URL) -> Contents {
        do { return .text(TextFile(try Data(contentsOf: url))) } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return .missing
        } catch { return .unreadable }
    }

    /// The text of a file, if it can be read.
    public static func text(of url: URL) -> String? {
        if case .text(let file) = read(url) { file.text } else { nil }
    }
}
