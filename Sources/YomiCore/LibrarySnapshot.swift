import Foundation

/// All the open notes folders at one moment, in the order they're shown.
public struct LibrarySnapshot: Sendable {
    public struct Folder: Sendable {
        /// What it goes by, unlike the others' names.
        public let name: String
        public let color: FolderColor
        public let content: FolderSnapshot

        public init(name: String, color: FolderColor = .blue, content: FolderSnapshot) {
            self.name = name
            self.color = color
            self.content = content
        }
    }

    public let folders: [Folder]
    public let entries: [NoteEntry]
    /// Full text of notes by `NoteEntry.id`.
    public let texts: [String: String]
    /// The text in pictures and PDFs, likewise.
    public let fileTexts: [String: FileText]
    /// Full paths of what's pinned: see `Pins`.
    public let pinnedInList: Set<String>
    public let pinnedInFolders: Set<String>

    public init(_ folders: [Folder]) {
        self.folders = folders
        entries = folders.count == 1 ? folders[0].content.entries : folders.flatMap(\.content.entries)
        texts = folders.dropFirst().reduce(into: folders.first?.content.texts ?? [:]) { texts, folder in
            texts.merge(folder.content.texts) { a, _ in a }
        }
        fileTexts = folders.dropFirst().reduce(into: folders.first?.content.fileTexts ?? [:]) { texts, folder in
            texts.merge(folder.content.fileTexts) { a, _ in a }
        }
        func paths(_ pins: (Pins) -> Set<String>) -> Set<String> {
            Set(folders.flatMap { folder in pins(folder.content.pins).map { folder.content.root.path + "/" + $0 } })
        }
        pinnedInList = paths(\.inList)
        pinnedInFolders = paths(\.inFolders)
    }

    /// All there is to search in a file.
    public func searchableText(of id: String) -> String? { texts[id] ?? fileTexts[id]?.text }

    public func folder(of entry: NoteEntry) -> Folder? { folders.first { $0.content.root.path == entry.rootPath } }

    /// The folder a note is in, as shown: starting with the notes folder's
    /// name if there are several.
    public func place(of entry: NoteEntry) -> String {
        guard folders.count > 1, let folder = folder(of: entry) else { return entry.folderPath }
        return entry.folderPath.isEmpty ? folder.name : folder.name + "/" + entry.folderPath
    }

    /// The colour of the notes folder a note is in, if there are several.
    public func color(of entry: NoteEntry) -> FolderColor? { folders.count > 1 ? folder(of: entry)?.color : nil }

    /// The notes in one notes folder, by its path, or in all of them.
    public func entries(in root: String?) -> [NoteEntry] {
        guard let root else { return entries }
        return folders.first { $0.content.root.path == root }?.content.entries ?? []
    }

    /// Names for notes folders: their own, with the folder they're in when
    /// two have the same, or a number when that's no help either.
    public static func names(for roots: [URL]) -> [String] {
        let plain = roots.map(\.lastPathComponent)
        func isTaken(_ name: String, in names: [String]) -> Bool { names.filter { $0.lowercased() == name.lowercased() }.count > 1 }
        var names = zip(roots, plain).map { root, name in
            isTaken(name, in: plain) ? "\(name) (\(root.deletingLastPathComponent().lastPathComponent))" : name
        }
        for i in names.indices {
            let base = names[i]
            var n = 2
            while names[..<i].contains(where: { $0.lowercased() == names[i].lowercased() }) {
                names[i] = "\(base) \(n)"
                n += 1
            }
        }
        return names
    }
}
