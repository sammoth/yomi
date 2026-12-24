import Foundation

/// A note and perhaps a place in it, as typed: `Plan`, `Work/Plan.md:42`,
/// `~/Notes/Plan.md#Next steps`.
public struct NoteAddress: Equatable, Sendable {
    public var url: URL
    /// What's after the `#`.
    public var place: NotePlace?
    /// Counted from 0.
    public var line: Int?

    public enum Failure: Error, Equatable {
        case missing(String)
        /// Several have the name.
        case ambiguous(String, [String])
        /// It's there, but in no notes folder that's open.
        case elsewhere(String)
    }

    /// Finds the file, by the first of these that has one: its path (from
    /// `directory` if it isn't a full one), its path from a notes folder, with
    /// that folder's name or not, and its name or the end of its path. Case and
    /// the extension of a markdown note don't matter. Names can have a `#` or
    /// `:` too, so the whole is tried first.
    public static func find(_ text: String, from directory: String, in library: LibrarySnapshot,
                            isFile: (String) -> Bool = NoteAddress.isFile) throws -> NoteAddress {
        var failure: Failure?
        func attempt(_ name: String) throws -> URL? {
            do { return try file(name, from: directory, in: library, isFile: isFile) } catch let error as Failure {
                // About the name without what's after it, as far as that's known.
                if case .missing = error { failure = failure ?? error } else { throw error }
                return nil
            }
        }
        if let url = try attempt(text) { return .init(url: url) }
        if let colon = text.lastIndex(of: ":"), let line = Int(text[text.index(after: colon)...]), line > 0,
           let url = try attempt(String(text[..<colon])) { return .init(url: url, line: line - 1) }
        var end = text.endIndex
        while let hash = text[..<end].lastIndex(of: "#") {
            if hash > text.startIndex, let url = try attempt(String(text[..<hash])) {
                return .init(url: url, place: NotePlace(fragment: String(text[text.index(after: hash)...]), isEscaped: false))
            }
            end = hash
        }
        throw failure ?? .missing(text)
    }

    /// Finds a folder in the same way. The notes folders are ones too.
    public static func folder(_ text: String, from directory: String, in library: LibrarySnapshot) throws -> URL {
        var name = text.trimmingCharacters(in: .whitespaces)
        while name.count > 1, name.hasSuffix("/") { name.removeLast() }
        let isFull = name.hasPrefix("/") || name.hasPrefix("~")
        let path = (name as NSString).expandingTildeInPath
        let full = URL(fileURLWithPath: isFull ? path : directory + "/" + path).standardizedFileURL.resolvingSymlinksInPath()
        /// With what it's called in answers.
        let all = library.folders.flatMap { folder -> [(url: URL, address: String)] in
            let root = folder.content.root
            return [(root, folder.name)] + folder.content.folders.map { (root.appendingPathComponent($0), library.folders.count > 1 ? folder.name + "/" + $0 : $0) }
        }
        func same(_ a: String, _ b: String) -> Bool { a.lowercased() == b.lowercased() }
        if !name.isEmpty, let found = all.first(where: { same(FileWatcher.canonical($0.url.path), FileWatcher.canonical(full.path)) }) { return found.url }
        guard !name.isEmpty, !isFull, !name.hasPrefix("."), !name.hasPrefix("../") else { throw Failure.missing(text) }
        if let found = all.first(where: { same($0.address, name) }) { return found.url }
        let named = all.filter { $0.url.path.lowercased().hasSuffix("/" + name.lowercased()) }
        if named.count > 1 { throw Failure.ambiguous(text, named.map(\.address).sorted()) }
        guard let found = named.first else { throw Failure.missing(text) }
        return found.url
    }

    public static func isFile(_ path: String) -> Bool {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) else { return false }
        return !isFolder.boolValue || (path as NSString).pathExtension.lowercased() == "rtfd"
    }

    private static func file(_ name: String, from directory: String, in library: LibrarySnapshot, isFile: (String) -> Bool) throws -> URL {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasSuffix("/") else { throw Failure.missing(name) }
        let isFull = trimmed.hasPrefix("/") || trimmed.hasPrefix("~")
        let path = (trimmed as NSString).expandingTildeInPath
        let full = URL(fileURLWithPath: isFull ? path : directory + "/" + path).standardizedFileURL.resolvingSymlinksInPath()
        let roots = library.folders.map(\.content.root)

        /// One that's there, also if it's too new to have been read.
        func existing(_ url: URL) -> URL? {
            let path = FileWatcher.canonical(url.path)
            for root in roots {
                let rootPath = FileWatcher.canonical(root.path)
                guard path.hasPrefix(rootPath + "/") else { continue }
                let relative = path.dropFirst(rootPath.count + 1)
                guard !relative.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { return nil }
                for ending in ["", ".md"] where isFile(url.path + ending) {
                    let found = root.appendingPathComponent(relative + ending)
                    return library.entries.first { $0.url.path.lowercased() == found.path.lowercased() }?.url ?? found
                }
            }
            return nil
        }
        if let url = existing(full) { return url }
        if isFull || trimmed.hasPrefix("./") || trimmed.hasPrefix("../") {
            throw isFile(full.path) ? Failure.elsewhere(name) : Failure.missing(name)
        }

        /// One of them, or the only one that's written just like that.
        func only(_ urls: [URL]) throws -> URL? {
            if urls.count < 2 { return urls.first }
            let exact = urls.filter { url in ["", ".md"].contains { url.path.hasSuffix("/" + trimmed + $0) } }
            if exact.count == 1 { return exact[0] }
            let entries = library.entries.filter { urls.contains($0.url) }
            throw Failure.ambiguous(name, entries.map(library.address(of:)).sorted())
        }
        var fromRoots = library.folders.flatMap { folder -> [URL] in
            var urls = [existing(folder.content.root.appendingPathComponent(trimmed))]
            if trimmed.lowercased().hasPrefix(folder.name.lowercased() + "/") {
                urls.append(existing(folder.content.root.appendingPathComponent(String(trimmed.dropFirst(folder.name.count + 1)))))
            }
            return urls.compactMap { $0 }
        }
        fromRoots = fromRoots.enumerated().filter { fromRoots.firstIndex(of: $1) == $0 }.map(\.element)
        // A name alone may be in a folder too, so it's looked for below.
        if trimmed.contains("/"), let url = try only(fromRoots) { return url }

        let wanted = trimmed.lowercased()
        let named = library.entries.filter { entry in
            let path = entry.url.path.lowercased()
            return path.hasSuffix("/" + wanted) || entry.kind == .markdown && path.dropLast(entry.url.pathExtension.count + 1).hasSuffix("/" + wanted)
        }.map(\.url)
        if let url = try only(named + fromRoots.filter { !named.contains($0) }) { return url }
        throw Failure.missing(name)
    }
}

extension LibrarySnapshot {
    /// What `NoteAddress` finds a note by: its path, starting with the notes
    /// folder's name if there are several.
    public func address(of entry: NoteEntry) -> String {
        let place = place(of: entry), name = entry.url.lastPathComponent
        return place.isEmpty ? name : place + "/" + name
    }
}

extension NoteAddress {
    /// Without what's inside another of them, which goes along with it.
    public static func outermost(_ urls: [URL]) -> [URL] {
        let paths = Set(urls.map(\.standardizedFileURL.path))
        return urls.filter { url in
            var path = (url.standardizedFileURL.path as NSString).deletingLastPathComponent
            while path.count > 1 {
                if paths.contains(path) { return false }
                path = (path as NSString).deletingLastPathComponent
            }
            return true
        }
    }
}
