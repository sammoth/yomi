import AppKit
import YomiCore

/// What's on the clipboard, as something to make a note of.
enum ClipboardNote {
    /// Tests have their own.
    @MainActor static var pasteboard = NSPasteboard.general

    /// The markdown for it, and the text as it was copied if that's different.
    case text(String, copied: String?)
    /// A picture's contents, and its file name extension.
    case image(Data, type: String)
    case files([URL])

    /// Whether there may be something. Doesn't read it.
    @MainActor static var isAvailable: Bool {
        pasteboard.availableType(from: [.string, .html, .rtf, .rtfd, .fileURL] + pictures.map(\.type)) != nil
    }

    /// Formats that go in a file as they are. Others are made PNG.
    private static let pictures: [(type: NSPasteboard.PasteboardType, name: String?)] = [
        (.png, "png"), (.init("public.jpeg"), "jpg"), (.init("com.compuserve.gif"), "gif"), (.init("public.heic"), nil), (.tiff, nil)]

    /// The engine's, for what's copied from a markdown note.
    private static let markdownType = NSPasteboard.PasteboardType("dev.markdownengine.raw-markdown")

    /// Nil if there's nothing to make a note of.
    @MainActor
    static func read() -> ClipboardNote? { picture() ?? text() }

    /// Files or a picture, if that's what was copied, and not text.
    @MainActor
    static func picture() -> ClipboardNote? {
        let files = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
            .filter { !NotesFolder.exists($0) || (try? $0.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true }
        if !files.isEmpty { return .files(files) }

        let plain = lines(pasteboard.string(forType: .string))
        // A picture copied in a browser may have its address as text.
        let isAddress = plain.map { $0.range(of: #"^\s*[a-z]+:\S+\s*$"#, options: .regularExpression) != nil } ?? true
        return isAddress ? image() : nil
    }

    @MainActor
    private static func text() -> ClipboardNote? {
        let plain = lines(pasteboard.string(forType: .string))
        if let markdown = lines(pasteboard.string(forType: markdownType)) { return .text(markdown, copied: nil) }
        if let plain {
            let note = CopiedText.markdown(plain)
            if note != plain { return .text(note, copied: plain) }
        }
        if let html = pasteboard.string(forType: .html), plain == nil || HTMLMarkdown.isFormatted(html),
           let markdown = lines(HTMLMarkdown.markdown(from: html)) {
            return .text(markdown + "\n", copied: plain)
        }
        let rich = (pasteboard.data(forType: .rtfd).flatMap { NSAttributedString(rtfd: $0, documentAttributes: nil) })
            ?? pasteboard.data(forType: .rtf).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) }
        if let rich {
            if let markdown = lines(RichTextMarkdown.markdown(from: rich)) { return .text(markdown + "\n", copied: plain) }
            if plain == nil, let text = lines(rich.string) { return .text(text, copied: nil) }
        }
        return plain.map { .text($0, copied: nil) }
    }

    /// With one kind of line end; nil without any text.
    private static func lines(_ text: String?) -> String? {
        guard let text, text.contains(where: { !$0.isWhitespace }) else { return nil }
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    @MainActor
    private static func image() -> ClipboardNote? {
        for (type, name) in pictures {
            guard let data = pasteboard.data(forType: type) else { continue }
            if let name { return .image(data, type: name) }
            if let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) { return .image(png, type: "png") }
        }
        return nil
    }

    /// "Clipboard 2026-12-23 17.45", for what has no name of its own.
    static func name(at date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm"
        return "Clipboard " + formatter.string(from: date)
    }
}
