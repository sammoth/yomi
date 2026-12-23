import AppKit
import YomiCore

/// The sidebar's icons: a shape and a colour for each kind of file. Folders
/// have their notes folder's colour.
@MainActor
struct FileIcon {
    let symbol: String
    let color: NSColor

    static func folder(_ color: FolderColor?) -> FileIcon { .init(symbol: "folder.fill", color: (color ?? .blue).color) }
    static func notesFolder(_ color: FolderColor?) -> FileIcon { .init(symbol: "books.vertical.fill", color: (color ?? .blue).color) }

    init(symbol: String, color: NSColor) {
        self.symbol = symbol
        self.color = color
    }

    /// Notes of the usual kind are the calmest, as most of them are that.
    init(kind: NoteKind, name: String) {
        let faint = NSColor(white: 1, alpha: 0.5)
        switch kind {
        case .markdown: self.init(symbol: "doc.text.fill", color: NSColor(srgbRed: 0.66, green: 0.76, blue: 0.90, alpha: 1))
        case .plainText: self.init(symbol: "doc.plaintext.fill", color: NSColor(white: 1, alpha: 0.62))
        case .richText: self.init(symbol: "doc.richtext.fill", color: FolderColor.purple.color)
        case .html: self.init(symbol: "globe", color: FolderColor.orange.color)
        case .image: self.init(symbol: "photo.fill", color: FolderColor.green.color)
        case .pdf: self.init(symbol: "doc.fill", color: FolderColor.red.color)
        case .other:
            switch (name as NSString).pathExtension.lowercased() {
            case "csv", "tsv", "numbers", "xls", "xlsx": self.init(symbol: "tablecells.fill", color: FolderColor.green.color)
            case "mp3", "m4a", "wav", "aiff", "flac", "ogg": self.init(symbol: "waveform", color: FolderColor.pink.color)
            case "mp4", "mov", "m4v", "webm", "mkv": self.init(symbol: "film.fill", color: FolderColor.pink.color)
            case "zip", "gz", "tar", "7z", "dmg": self.init(symbol: "archivebox.fill", color: faint)
            case "json", "yaml", "yml", "toml", "xml", "js", "ts", "css", "py", "sh", "swift", "rb", "go", "rs", "c", "h", "sql":
                self.init(symbol: "curlybraces", color: FolderColor.yellow.color)
            default: self.init(symbol: "doc.fill", color: faint)
            }
        }
    }

    func image(size: CGFloat) -> NSImage? {
        NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .regular).applying(.init(paletteColors: [color])))
    }
}
