import AppKit
import YomiCore

/// The sidebar's icons: a shape and a colour for each kind of file. Folders
/// have their notes folder's colour, or all the same one: see
/// `Settings.iconColors`.
@MainActor
struct FileIcon {
    let symbol: String
    let color: NSColor

    static func folder(_ color: FolderColor?) -> FileIcon {
        .init(symbol: "folder.fill", color: Settings.iconColors == .byType ? rgb(0xB4843F) : (color ?? .blue).color)
    }
    static func notesFolder(_ color: FolderColor?) -> FileIcon {
        .init(symbol: "books.vertical.fill", color: Settings.iconColors == .byType ? rgb(0xCCA265) : (color ?? .blue).color)
    }

    private static func rgb(_ value: Int) -> NSColor {
        func channel(_ shift: Int) -> CGFloat { CGFloat(value >> shift & 0xFF) / 255 }
        return NSColor(srgbRed: channel(16), green: channel(8), blue: channel(0), alpha: 1)
    }

    init(symbol: String, color: NSColor) {
        self.symbol = symbol
        self.color = color
    }

    /// Notes of the usual kind are the calmest, as most of them are that.
    init(kind: NoteKind, name: String) {
        let faint = NSColor(white: 1, alpha: 0.5)
        switch kind {
        case .markdown: self.init(symbol: "doc.text.fill", color: NSColor(srgbRed: 0.74, green: 0.79, blue: 0.87, alpha: 1))
        case .plainText: self.init(symbol: "doc.plaintext.fill", color: NSColor(white: 1, alpha: 0.62))
        case .richText: self.init(symbol: "doc.richtext.fill", color: FolderColor.purple.color)
        case .html: self.init(symbol: "globe", color: FolderColor.orange.color)
        case .diagram: self.init(symbol: "point.3.connected.trianglepath.dotted", color: FolderColor.blue.color)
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
        if Settings.iconColors == .byType { self.init(symbol: symbol, color: Self.typeColor(kind, symbol: symbol)) }
    }

    /// Stronger and warmer, as in code editors: tan folders, and
    /// notes in reds and orange.
    private static func typeColor(_ kind: NoteKind, symbol: String) -> NSColor {
        switch kind {
        case .markdown: return rgb(0xD2573F)
        case .plainText: return rgb(0xE08A3C)
        case .richText: return rgb(0xB3263E)
        case .html, .pdf: return rgb(0x6A9FD8)
        // Mermaid's own.
        case .diagram: return rgb(0x9370DB)
        case .image: return rgb(0x3FB25A)
        case .other:
            switch symbol {
            case "tablecells.fill": return rgb(0x5F9E6E)
            case "waveform": return rgb(0xB07CC6)
            case "film.fill": return rgb(0x8EDB9F)
            case "archivebox.fill": return rgb(0x8F7650)
            case "curlybraces": return rgb(0xEBC247)
            default: return rgb(0x707070)
            }
        }
    }

    func image(size: CGFloat) -> NSImage? {
        NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .regular).applying(.init(paletteColors: [color])))
    }
}
