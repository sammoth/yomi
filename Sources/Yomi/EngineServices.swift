import AppKit
import MarkdownEngine
import YomiCore

/// `[[Name]]` resolves to a markdown note called `Name` (case-insensitive):
/// one in the same folder as the open note first, else the shallowest, then
/// alphabetically first, anywhere under the root. `[[Folder/Name]]` resolves
/// by path from the root. The id
/// the engine stores is the note's relative path, so `[[Plan]]` is saved as
/// `[[Plan|Work/Plan.md]]` and shown as `[[Plan]]`.
///
/// Other files resolve by their name with its extension (`[[Budget.pdf]]`),
/// the note's own attachments first.
struct WorkspaceWikiLinkResolver: WikiLinkResolver {
    /// lowercased stem or relative path without extension → relative path
    let notes: [String: String]
    /// relative path → stem, for mapping ids back to names
    let names: [String: String]
    let version: Int
    /// Folder of the open note, relative to the root (`""` at the root).
    let noteFolder: String

    init(snapshot: FolderSnapshot?, noteFolder: String, version: Int) {
        self.noteFolder = noteFolder
        var notes: [String: String] = [:]
        var names: [String: String] = [:]
        // Shallower paths win when two notes share a name.
        let entries = (snapshot?.entries ?? [])
            .sorted { ($0.relativePath.split(separator: "/").count, $0.relativePath) < ($1.relativePath.split(separator: "/").count, $1.relativePath) }
        for entry in entries where entry.kind != .markdown {
            let name = entry.url.lastPathComponent
            notes[name.lowercased()] = notes[name.lowercased()] ?? entry.relativePath
            notes[entry.relativePath.lowercased()] = entry.relativePath
            names[entry.relativePath] = name
        }
        for entry in entries where entry.kind == .markdown {
            let withoutExt = String(entry.relativePath.dropLast(entry.url.pathExtension.count + 1))
            notes[withoutExt.lowercased()] = notes[withoutExt.lowercased()] ?? entry.relativePath
            notes[entry.relativePath.lowercased()] = entry.relativePath
            notes[entry.stem.lowercased()] = notes[entry.stem.lowercased()] ?? entry.relativePath
            names[entry.relativePath] = entry.stem
        }
        self.notes = notes
        self.names = names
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
    func link(toPath path: String) -> String {
        let isMarkdown = NoteKind(url: URL(fileURLWithPath: path)) == .markdown
        let full = isMarkdown ? (path as NSString).deletingPathExtension : path
        let name = (full as NSString).lastPathComponent
        let found = resolve(displayName: name, range: NSRange())?.id
        // A file just copied in isn't in the snapshot yet.
        return found == path || found == nil ? "[[\(name)]]" : "[[\(full)]]"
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

    init(noteFolder: URL, root: URL, snapshot: FolderSnapshot?, version: Int) {
        self.noteFolder = noteFolder
        self.root = root
        var byName: [String: String] = [:]
        for entry in snapshot?.entries ?? [] where entry.kind == .image {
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

    func fingerprint() -> AnyHashable { [noteFolder.path, String(version)] }
}
