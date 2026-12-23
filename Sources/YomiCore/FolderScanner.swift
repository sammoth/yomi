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
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .contentModificationDateKey, .fileSizeKey, .totalFileSizeKey]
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

        for case let url as URL in walker {
            let name = url.lastPathComponent
            let values = try? url.resourceValues(forKeys: Set(keys))
            let isDir = values?.isDirectory ?? false
            let isPackage = values?.isPackage ?? false
            if Self.ignoredNames.contains(name) {
                if isDir { walker.skipDescendants() }
                continue
            }
            let path = url.resolvingSymlinksInPath().path
            guard path.hasPrefix(rootPath) else { continue }
            let relative = String(path.dropFirst(rootPath.count))

            if isDir && !isPackage {
                folders.append(relative)
                continue
            }

            let modified = values?.contentModificationDate ?? .distantPast
            let size = values?.fileSize ?? values?.totalFileSize ?? 0
            if let cached = cache[relative], cached.entry.modified == modified, cached.entry.size == size {
                fresh[relative] = cached
            } else {
                let fileURL = URL(fileURLWithPath: path, isDirectory: isPackage)
                fresh[relative] = Self.read(fileURL, relative: relative, modified: modified, size: size)
            }
            let item = fresh[relative]!
            entries.append(item.entry)
            if let text = item.text { texts[item.entry.id] = text }
        }

        cache = fresh
        return FolderSnapshot(root: root, entries: entries, folders: folders.sorted(), texts: texts, pins: Pins.read(in: root, folders: folders))
    }

    static func read(_ url: URL, relative: String, modified: Date, size: Int) -> (entry: NoteEntry, text: String?) {
        let kind = NoteKind(url: url)
        let stem = url.deletingPathExtension().lastPathComponent
        var text: String?
        var summary = NoteText.Summary(title: stem, preview: "")

        switch kind {
        case .markdown:
            text = readString(url)
            summary = NoteText.summarizeMarkdown(text ?? "", fallbackTitle: stem)
        case .plainText:
            text = readString(url)
            summary = NoteText.summarizePlain(text ?? "", fallbackTitle: stem)
        case .html:
            let html = readString(url) ?? ""
            text = NoteText.htmlToText(html)
            summary = NoteText.summarizeHTML(html, fallbackTitle: stem)
        case .richText:
            text = (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))?.string
            summary = NoteText.summarizePlain(text ?? "", fallbackTitle: stem)
        case .diagram:
            text = NoteText.diagramWithoutLayout(readString(url) ?? "")
            summary = NoteText.summarizeDiagram(text ?? "", fallbackTitle: stem)
        case .image, .pdf, .other:
            break
        }

        let entry = NoteEntry(url: url, relativePath: relative, kind: kind, modified: modified, size: size,
                              title: summary.title, preview: summary.preview)
        return (entry, text)
    }

    /// UTF-8, falling back to Latin-1 so odd files still show something.
    static func readString(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }
}
