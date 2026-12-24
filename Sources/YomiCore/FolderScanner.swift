import Foundation
import AppKit

/// Everything under the root folder at one moment.
public struct FolderSnapshot: Sendable {
    public var root: URL
    /// Every visible file, packages (`.rtfd`) counted as files.
    public var entries: [NoteEntry]
    /// Every visible folder, as relative paths (`Work`, `Work/2026`).
    public var folders: [String]
    /// Full text of notes, keyed by `NoteEntry.id`, for previews and search.
    public var texts: [String: String]
    /// The text in pictures and PDFs, as far as it's been read: see
    /// `FileTextReader`. It's for searching, and nothing in it is a link.
    public var fileTexts: [String: FileText] = [:]
    public var pins: Pins

    public init(root: URL, entries: [NoteEntry] = [], folders: [String] = [], texts: [String: String] = [:], pins: Pins = .init()) {
        self.pins = pins
        self.root = root
        self.entries = entries
        self.folders = folders
        self.texts = texts
    }
}

/// Walks the root folder. Keeps the previous result and only re-reads files
/// whose modification date or size changed, so rescanning after every file
/// event is cheap.
///
/// Not thread-safe: use one scanner from one serial queue.
public final class FolderScanner: @unchecked Sendable {
    public let root: URL
    private var cache: [String: (entry: NoteEntry, text: String?)] = [:]

    /// Names skipped anywhere in the tree, besides dot-files.
    public static let ignoredNames: Set<String> = ["node_modules", ".build", "Icon\r"]

    public init(root: URL) {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
    }

    public func scan() -> FolderSnapshot {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey, .totalFileSizeKey]
        let fm = FileManager.default
        guard let walker = fm.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return FolderSnapshot(root: root) }

        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        var entries: [NoteEntry] = []
        var folders: [String] = []
        var texts: [String: String] = [:]
        var fresh: [String: (entry: NoteEntry, text: String?)] = [:]

        func add(_ relative: String, _ values: URLResourceValues?, isDirectory: Bool) {
            let url = URL(fileURLWithPath: rootPath + relative, isDirectory: isDirectory)
            var modified = values?.contentModificationDate ?? .distantPast
            var size = values?.fileSize ?? values?.totalFileSize ?? 0
            if isDirectory, let inside = Self.inside(package: url) {
                modified = max(modified, inside.modified)
                size = inside.size
            }
            let item = if let cached = cache[relative], cached.entry.modified == modified, cached.entry.size == size { cached }
                else { Self.read(url, relative: relative, modified: modified, size: size) }
            fresh[relative] = item
            entries.append(item.entry)
            if let text = item.text { texts[item.entry.id] = text }
        }

        var links: [URL] = []
        for case let url as URL in walker {
            let name = url.lastPathComponent
            let values = try? url.resourceValues(forKeys: Set(keys))
            let isDir = values?.isDirectory ?? false
            if Self.ignoredNames.contains(name) {
                if isDir { walker.skipDescendants() }
                continue
            }
            if values?.isSymbolicLink == true {
                links.append(url)
                continue
            }
            let path = url.resolvingSymlinksInPath().path
            guard path.hasPrefix(rootPath) else { continue }
            let relative = String(path.dropFirst(rootPath.count))
            if isDir && values?.isPackage != true { folders.append(relative) } else { add(relative, values, isDirectory: isDir) }
        }
        // The file a link goes to is listed once, as itself. Folders are only
        // listed where they are.
        for link in links {
            let url = link.resolvingSymlinksInPath()
            guard url.path.hasPrefix(rootPath), case let relative = String(url.path.dropFirst(rootPath.count)), fresh[relative] == nil,
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isDirectory != true || values.isPackage == true else { continue }
            add(relative, values, isDirectory: values.isDirectory == true)
        }

        cache = fresh
        return FolderSnapshot(root: root, entries: entries, folders: folders.sorted(), texts: texts, pins: Pins.read(in: root, folders: folders))
    }

    /// The latest date in a rich text package, and how big it is. The date of
    /// the package itself stays when a file in it is written in place.
    static func inside(package url: URL) -> (modified: Date, size: Int)? {
        guard url.pathExtension.lowercased() == "rtfd" else { return nil }
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles) else { return nil }
        var result = (modified: Date.distantPast, size: 0)
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: keys) else { continue }
            result.modified = max(result.modified, values.contentModificationDate ?? .distantPast)
            result.size += values.fileSize ?? 0
        }
        return result
    }

    /// When a file, or anything in a rich text package, was last changed. As
    /// it is now: a `URL` keeps the date it read before, and copies of it do
    /// too. Nil if it's gone.
    public static func modificationDate(of url: URL) -> Date? {
        var url = url
        url.removeCachedResourceValue(forKey: .contentModificationDateKey)
        guard let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
        return inside(package: url).map { max(date, $0.modified) } ?? date
    }

    static func read(_ url: URL, relative: String, modified: Date, size: Int) -> (entry: NoteEntry, text: String?) {
        let kind = NoteKind(url: url)
        let stem = url.deletingPathExtension().lastPathComponent
        var text: String?
        var summary = NoteText.Summary(title: stem, preview: "")

        switch kind {
        case .markdown:
            text = TextFile.text(of: url)
            summary = NoteText.summarizeMarkdown(text ?? "", fallbackTitle: stem)
        case .plainText:
            text = TextFile.text(of: url)
            summary = NoteText.summarizePlain(text ?? "", fallbackTitle: stem)
        case .html:
            let html = TextFile.text(of: url) ?? ""
            text = NoteText.htmlToText(html)
            summary = NoteText.summarizeHTML(html, fallbackTitle: stem)
        case .richText:
            text = (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))?.string
            summary = NoteText.summarizePlain(text ?? "", fallbackTitle: stem)
        case .diagram:
            text = NoteText.diagramWithoutLayout(TextFile.text(of: url) ?? "")
            summary = NoteText.summarizeDiagram(text ?? "", fallbackTitle: stem)
        case .image, .pdf, .other:
            break
        }

        let entry = NoteEntry(url: url, relativePath: relative, kind: kind, modified: modified, size: size,
                              title: summary.title, preview: summary.preview)
        return (entry, text)
    }
}
