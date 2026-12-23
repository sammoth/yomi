import AppKit
import MarkdownEngine
import YomiCore

/// `[[Name]]` resolves to a markdown note called `Name` (case-insensitive):
/// one in the same folder as the open note first, else the shallowest, then
/// alphabetically first, anywhere under the root. `[[Folder/Name]]` resolves
/// by path from the root. Notes in other notes folders come after all of
/// those, by name or as `[[Work/Folder/Name]]` with the notes folder's name.
/// The id the engine stores is the note's path like that, so `[[Plan]]` is saved as
/// `[[Plan|Work/Plan.md]]` and shown as `[[Plan]]`.
///
/// Other files resolve by their name with its extension (`[[Budget.pdf]]`),
/// the note's own attachments first.
struct WorkspaceWikiLinkResolver: WikiLinkResolver {
    /// lowercased stem or relative path without extension → relative path
    let notes: [String: String]
    /// id → stem, for mapping ids back to names
    let names: [String: String]
    /// id → where it is
    let urls: [String: URL]
    /// Full path → id
    private let ids: [String: String]
    let version: Int
    /// Folder of the open note, relative to the root (`""` at the root).
    let noteFolder: String

    /// `root` is the notes folder of the note with the links.
    init(snapshot: LibrarySnapshot?, root: URL?, noteFolder: String, version: Int) {
        self.noteFolder = noteFolder
        var notes: [String: String] = [:]
        var names: [String: String] = [:]
        var urls: [String: URL] = [:]
        var ids: [String: String] = [:]
        // What's there already stays: the note's own folder goes first.
        func add(_ entries: [NoteEntry], prefix: String) {
            // Shallower paths win when two notes share a name.
            let entries = entries.map { (entry: $0, id: prefix + $0.relativePath, depth: $0.relativePath.split(separator: "/").count) }
                .sorted { ($0.depth, $0.id) < ($1.depth, $1.id) }
                .filter { urls[$0.id] == nil }
            for (entry, id, _) in entries {
                urls[id] = entry.url
                ids[entry.id] = id
                notes[id.lowercased()] = notes[id.lowercased()] ?? id
            }
            for (entry, id, _) in entries where entry.kind != .markdown {
                let name = entry.url.lastPathComponent
                notes[name.lowercased()] = notes[name.lowercased()] ?? id
                names[id] = name
            }
            for (entry, id, _) in entries where entry.kind == .markdown {
                let withoutExt = String(id.dropLast(entry.url.pathExtension.count + 1))
                notes[withoutExt.lowercased()] = notes[withoutExt.lowercased()] ?? id
                notes[entry.stem.lowercased()] = notes[entry.stem.lowercased()] ?? id
                names[id] = entry.stem
            }
        }
        let folders = snapshot?.folders ?? []
        for folder in folders where folder.content.root == root { add(folder.content.entries, prefix: "") }
        for folder in folders where folder.content.root != root { add(folder.content.entries, prefix: folder.name + "/") }
        self.notes = notes
        self.names = names
        self.urls = urls
        self.ids = ids
        self.version = version
    }

    func resolve(displayName: String, range: NSRange) -> WikiLinkResolution? {
        let key = displayName.trimmingCharacters(in: .whitespaces).lowercased()
        let folder = noteFolder.isEmpty ? "" : noteFolder.lowercased() + "/"
        let nearby = key.contains("/") ? nil : notes[folder + key] ?? notes[folder + Workspace.attachmentsFolder + "/" + key]
        // An RTF note becomes RTFD when it gets an image.
        guard let path = nearby ?? notes[key] else {
            return key.hasSuffix(".rtf") ? resolve(displayName: key + "d", range: range) : nil
        }
        return WikiLinkResolution(id: path, exists: true)
    }

    /// `[[…]]` for a file, by its name if that finds it, else by its path.
    /// One in another notes folder always has that folder's name.
    func link(to file: URL, in root: URL?) -> String {
        // A file just copied in isn't in the snapshot yet.
        let path = ids[NotesFolder.resolved(file).path] ?? root.map { MarkdownLink.relativePath(of: file, from: $0) } ?? file.lastPathComponent
        let isElsewhere = root.map { MarkdownLink.relativePath(of: file, from: $0).hasPrefix("../") } ?? false
        let isMarkdown = NoteKind(url: URL(fileURLWithPath: path)) == .markdown
        let full = isMarkdown ? (path as NSString).deletingPathExtension : path
        let name = (full as NSString).lastPathComponent
        let found = resolve(displayName: name, range: NSRange())?.id
        return !isElsewhere && (found == path || found == nil) ? "[[\(name)]]" : "[[\(full)]]"
    }

    /// Only ids this resolver issued map back to a name; anything else after
    /// a `|` (an alias, the width in `![[photo.png|200]]`) stays as typed.
    func name(forID id: String) -> String? { names[id] }

    func fingerprint() -> AnyHashable { version }
}

/// Images by path relative to the note, then to the root, then by file name
/// anywhere under the root (for `![[photo.png]]`). Remote URLs aren't loaded.
struct WorkspaceImageProvider: EmbeddedImageProvider {
    let noteFolder: URL
    let root: URL
    /// lowercased file name → absolute path
    let byName: [String: String]
    let version: Int
    /// Changes when the engine is to fit them to the text's width again.
    let fitting: Int

    init(noteFolder: URL, root: URL, snapshot: LibrarySnapshot?, version: Int, fitting: Int) {
        self.fitting = fitting
        self.noteFolder = noteFolder
        self.root = root
        var byName: [String: String] = [:]
        let entries = snapshot?.entries ?? []
        // The note's own notes folder first.
        for entry in entries.filter({ $0.rootPath == root.path }) + entries.filter({ $0.rootPath != root.path }) where entry.kind == .image {
            let key = entry.url.lastPathComponent.lowercased()
            byName[key] = byName[key] ?? entry.url.path
        }
        self.byName = byName
        self.version = version
    }

    func image(for request: EmbeddedImageRequest) -> NSImage? {
        let name = request.name.trimmingCharacters(in: .whitespaces)
        if name.hasPrefix("http://") || name.hasPrefix("https://") { return nil }
        if let url = URL(string: name), url.isFileURL { return NSImage(contentsOf: url) }

        let path = name.removingPercentEncoding ?? name
        let candidates: [URL] = path.hasPrefix("/")
            ? [URL(fileURLWithPath: path)]
            : [noteFolder.appendingPathComponent(path), root.appendingPathComponent(path)]
        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            return NSImage(contentsOf: url)
        }
        if let found = byName[(path as NSString).lastPathComponent.lowercased()] {
            return NSImage(contentsOfFile: found)
        }
        return nil
    }

    func fingerprint() -> AnyHashable { [noteFolder.path, String(version), String(fitting)] }
}
