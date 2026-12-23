import Foundation

/// Panes and tabs as they're typed for the `yomi layout` command, and as it
/// prints them. In short, `Plan.md#Next, Tasks.md | Log.txt / Ideas.md`: `|`
/// puts panes side by side, `/` between spaces one above the other, and `,`
/// makes tabs. Parentheses group, and quotes go around names with any of
/// these in them. As JSON, sizes and searches can be given too.
public indirect enum LayoutPlan: Equatable, Sendable {
    case pane(Pane)
    case split(Split)

    public struct Pane: Equatable, Sendable {
        public var tabs: [Tab]
        /// Counted from 1.
        public var selected: Int?
        public var isFocused = false

        public init(_ tabs: [Tab], selected: Int? = nil, isFocused: Bool = false) {
            self.tabs = tabs
            self.selected = selected
            self.isFocused = isFocused
        }
    }

    public struct Split: Equatable, Sendable {
        /// One above the other, not side by side.
        public var isStacked: Bool
        public var parts: [LayoutPlan]
        /// In proportion to each other. Nil for all the same.
        public var sizes: [Double]?

        public init(isStacked: Bool, _ parts: [LayoutPlan], sizes: [Double]? = nil) {
            self.isStacked = isStacked
            self.parts = parts
            self.sizes = sizes
        }
    }

    public struct Tab: Equatable, Sendable {
        /// See `NoteAddress`. In a search tab, the only note it searches.
        public var note: String?
        /// Counted from 1.
        public var line, column: Int?
        /// How far down the view that is, in percent.
        public var fromTop: Int?
        public var isNeovim = false
        public var search: String?
        public var mode: SearchQuery.Mode?
        /// The only notes folder that's searched, by its name.
        public var folder: String?

        public init(_ note: String? = nil) { self.note = note }
    }

    // MARK: Typed

    public init(_ text: String) throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("{") {
            do { self = try JSONDecoder().decode(LayoutPlan.self, from: Data(text.utf8)) } catch let error as DecodingError {
                throw CommandProblem("The layout\u{2019}s JSON isn\u{2019}t right: \(Self.message(error))")
            }
        } else {
            var parser = Parser(text: Array(text))
            self = try parser.layout()
        }
    }

    private static func message(_ error: DecodingError) -> String {
        switch error {
        case .dataCorrupted(let context), .keyNotFound(_, let context), .typeMismatch(_, let context), .valueNotFound(_, let context):
            let place = context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".").replacingOccurrences(of: ".[", with: "[")
            return (place.isEmpty ? "" : place + ": ") + context.debugDescription
        @unknown default: return error.localizedDescription
        }
    }

    private struct Parser {
        let text: [Character]
        var at = 0

        mutating func layout() throws -> LayoutPlan {
            let plan = try split(isStacked: false)
            if at < text.count { throw CommandProblem("The layout has a ) without a (.") }
            return plan
        }

        private mutating func split(isStacked: Bool) throws -> LayoutPlan {
            var parts: [LayoutPlan] = []
            repeat { parts.append(isStacked ? try part() : try split(isStacked: true)) } while take(isStacked ? "/" : "|")
            return parts.count == 1 ? parts[0] : .split(.init(isStacked: isStacked, parts))
        }

        private mutating func part() throws -> LayoutPlan {
            skipSpaces()
            if take("(") {
                let inner = try split(isStacked: false)
                guard take(")") else { throw CommandProblem("The layout has a ( without a ).") }
                skipSpaces()
                if at < text.count, !endsName(at) { throw CommandProblem("In the layout, there\u{2019}s something after a ) that needs a | or / before it.") }
                return inner
            }
            var tabs: [Tab] = []
            repeat { tabs.append(Tab(try name())) } while take(",")
            return .pane(.init(tabs))
        }

        private mutating func skipSpaces() { while at < text.count, text[at].isWhitespace { at += 1 } }

        private mutating func take(_ mark: Character) -> Bool {
            skipSpaces()
            guard at < text.count, text[at] == mark else { return false }
            at += 1
            return true
        }

        /// A `/` in a path has no spaces around it.
        private func endsName(_ i: Int) -> Bool {
            switch text[i] {
            case "|", ",", ")": true
            case "/": (i == 0 || text[i - 1].isWhitespace || text[i - 1] == ")") && (i + 1 == text.count || text[i + 1].isWhitespace)
            default: false
            }
        }

        private mutating func name() throws -> String {
            skipSpaces()
            var name = ""
            if at < text.count, text[at] == "\"" {
                guard let end = text[(at + 1)...].firstIndex(of: "\"") else { throw CommandProblem("The layout has a \" without another.") }
                name = String(text[(at + 1)..<end])
                at = end + 1
                // Such as "a, b.md":42.
            }
            // A name can have parentheses too.
            var open = 0
            while at < text.count, open > 0 && text[at] == ")" || !endsName(at) {
                if text[at] == "(" { open += 1 } else if text[at] == ")" { open -= 1 }
                name.append(text[at])
                at += 1
            }
            name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw CommandProblem("The layout has a place without a note.") }
            return name
        }
    }

    // MARK: Opened

    /// In the order `saved` asks for them.
    public var tabs: [Tab] {
        switch self {
        case .pane(let pane): pane.tabs
        case .split(let split): split.parts.flatMap(\.tabs)
        }
    }

    /// To open, once `tab` has found the note.
    public func saved(_ tab: (Tab) throws -> SavedLayout.Tab) rethrows -> SavedLayout {
        switch self {
        case .pane(let pane):
            return .pane(.init(tabs: try pane.tabs.map(tab), selected: (pane.selected ?? 1) - 1, isFocused: pane.isFocused))
        case .split(let split):
            var parts = try split.parts.map { try $0.saved(tab) }
            var sizes = split.sizes ?? parts.map { _ in 1 }
            // From the end, each beside all after it.
            var (rest, size) = (parts.removeLast(), sizes.removeLast())
            while let part = parts.popLast(), let its = sizes.popLast() {
                rest = .split(.init(isStacked: split.isStacked, position: its / (its + size), first: part, second: rest))
                size += its
            }
            return rest
        }
    }

    /// Of what's open. Tabs that `tab` has nothing for are left out.
    public init?(_ saved: SavedLayout, tab: (SavedLayout.Tab) -> Tab?) {
        switch saved {
        case .pane(let pane):
            let tabs = pane.tabs.enumerated().compactMap { i, its in tab(its).map { (i, $0) } }
            guard !tabs.isEmpty else { return nil }
            let selected = (tabs.firstIndex { $0.0 >= pane.selected } ?? tabs.count - 1) + 1
            self = .pane(.init(tabs.map(\.1), selected: tabs.count > 1 ? selected : nil, isFocused: pane.isFocused))
        case .split(let split):
            /// All in a row, with their shares.
            func parts(_ node: SavedLayout, _ share: Double) -> [(LayoutPlan, Double)] {
                if case .split(let inner) = node, inner.isStacked == split.isStacked {
                    return parts(inner.first, share * inner.position) + parts(inner.second, share * (1 - inner.position))
                }
                return LayoutPlan(node, tab: tab).map { [($0, share)] } ?? []
            }
            let all = parts(saved, 100)
            guard all.count > 1 else {
                guard let only = all.first else { return nil }
                self = only.0
                return
            }
            self = .split(.init(isStacked: split.isStacked, all.map(\.0), sizes: all.map { $0.1.rounded() }))
        }
    }
}

// MARK: As JSON

extension LayoutPlan: Codable {
    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(_ name: String) { stringValue = name }
        init?(stringValue: String) { self.init(stringValue) }
        init?(intValue: Int) { nil }
    }

    /// Mistyped names are told, not passed over.
    private static func container(_ decoder: Decoder, _ known: [String]) throws -> KeyedDecodingContainer<Key> {
        let container = try decoder.container(keyedBy: Key.self)
        if let extra = container.allKeys.map(\.stringValue).filter({ !known.contains($0) }).sorted().first {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "there\u{2019}s no \u{201C}\(extra)\u{201D} here, only \(known.joined(separator: ", "))."))
        }
        return container
    }

    private static func check(_ isRight: Bool, _ decoder: Decoder, _ message: String) throws {
        if !isRight { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: message)) }
    }

    public init(from decoder: Decoder) throws {
        let known = ["columns", "rows", "sizes", "tabs", "selected", "focused"]
        let container = try Self.container(decoder, known)
        let kinds = ["columns", "rows", "tabs"].filter { container.contains(Key($0)) }
        try Self.check(kinds.count == 1, decoder, "each part has one of columns, rows and tabs.")
        if kinds == ["tabs"] {
            let tabs = try container.decode([Tab].self, forKey: Key("tabs"))
            let selected = try container.decodeIfPresent(Int.self, forKey: Key("selected"))
            try Self.check(!tabs.isEmpty, decoder, "tabs is empty.")
            try Self.check(selected.map { (1...tabs.count).contains($0) } ?? true, decoder, "selected is a tab\u{2019}s number, from 1.")
            try Self.check(!container.contains(Key("sizes")), decoder, "sizes goes with columns or rows.")
            self = .pane(.init(tabs, selected: selected, isFocused: try container.decodeIfPresent(Bool.self, forKey: Key("focused")) ?? false))
        } else {
            let parts = try container.decode([LayoutPlan].self, forKey: Key(kinds[0]))
            let sizes = try container.decodeIfPresent([Double].self, forKey: Key("sizes"))
            try Self.check(!parts.isEmpty, decoder, "\(kinds[0]) is empty.")
            try Self.check(sizes.map { $0.count == parts.count && $0.allSatisfy { $0 > 0 } } ?? true, decoder, "sizes has a number above 0 for each of the \(kinds[0]).")
            for key in ["selected", "focused"] { try Self.check(!container.contains(Key(key)), decoder, "\(key) goes with tabs.") }
            self = parts.count == 1 ? parts[0] : .split(.init(isStacked: kinds == ["rows"], parts, sizes: sizes))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        switch self {
        case .pane(let pane):
            try container.encode(pane.tabs, forKey: Key("tabs"))
            try container.encodeIfPresent(pane.selected, forKey: Key("selected"))
            if pane.isFocused { try container.encode(true, forKey: Key("focused")) }
        case .split(let split):
            try container.encode(split.parts, forKey: Key(split.isStacked ? "rows" : "columns"))
            try container.encodeIfPresent(split.sizes, forKey: Key("sizes"))
        }
    }
}

extension LayoutPlan.Tab: Codable {
    private enum CodingKeys: String, CodingKey, CaseIterable { case note, line, column, fromTop, neovim, search, mode, folder }

    public init(from decoder: Decoder) throws {
        if let name = try? decoder.singleValueContainer().decode(String.self) {
            self.init(name)
            return
        }
        _ = try LayoutPlan.container(decoder, CodingKeys.allCases.map(\.stringValue))
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func check(_ isRight: Bool, _ message: String) throws { try LayoutPlan.check(isRight, decoder, message) }
        self.init(try container.decodeIfPresent(String.self, forKey: .note))
        line = try container.decodeIfPresent(Int.self, forKey: .line)
        column = try container.decodeIfPresent(Int.self, forKey: .column)
        fromTop = try container.decodeIfPresent(Int.self, forKey: .fromTop)
        isNeovim = try container.decodeIfPresent(Bool.self, forKey: .neovim) ?? false
        search = try container.decodeIfPresent(String.self, forKey: .search)
        mode = try container.decodeIfPresent(SearchQuery.Mode.self, forKey: .mode)
        folder = try container.decodeIfPresent(String.self, forKey: .folder)
        try check(note != nil || search != nil, "a tab has a note or a search.")
        try check(line ?? 1 > 0 && column ?? 1 > 0, "line and column are counted from 1.")
        try check(line != nil || column == nil && fromTop == nil, "column and fromTop go with line.")
        try check(fromTop.map { (0...100).contains($0) } ?? true, "fromTop is in percent.")
        if search != nil { try check(line == nil && !isNeovim, "line and neovim don\u{2019}t go with search.") } else { try check(mode == nil && folder == nil, "mode and folder go with search.") }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(note, forKey: .note)
        try container.encodeIfPresent(line, forKey: .line)
        try container.encodeIfPresent(column, forKey: .column)
        try container.encodeIfPresent(fromTop, forKey: .fromTop)
        if isNeovim { try container.encode(true, forKey: .neovim) }
        try container.encodeIfPresent(search, forKey: .search)
        try container.encodeIfPresent(mode, forKey: .mode)
        try container.encodeIfPresent(folder, forKey: .folder)
    }
}
