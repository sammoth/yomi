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
        /// From the notes folder. Empty for a search.
        public var path: String
        /// The notes folder it or `searchNote` is in, when there are several.
        /// For a search without a note, the only one it covers.
        public var root: String?
        /// What a search tab searches for.
        public var search: String?
        /// How, unless it's for words, and in which note, if only one.
        public var searchMode: SearchQuery.Mode?
        public var searchNote: String?
        public var isNeovim: Bool
        public var place: Place?
        /// The tab has a diagram of the note on the canvas.
        public var diagram: Diagram?

        public init(path: String, isNeovim: Bool = false, place: Place? = nil) {
            self.path = path
            self.isNeovim = isNeovim
            self.place = place
        }

        public init(search: SearchQuery) {
            self.init(path: "")
            self.search = search.text
            searchMode = search.mode == .words ? nil : search.mode
            searchNote = search.note
            root = search.folder
        }

        /// The search, in a search tab.
        public var query: SearchQuery? { search.map { .init($0, mode: searchMode ?? .words, note: searchNote, folder: searchNote == nil ? root : nil) } }
    }

    /// One of a note's diagrams: its code, as a number, and which it was.
    public struct Diagram: Codable, Equatable, Sendable {
        public var fingerprint: String
        public var index: Int

        public init(fingerprint: String, index: Int) {
            self.fingerprint = fingerprint
            self.index = index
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

/// A window, to open again with its notes folder.
public struct SavedWindow: Codable, Equatable, Sendable {
    /// Nil with no files open.
    public var layout: SavedLayout?
    /// As AppKit describes it, with the screen it was on.
    public var frame: String?
    public var sidebarWidth: Double?
    public var isSidebarHidden: Bool
    /// The sidebar shows folders, not the list of notes.
    public var showsFolders: Bool
    /// The only notes folder whose notes the list shows, by its path.
    public var listedFolder: String?
    /// Of the panel at the right; nil while it's hidden.
    public var panelWidth: Double?
    /// It shows backlinks, not the history.
    public var showsBacklinks: Bool?
    /// Nil if it hasn't been shown.
    public var folderTree: FolderTree?

    enum CodingKeys: String, CodingKey {
        case layout, frame, sidebarWidth, isSidebarHidden, showsFolders, listedFolder, folderTree, showsBacklinks
        // It had only the history at first.
        case panelWidth = "historyWidth"
    }

    /// How the sidebar's folders were left.
    public struct FolderTree: Codable, Equatable, Sendable {
        /// Paths of the folders that are open, also in ones that aren't.
        public var open: [String]
        /// How far down it's scrolled.
        public var scroll: Double

        public init(open: [String], scroll: Double = 0) {
            self.open = open
            self.scroll = scroll
        }
    }

    public init(layout: SavedLayout?, frame: String? = nil, sidebarWidth: Double? = nil, isSidebarHidden: Bool = false, showsFolders: Bool = false, listedFolder: String? = nil, panelWidth: Double? = nil, showsBacklinks: Bool? = nil, folderTree: FolderTree? = nil) {
        self.layout = layout
        self.frame = frame
        self.sidebarWidth = sidebarWidth
        self.isSidebarHidden = isSidebarHidden
        self.showsFolders = showsFolders
        self.listedFolder = listedFolder
        self.panelWidth = panelWidth
        self.showsBacklinks = showsBacklinks
        self.folderTree = folderTree
    }

    /// The windows saved for a folder, back to front. Before there could be
    /// several, only the panes were saved.
    public static func decode(_ data: Data) -> [SavedWindow] {
        if let windows = try? JSONDecoder().decode([SavedWindow].self, from: data) { return windows }
        return (try? JSONDecoder().decode(SavedLayout.self, from: data)).map { [.init(layout: $0)] } ?? []
    }
}
