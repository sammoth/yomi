import AppKit
import MarkdownEngine
import YomiCore

/// Links in one note, for the engine: see `NoteLinks` for where they go.
/// The id the engine stores is the file's path, so `[[Plan]]` is saved as
/// `[[Plan|Work/Plan.md]]` and shown as `[[Plan]]`.
struct WorkspaceWikiLinkResolver: WikiLinkResolver {
    private let links: NoteLinks
    private let version: Int
    /// Folder of the open note, relative to the root (`""` at the root).
    private let noteFolder: String
    /// Its id.
    private let note: String?

    /// `root` is the notes folder of the note with the links.
    init(snapshot: LibrarySnapshot?, root: URL?, noteFolder: String, note: URL?, version: Int) {
        links = NoteLinks(snapshot: snapshot, root: root)
        self.noteFolder = noteFolder
        self.note = note.flatMap { [links] in links.id(forPath: NotesFolder.resolved($0).path) }
        self.version = version
    }

    func resolve(displayName: String, range: NSRange) -> WikiLinkResolution? {
        links.target(of: displayName, from: noteFolder, note: note).map { WikiLinkResolution(id: $0.id + ($0.fragment.map { "#" + $0 } ?? ""), exists: true) }
    }

    /// The file a link goes to, and where in it.
    func target(of link: String) -> (url: URL, place: NotePlace?)? {
        guard let target = links.target(of: link, from: noteFolder, note: note), let url = links.url(forID: target.id) else { return nil }
        return (url, target.fragment.flatMap { NotePlace(fragment: $0, isEscaped: false) })
    }

    /// The file the path in `[text](path)` goes to.
    func target(ofDestination destination: String) -> URL? { links.url(forDestination: destination, from: noteFolder) }

    /// `[[…]]` for a file, by its name if that finds it, else by its path.
    /// One in another notes folder always has that folder's name.
    func link(to file: URL, in root: URL?) -> String {
        // A file just copied in isn't in the snapshot yet.
        let path = links.id(forPath: NotesFolder.resolved(file).path) ?? root.map { MarkdownLink.relativePath(of: file, from: $0) } ?? file.lastPathComponent
        let isElsewhere = root.map { MarkdownLink.relativePath(of: file, from: $0).hasPrefix("../") } ?? false
        let isMarkdown = NoteKind(url: URL(fileURLWithPath: path)) == .markdown
        let full = isMarkdown ? (path as NSString).deletingPathExtension : path
        let name = (full as NSString).lastPathComponent
        let found = links.id(for: name, from: noteFolder)
        return !isElsewhere && (found == path || found == nil) ? "[[\(name)]]" : "[[\(full)]]"
    }

    /// Only ids this resolver issued map back to a name; anything else after
    /// a `|` (an alias, the width in `![[photo.png|200]]`) stays as typed.
    func name(forID id: String) -> String? { links.name(forID: id) }

    func fingerprint() -> AnyHashable { version }
}

/// Images by path relative to the note, then to the root, then by file name
/// anywhere under the root (for `![[photo.png]]`). Diagram files are drawn. Remote URLs aren't loaded.
struct WorkspaceImageProvider: EmbeddedImageProvider {
    let noteFolder: URL
    let root: URL
    /// lowercased file name → absolute path
    let byName: [String: String]
    let version: Int
    /// Changes when the engine is to fit them to the text's width again.
    let fitting: Int
    let diagrams: NoteDiagrams

    init(noteFolder: URL, root: URL, snapshot: LibrarySnapshot?, version: Int, fitting: Int, diagrams: NoteDiagrams) {
        self.diagrams = diagrams
        self.fitting = fitting
        self.noteFolder = noteFolder
        self.root = root
        var byName: [String: String] = [:]
        let entries = snapshot?.entries ?? []
        // The note's own notes folder first.
        for entry in entries.filter({ $0.rootPath == root.path }) + entries.filter({ $0.rootPath != root.path }) where entry.kind == .image || entry.kind == .diagram {
            let key = entry.url.lastPathComponent.lowercased()
            byName[key] = byName[key] ?? entry.url.path
        }
        self.byName = byName
        self.version = version
    }

    func image(for request: EmbeddedImageRequest) -> NSImage? {
        let name = request.name.trimmingCharacters(in: .whitespaces)
        if name.hasPrefix("http://") || name.hasPrefix("https://") { return nil }
        if let url = URL(string: name), url.isFileURL { return load(url) }

        let path = name.removingPercentEncoding ?? name
        let candidates: [URL] = path.hasPrefix("/")
            ? [URL(fileURLWithPath: path)]
            : [noteFolder.appendingPathComponent(path), root.appendingPathComponent(path)]
        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            return load(url)
        }
        if let found = byName[(path as NSString).lastPathComponent.lowercased()] {
            return load(URL(fileURLWithPath: found))
        }
        return nil
    }

    private func load(_ url: URL) -> NSImage? {
        NoteKind(url: url) == .diagram ? diagrams.picture(of: url) : NSImage(contentsOf: url)
    }

    func fingerprint() -> AnyHashable { [noteFolder.path, String(version), String(fitting)] }
}
