import Foundation

/// Where links go, for the notes in one notes folder.
///
/// `[[Name]]` goes to a markdown note called `Name` (case-insensitive):
/// one in the same folder as the note with the link first, else the
/// shallowest, then alphabetically first, anywhere in the notes folder.
/// `[[Folder/Name]]` goes by path from the notes folder. Notes in other notes
/// folders come after all of those, by name or as `[[Work/Folder/Name]]` with
/// the notes folder's name, or `[[../Work/Folder/Name]]` if the notes' own
/// folder has a `Work/Folder/Name` too. A file's id is its path like that.
///
/// Other files go by their name with its extension (`[[Budget.pdf]]`), the
/// note's own attachments first.
public struct NoteLinks: Sendable {
    /// Where files dropped into a note go, beside it.
    public static let attachmentsFolder = "attachments"

    /// lowercased stem or relative path without extension → id
    private var notes: [String: String] = [:]
    /// id → stem, for mapping ids back to names
    private var names: [String: String] = [:]
    /// id → where it is
    private var urls: [String: URL] = [:]
    /// Full path → id
    private var ids: [String: String] = [:]
    /// The same in lowercase, as most disks don't tell them apart.
    private var lowercasedIDs: [String: String] = [:]
    private let rootPath: String?
    /// Name and path of each notes folder, the notes' own first.
    private var folders: [(name: String, path: String)] = []

    /// `root` is the notes folder of the notes with the links.
    public init(snapshot: LibrarySnapshot?, root: URL?) {
        rootPath = root?.path
        let folders = snapshot?.folders ?? []
        self.folders = (folders.filter { $0.content.root == root } + folders.filter { $0.content.root != root }).map { ($0.name, $0.content.root.path) }
        for folder in folders where folder.content.root == root { add(folder.content.entries, prefix: "") }
        for folder in folders where folder.content.root != root { add(folder.content.entries, prefix: folder.name + "/") }
    }

    /// What's there already stays: the notes' own folder goes first.
    private mutating func add(_ entries: [NoteEntry], prefix: String) {
        // Shallower paths win when two notes share a name.
        let entries = entries.map { (entry: $0, id: prefix + $0.relativePath, depth: $0.relativePath.split(separator: "/").count) }
            .sorted { ($0.depth, $0.id) < ($1.depth, $1.id) }
            .map { (entry: $0.entry, id: urls[$0.id] == nil ? $0.id : Self.outside + $0.id) }
            .filter { urls[$0.id] == nil }
        func name(_ name: String, _ id: String) { if notes[name.lowercased()] == nil { notes[name.lowercased()] = id } }
        for (entry, id) in entries {
            urls[id] = entry.url
            ids[entry.id] = id
            if lowercasedIDs[entry.id.lowercased()] == nil { lowercasedIDs[entry.id.lowercased()] = id }
            name(id, id)
        }
        for (entry, id) in entries where entry.kind != .markdown {
            name(entry.url.lastPathComponent, id)
            names[id] = entry.url.lastPathComponent
        }
        for (entry, id) in entries where entry.kind == .markdown {
            name(String(id.dropLast(entry.url.pathExtension.count + 1)), id)
            name(entry.stem, id)
            names[id] = entry.stem
        }
        // `[[Plan.md]]`, unless a note is called just that.
        for (entry, id) in entries where entry.kind == .markdown { name(entry.url.lastPathComponent, id) }
    }

    /// Starts the path of a file in another notes folder, where without it
    /// it would be one in the notes' own.
    private static let outside = "../"

    /// The id of the file a name goes to, from a note in `folder` (relative
    /// to the notes folder, `""` for itself).
    public func id(for name: String, from folder: String) -> String? {
        let key = name.trimmingCharacters(in: .whitespaces).lowercased()
        let folder = folder.isEmpty ? "" : folder.lowercased() + "/"
        let nearby = key.contains("/") ? nil : notes[folder + key] ?? notes[folder + Self.attachmentsFolder + "/" + key]
        if let id = nearby ?? notes[key] { return id }
        // Written when there were two with that path.
        if key.hasPrefix(Self.outside), case let path = key.dropFirst(Self.outside.count),
           folders.contains(where: { $0.path != rootPath && path.hasPrefix($0.name.lowercased() + "/") }), let id = notes[String(path)] { return id }
        // An RTF note becomes RTFD when it gets an image.
        return (key.hasSuffix(".rtf") ? id(for: key + "d", from: folder.isEmpty ? "" : String(folder.dropLast())) : nil)
    }

    /// The id of the file that `[[name]]` or `[[name#place]]` goes to, and
    /// what's after the `#`. `[[#place]]` is in the note itself, whose id is `note`.
    public func target(of name: String, from folder: String, note: String? = nil) -> (id: String, fragment: String?)? {
        let name = Self.withoutEscape(name)
        if let id = id(for: name, from: folder) { return (id, nil) }
        // Names can have a `#` too.
        var rest = name[...]
        while let hash = rest.lastIndex(of: "#") {
            rest = name[..<hash]
            let fragment = String(name[name.index(after: hash)...])
            if rest.allSatisfy(\.isWhitespace) { return note.map { ($0, fragment) } }
            if let id = id(for: String(rest), from: folder) { return (id, fragment) }
        }
        return nil
    }

    /// What to write for a link to a file, by its full path, in a note in
    /// `folder`: `[[…]]` by its name if that finds it, else by its path. One
    /// in another notes folder always has that folder's name.
    public func link(to file: URL, from folder: String) -> String {
        // A file just copied in isn't known yet.
        let known = ids[file.path]
        let root = rootPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let path = known ?? root.map { MarkdownLink.relativePath(of: file, from: $0) } ?? file.lastPathComponent
        let isElsewhere = root.map { MarkdownLink.relativePath(of: file, from: $0).hasPrefix("../") } ?? false
        let full = NoteKind(url: file) == .markdown ? (path as NSString).deletingPathExtension : path
        let name = (full as NSString).lastPathComponent
        let fits = (isElsewhere ? [full] : [name, full]).first { text in
            // These would end the name.
            guard !text.contains(where: { "[]|".contains($0) }) else { return false }
            let found = id(for: text, from: folder)
            return found == known || found == nil
        }
        if let fits { return "[[\(fits)]]" }
        guard let root else { return "[[\(full)]]" }
        return MarkdownLink.link(name, path: MarkdownLink.relativePath(of: file, from: root.appendingPathComponent(folder, isDirectory: true)), place: nil)
    }

    /// In a table it's `[[name\|text]]`, and the `\` isn't the name's.
    static func withoutEscape(_ name: String) -> String { name.hasSuffix("\\") ? String(name.dropLast()) : name }

    /// The file that the path of `[text](path)` or `![text](path)` goes to,
    /// from a note in `folder`. Looked for beside the note, then from the
    /// notes folder, then from all of them, with or without their name. A file
    /// `Meeting: plan.md` is found too, though it starts like `mailto:`.
    public func url(forDestination destination: String, isImage: Bool = false, from folder: String) -> URL? {
        guard let rootPath, !destination.hasPrefix("#"), !destination.hasPrefix("//") else { return nil }
        let path = String(destination.prefix { $0 != "#" && $0 != "?" })
        let decoded = path.removingPercentEncoding ?? path
        guard !decoded.isEmpty, !path.contains("://") else { return nil }
        var places = decoded.hasPrefix("/") ? [decoded, rootPath + decoded] : [rootPath + "/" + folder + "/" + decoded, rootPath + "/" + decoded]
        for folder in folders where decoded.hasPrefix(folder.name + "/") { places.append(folder.path + decoded.dropFirst(folder.name.count)) }
        for folder in folders { places.append(folder.path + "/" + decoded) }
        for place in places.map(Self.normalized) {
            if let id = ids[place] ?? lowercasedIDs[place.lowercased()] { return urls[id] }
        }
        // Images are found by name, wherever they are.
        return isImage ? id(for: (decoded as NSString).lastPathComponent, from: folder).flatMap { urls[$0] } : nil
    }

    /// The path to write in `[text](path)` when it isn't known which note it's
    /// for: from the notes folder, with its name if that could be another file.
    public static func path(to file: URL, in snapshot: LibrarySnapshot) -> String? {
        for folder in snapshot.folders {
            guard let entry = folder.content.entries.first(where: { $0.url == file || $0.id == file.path }) else { continue }
            let path = entry.relativePath
            let isShared = snapshot.entries.contains { $0.id != entry.id && ($0.relativePath == path || $0.relativePath.hasSuffix("/" + path)) }
            return isShared ? folder.name + "/" + path : path
        }
        return nil
    }

    /// Without `.` and `..`. Foundation's own also changes `/private`.
    private static func normalized(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }

    public func name(forID id: String) -> String? { names[id] }
    public func url(forID id: String) -> URL? { urls[id] }
    public func id(forPath path: String) -> String? { ids[path] }
}
