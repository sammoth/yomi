import Foundation

/// Panes and tabs, to put back when the notes folder is opened again.
public indirect enum SavedLayout: Codable, Equatable, Sendable {
    case pane(Pane)
    case split(Split)

    public struct Split: Codable, Equatable, Sendable {
        /// One pane above the other, not side by side.
        public var isStacked: Bool
        /// The first pane's share, 0 to 1.
        public var position: Double
        public var first, second: SavedLayout

        public init(isStacked: Bool, position: Double, first: SavedLayout, second: SavedLayout) {
            self.isStacked = isStacked
            self.position = position
            self.first = first
            self.second = second
        }
    }

    public struct Pane: Codable, Equatable, Sendable {
        public var tabs: [Tab]
        public var selected: Int
        public var isFocused: Bool

        public init(tabs: [Tab], selected: Int, isFocused: Bool) {
            self.tabs = tabs
            self.selected = selected
            self.isFocused = isFocused
        }
    }

    public struct Tab: Codable, Equatable, Sendable {
        /// From the notes folder.
        public var path: String
        public var isNeovim: Bool
        public var place: Place?

        public init(path: String, isNeovim: Bool = false, place: Place? = nil) {
            self.path = path
            self.isNeovim = isNeovim
            self.place = place
        }
    }

    /// Where in a note: a line and byte column, and how far down the view.
    public struct Place: Codable, Equatable, Sendable {
        public var line, column: Int
        public var fraction: Double

        public init(line: Int, column: Int, fraction: Double) {
            self.line = line
            self.column = column
            self.fraction = fraction
        }
    }

    /// Without the tabs that fail `keep`, and the panes that leaves empty.
    /// Nil if nothing is left.
    public func filtered(_ keep: (Tab) -> Bool) -> SavedLayout? {
        switch self {
        case .pane(var pane):
            let selected = pane.tabs.indices.contains(pane.selected) ? pane.tabs[...pane.selected].filter(keep).count - 1 : 0
            let selectedKept = pane.tabs.indices.contains(pane.selected) && keep(pane.tabs[pane.selected])
            pane.tabs = pane.tabs.filter(keep)
            guard !pane.tabs.isEmpty else { return nil }
            // Its place goes to the tab after it.
            pane.selected = min(max(selectedKept ? selected : selected + 1, 0), pane.tabs.count - 1)
            return .pane(pane)
        case .split(var split):
            guard let first = split.first.filtered(keep) else { return split.second.filtered(keep) }
            guard let second = split.second.filtered(keep) else { return first }
            split.first = first
            split.second = second
            return .split(split)
        }
    }
}
