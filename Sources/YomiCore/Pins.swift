import Foundation

/// What's pinned in a notes folder: to the top of the list, and to the top of
/// the folder it's in. The two have nothing to do with each other.
///
/// Kept in files among the notes, so they're committed and synced with them.
/// `.yomi-pinned-list` in the notes folder has the paths of the notes at the
/// top of the list, and `.yomi-pinned` in any folder has the names of what's
/// at the top of that one: a line for each, in order, which git merges best.
/// Lines for what isn't there are left alone. It may come back.
public struct Pins: Equatable, Sendable {
    /// Paths from the notes folder.
    public var inList: Set<String> = []
    /// Paths from the notes folder, of files and folders.
    public var inFolders: Set<String> = []

    public static let listFile = ".yomi-pinned-list"
    public static let folderFile = ".yomi-pinned"

    public init() {}

    static func isPinsFile(_ path: String) -> Bool { [listFile, folderFile].contains((path as NSString).lastPathComponent) }

    /// Reads those of a notes folder with these folders in it.
    static func read(in root: URL, folders: [String]) -> Pins {
        var pins = Pins()
        pins.inList = Set(lines(in: root.appendingPathComponent(listFile)))
        for folder in [""] + folders {
            for name in lines(in: root.appendingPathComponent(folder).appendingPathComponent(folderFile)) {
                pins.inFolders.insert(folder.isEmpty ? name : folder + "/" + name)
            }
        }
        return pins
    }

    // MARK: Changing them

    public static func setInList(_ isPinned: Bool, _ path: String, in root: URL) throws {
        try change(root.appendingPathComponent(listFile)) { lines in
            lines.removeAll { $0 == path }
            if isPinned { lines.append(path) }
        }
    }

    public static func setInFolder(_ isPinned: Bool, _ item: URL) throws {
        try change(item.deletingLastPathComponent().appendingPathComponent(folderFile)) { lines in
            lines.removeAll { $0 == item.lastPathComponent }
            if isPinned { lines.append(item.lastPathComponent) }
        }
    }

    /// A file or folder was renamed or moved, or is gone if `new` is nil. What
    /// was in it is still pinned to the top of the list, and it's at the top of
    /// its folder if that's still the same one. Paths are from the notes
    /// folders, which can be different ones.
    public static func moved(from old: (root: URL, path: String), to new: (root: URL, path: String)?) throws {
        func parent(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
        let (from, to) = (old.path, new?.path)
        let isSameRoot = new.map { $0.root.path == old.root.path } ?? false
        try change(old.root.appendingPathComponent(parent(from)).appendingPathComponent(folderFile)) { lines in
            guard lines.contains((from as NSString).lastPathComponent) else { return }
            lines.removeAll { $0 == (from as NSString).lastPathComponent }
            if isSameRoot, let to, parent(to) == parent(from) { lines.append((to as NSString).lastPathComponent) }
        }
        var moved: [String] = []
        try change(old.root.appendingPathComponent(listFile)) { lines in
            let gone = lines.filter { $0 == from || $0.hasPrefix(from + "/") }
            lines.removeAll { gone.contains($0) }
            if let to { moved = gone.map { to + $0.dropFirst(from.count) } }
            if isSameRoot { lines += moved }
        }
        if !isSameRoot, let new, !moved.isEmpty {
            try change(new.root.appendingPathComponent(listFile)) { $0 += moved }
        }
    }

    private static func lines(in file: URL) -> [String] {
        guard let data = FileManager.default.contents(atPath: file.path) else { return [] }
        return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
    }

    /// Without any lines there's no file.
    private static func change(_ file: URL, _ body: (inout [String]) -> Void) throws {
        let old = lines(in: file)
        var new = old
        body(&new)
        new = Set(new).sorted()
        guard new != old.sorted() else { return }
        if new.isEmpty {
            try FileManager.default.removeItem(at: file)
        } else {
            try (new.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        }
    }
}
