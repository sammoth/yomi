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

    /// `links` are those from the notes folder of the note.
    init(links: NoteLinks, noteFolder: String, note: URL?, version: Int) {
        self.links = links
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

    /// What to write for a link to a file.
    func link(to file: URL) -> String { links.link(to: NotesFolder.resolved(file), from: noteFolder) }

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
    /// The screen's pixels to a point.
    let scale: CGFloat

    init(noteFolder: URL, root: URL, snapshot: LibrarySnapshot?, version: Int, fitting: Int, diagrams: NoteDiagrams, scale: CGFloat) {
        self.scale = scale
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

    func image(for request: EmbeddedImageRequest) -> NSImage? { file(for: request.name).flatMap(load) }

    /// The file an image in the note is from.
    func file(for name: String) -> URL? {
        let name = name.trimmingCharacters(in: .whitespaces)
        if name.hasPrefix("http://") || name.hasPrefix("https://") { return nil }
        if let url = URL(string: name), url.isFileURL { return url }

        let path = name.removingPercentEncoding ?? name
        let candidates: [URL] = path.hasPrefix("/")
            ? [URL(fileURLWithPath: path)]
            : [noteFolder.appendingPathComponent(path), root.appendingPathComponent(path)]
        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        if let found = byName[(path as NSString).lastPathComponent.lowercased()] {
            return URL(fileURLWithPath: found)
        }
        return nil
    }

    private func load(_ url: URL) -> NSImage? {
        if NoteKind(url: url) == .diagram { return diagrams.picture(of: url) }
        guard let image = NSImage(contentsOf: url) else { return nil }
        // By its pixels: files don't all say how dense they are.
        image.size = PictureSize.natural(of: image, scale: scale)
        return image
    }

    func fingerprint() -> AnyHashable { [noteFolder.path, String(version), String(fitting)] }
}
