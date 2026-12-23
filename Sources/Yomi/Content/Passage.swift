import AppKit
import YomiCore

/// Text selected in a note, to link to or quote in another one.
struct Passage {
    /// Tests have their own.
    @MainActor static var pasteboard = NSPasteboard.general

    let url: URL
    let text: String
    /// Nil if there's nothing in it to find it by: links go to the note.
    let place: NotePlace?

    /// Nil when nothing is.
    @MainActor
    init?(selectedIn textView: NSTextView, showing url: URL) {
        let selection = textView.selectedRange()
        guard selection.length > 0, NoteKind(url: url).isNote else { return nil }
        self.url = url
        let isMarkdown = NoteKind(url: url) == .markdown
        let all = textView.string as NSString
        // Without images.
        text = all.substring(with: isMarkdown ? MarkdownLink.balanced(selection, in: all) : selection).replacingOccurrences(of: "\u{FFFC}", with: "")
        place = NotePlace(selection: selection, in: textView.string, isMarkdown: isMarkdown)
    }

    private var name: String { url.deletingPathExtension().lastPathComponent }

    func link(path: String) -> String {
        if case .heading(let heading) = place { return MarkdownLink.link(heading.filter { !"*`".contains($0) }, path: path, place: place) }
        return MarkdownLink.link(name, path: path, place: place)
    }

    func quote(path: String) -> String {
        MarkdownLink.quote(text, link: MarkdownLink.link(name, path: path, place: place))
    }

    /// For the menus on the text. (Edit has them with shortcuts.)
    @MainActor private static var menuItems: [NSMenuItem] {
        [NSMenuItem(title: "Copy Link to Selection", action: #selector(MainWindowController.copyLinkToSelection(_:)), keyEquivalent: ""),
         NSMenuItem(title: "Copy as Quote", action: #selector(MainWindowController.copyAsQuote(_:)), keyEquivalent: "")]
    }

    /// Below Copy.
    @MainActor static func addItems(to menu: NSMenu) {
        guard !menu.items.contains(where: { $0.action == #selector(MainWindowController.copyAsQuote(_:)) }) else { return }
        let copy = menu.items.firstIndex { $0.action == #selector(NSText.copy(_:)) }
        for (i, item) in menuItems.enumerated() { menu.insertItem(item, at: copy.map { $0 + 1 + i } ?? menu.items.count) }
    }
}
