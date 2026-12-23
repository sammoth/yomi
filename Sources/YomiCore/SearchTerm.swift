import Foundation

/// One thing to find.
public struct SearchTerm: Sendable, Equatable {
    public enum Kind: Sendable { case exact, fuzzy, regex }

    public var text: String
    public var kind: Kind

    public init(_ text: String, _ kind: Kind = .exact) {
        self.text = text
        self.kind = kind
    }

    /// The terms in a query, with spaces between them:
    ///
    ///     word        as typed, or allowing for typos if `fuzzy`
    ///     ~word       allowing for typos
    ///     /a.*b c/    a regular expression; `\/` is a slash in one
    ///     "a phrase"  as typed, whatever is in it
    ///
    /// Slashes and tildes that don't fit that are ordinary characters, as in
    /// `/usr/bin`, `~/Notes` and `~5`. So is the start of an expression
    /// until its end has been typed.
    public static func parse(_ query: String, fuzzy: Bool = false) -> [SearchTerm] {
        var terms: [SearchTerm] = []
        var rest = Substring(query)
        while true {
            rest = rest.drop(while: \.isWhitespace)
            guard let first = rest.first else { return terms }
            if first == "\"" {
                let phrase = rest.dropFirst().prefix { $0 != "\"" }
                rest = rest[phrase.endIndex...].dropFirst()
                if phrase.contains(where: { !$0.isWhitespace }) { terms.append(.init(String(phrase))) }
            } else if first == "/", let end = endOfRegex(rest) {
                terms.append(.init(String(rest[rest.index(after: rest.startIndex)..<end]), .regex))
                rest = rest[rest.index(after: end)...]
            } else {
                // A quote in the middle starts a phrase.
                var word = rest.prefix { !$0.isWhitespace && $0 != "\"" }
                rest = rest[word.endIndex...]
                // A phrase is always as typed.
                if word == "~", rest.first == "\"" { continue }
                var kind = fuzzy ? Kind.fuzzy : .exact
                if first == "~" {
                    let isMarker = word.dropFirst().first?.isLetter == true
                    if isMarker { word = word.dropFirst() }
                    kind = isMarker ? .fuzzy : .exact
                }
                terms.append(.init(String(word), kind))
            }
        }
    }

    /// The slash that ends the regular expression `text` starts with: one
    /// with a space or nothing after it.
    private static func endOfRegex(_ text: Substring) -> Substring.Index? {
        var i = text.index(after: text.startIndex)
        guard i < text.endIndex, text[i] != "/", !text[i].isWhitespace else { return nil }
        while i < text.endIndex {
            let next = text.index(after: i)
            if text[i] == "\\" {
                guard next < text.endIndex else { return nil }
                i = text.index(after: next)
                continue
            }
            if text[i] == "/", next == text.endIndex || text[next].isWhitespace { return i }
            i = next
        }
        return nil
    }
}
