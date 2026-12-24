import Foundation
import UniformTypeIdentifiers

/// What a file is, as far as the app cares: which view shows it and whether
/// it counts as a note in the flat list.
public enum NoteKind: String, Sendable, CaseIterable {
    case markdown, plainText, richText, html, diagram, image, pdf, other

    public init(url: URL) {
        switch url.pathExtension.lowercased() {
        case "md", "markdown", "mdown", "mkd": self = .markdown
        case "txt", "text": self = .plainText
        case "rtf", "rtfd", "docx", "doc", "odt": self = .richText
        case "html", "htm": self = .html
        case "mmd", "mermaid": self = .diagram
        case "png", "jpg", "jpeg", "gif", "heic", "heif", "tif", "tiff", "webp", "bmp", "svg": self = .image
        case "pdf": self = .pdf
        default: self = .other
        }
    }

    /// Notes are the text documents; images, PDFs and the rest are
    /// attachments that show in the tree but not in the flat list.
    public var isNote: Bool {
        switch self {
        case .markdown, .plainText, .richText, .html, .diagram: true
        case .image, .pdf, .other: false
        }
    }

    /// The file name for a file that's given another name, which needn't have
    /// an extension. "Plan v1.2" has none, so only those of files Yomi knows
    /// count; for other files, those the system knows do too. A package
    /// (`.rtfd`) always keeps its own. So does `Report.pdf.md`, which goes by
    /// `Report.pdf`, if it's given another `.pdf`.
    public static func fileName(renaming old: String, to new: String, isPackage: Bool = false) -> String {
        let ext = (old as NSString).pathExtension, newExt = (new as NSString).pathExtension
        if ext.isEmpty || newExt.lowercased() == ext.lowercased() { return new }
        let shownExt = ((old as NSString).deletingPathExtension as NSString).pathExtension
        if !isPackage, !newExt.isEmpty, newExt.lowercased() != shownExt.lowercased() {
            if NoteKind(url: URL(fileURLWithPath: new)) != .other { return new }
            if NoteKind(url: URL(fileURLWithPath: old)) == .other, UTType(filenameExtension: newExt)?.isDynamic == false { return new }
        }
        return new + "." + ext
    }

    /// Kinds whose full text is kept in memory for previews and search. That
    /// in pictures and PDFs is kept apart: see `FileTextReader`.
    public var hasText: Bool { isNote }
}

/// One file under the root folder.
public struct NoteEntry: Identifiable, Hashable, Sendable {
    /// The full path: notes in different folders can have the same relative one.
    public var id: String { url.path }

    public let url: URL
    /// Path from the root folder, with `/` separators, e.g. `Work/Plan.md`.
    public let relativePath: String
    public let kind: NoteKind
    /// The file's own date, or its last commit's: see `GitDates`.
    public internal(set) var modified: Date
    public let size: Int
    public let title: String
    public let preview: String

    public init(url: URL, relativePath: String, kind: NoteKind, modified: Date, size: Int, title: String, preview: String) {
        self.url = url
        self.relativePath = relativePath
        self.kind = kind
        self.modified = modified
        self.size = size
        self.title = title
        self.preview = preview
    }

    /// The notes folder it's in.
    public var rootPath: String { String(url.path.dropLast(relativePath.count + 1)) }

    /// File name without extension.
    public var stem: String { url.deletingPathExtension().lastPathComponent }

    /// Folder path from the root (`""` for the root itself).
    public var folderPath: String {
        let parts = relativePath.split(separator: "/")
        return parts.dropLast().joined(separator: "/")
    }
}
