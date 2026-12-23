import AppKit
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

    /// The file Neovim edits for a note: the note itself, except an RTFD
    /// bundle (a folder), whose text is the RTF file inside it.
    static func editableFile(for url: URL) -> URL {
        guard url.pathExtension.lowercased() == "rtfd" else { return url }
        let inside = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        return inside.first { $0.pathExtension.lowercased() == "rtf" } ?? url.appendingPathComponent("TXT.rtf")
    }

    /// The note a file Neovim is on belongs to: a file inside an RTFD
    /// bundle belongs to the bundle.
    static func note(for file: URL) -> URL {
        var url = file
        while url.pathComponents.count > 1 {
            url.deleteLastPathComponent()
            if url.pathExtension.lowercased() == "rtfd" { return url }
        }
        return file
    }

    override func loadView() {
        let container = BackgroundView()
        let terminal = session.hostView
        terminal.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(terminal)
        NSLayoutConstraint.activate([
            terminal.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
            terminal.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -6),
            terminal.topAnchor.constraint(equalTo: container.topAnchor, constant: 6),
            terminal.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -6),
        ])
        view = container
    }

    /// Fills with the text background, following light and dark mode.
    final class BackgroundView: NSView {
        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() {
            layer?.backgroundColor = Theme.background.cgColor
        }
    }

    func focus() {
        session.focus()
    }

    func focusEditor() { focus() }

    /// Neovim owns its buffers: nothing to flush or reload from here.
    func flush() {}
    func fileMayHaveChanged() {}

    func reveal(line: Int?, pattern: SearchPattern, scroll: Bool) {
        // Vim's own patterns are another language: it gets what was found.
        let text = { [fileURL] in fileURL.flatMap { try? String(contentsOf: Self.editableFile(for: $0), encoding: .utf8) } ?? "" }
        session.reveal(line: line, terms: pattern.literals(in: text()), scroll: scroll)
    }
}
