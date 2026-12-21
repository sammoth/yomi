import AppKit
import SwiftTerm
import YomiCore

/// The main pane in Neovim mode: the session's terminal, with a margin in
/// the terminal's own background colour.
@MainActor
final class NeovimController: NSViewController, NoteContentController {
    let session: NeovimSession
    /// The file last opened in Neovim from Yomi (Neovim may since have
    /// moved on; `session.currentFile` asks it).
    var fileURL: URL?

    init(session: NeovimSession) {
        self.session = session
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Text files open in Neovim; images, PDFs and rich text stay in Yomi.
    static func canEdit(_ url: URL) -> Bool {
        switch NoteKind(url: url) {
        case .markdown, .plainText, .html: return true
        case .richText, .image, .pdf: return false
        case .other:
            // Text-like files (csv, json, code): readable as UTF-8 and not huge.
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size < 5_000_000, let data = try? Data(contentsOf: url) else { return false }
            return String(data: data, encoding: .utf8) != nil
        }
    }

    override func loadView() {
        let container = BackgroundView()
        let terminal = session.terminal
        terminal.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(terminal)
        NSLayoutConstraint.activate([
            terminal.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
            terminal.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -6),
            terminal.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor, constant: 6),
            terminal.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -6),
        ])
        view = container
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        focus()
    }

    /// Fills with the text background, following light and dark mode.
    final class BackgroundView: NSView {
        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() {
            layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        }
    }

    func focus() {
        view.window?.makeFirstResponder(session.terminal)
    }

    /// Neovim owns its buffers: nothing to flush or reload from here.
    func flush() {}
    func fileMayHaveChanged() {}

    func reveal(line: Int?, terms: [String], scroll: Bool) {
        session.reveal(line: line, terms: terms, scroll: scroll)
    }
}
