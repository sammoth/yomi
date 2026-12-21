import AppKit

/// A view controller that shows one file in the main pane.
@MainActor
protocol NoteContentController: NSViewController {
    var fileURL: URL? { get }
    /// Shows `url` (file viewers; the pane has already laid the view out).
    func load(_ url: URL)
    /// Write any pending edits now (switching notes, deactivating, quitting).
    func flush()
    /// The file may have changed on disk: reload it unless there are
    /// unsaved edits, which win.
    func fileMayHaveChanged()
    /// Highlight search terms (none clears them). With `scroll`, show
    /// `line` (zero-based, in the file's text) or the first match.
    func reveal(line: Int?, terms: [String], scroll: Bool)
    /// Where the caret is, for opening Neovim at the same spot: a zero-based
    /// line and a zero-based UTF-8 byte column (Neovim counts bytes).
    var caret: TextCaret? { get }
    /// Calls `ready` once the view shows the file last loaded (some views
    /// load asynchronously). The pane keeps the previous view on screen
    /// until then, so switching never flashes stale content.
    func whenReady(_ ready: @escaping @MainActor () -> Void)
    /// The pane put this controller's view on screen, or hid it.
    func visibilityChanged(_ visible: Bool)
}

extension NoteContentController {
    func load(_ url: URL) {}
    func reveal(line: Int?, terms: [String], scroll: Bool) {}
    var caret: TextCaret? { nil }
    /// Views that load synchronously are ready straight away.
    func whenReady(_ ready: @escaping @MainActor () -> Void) { ready() }
    func visibilityChanged(_ visible: Bool) {}
}

struct TextCaret: Equatable {
    var line: Int
    var byteColumn: Int

    /// The caret of a text view. The markdown editor shows wiki-links shorter
    /// than they're stored, so on a line with a link before the caret the
    /// column is approximate; the line is exact.
    @MainActor
    static func of(_ textView: NSTextView) -> TextCaret {
        let text = textView.string as NSString
        let location = min(textView.selectedRange().location, text.length)
        let lineRange = text.lineRange(for: NSRange(location: location, length: 0))
        var line = 0
        text.enumerateSubstrings(in: NSRange(location: 0, length: lineRange.location),
                                 options: [.byLines, .substringNotRequired]) { _, _, _, _ in line += 1 }
        let prefix = text.substring(with: NSRange(location: lineRange.location, length: location - lineRange.location))
        return TextCaret(line: line, byteColumn: prefix.utf8.count)
    }
}

/// Debounced save: `schedule()` on every edit, the save runs `delay`
/// seconds after the last one; `flush()` runs a pending save now.
@MainActor
final class Autosaver {
    private let delay: TimeInterval
    private let save: () -> Void
    private var pending: DispatchWorkItem?

    init(delay: TimeInterval = 1.0, save: @escaping () -> Void) {
        self.delay = delay
        self.save = save
    }

    func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pending = nil
            self?.save()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func flush() {
        guard let work = pending else { return }
        work.cancel()
        pending = nil
        save()
    }

    func cancel() {
        pending?.cancel()
        pending = nil
    }
}

/// UTF-8 read with a Latin-1 fallback, like the scanner.
func readText(_ url: URL) -> String? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
}

/// A container that puts a scroll view below the title bar (inside the
/// safe area) instead of under it. Scrolling under the translucent bar
/// relies on a top inset that's only known after layout in a visible
/// window, so a view loaded while hidden opened under the bar, or jumped to
/// a search match at the wrong height, then snapped into place.
@MainActor
func belowTitleBar(_ scrollView: NSScrollView) -> NSView {
    let container = NSView()
    scrollView.automaticallyAdjustsContentInsets = false
    scrollView.contentInsets = NSEdgeInsets()
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(scrollView)
    NSLayoutConstraint.activate([
        scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        scrollView.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
        scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])
    return container
}

func pin(_ child: NSView, to parent: NSView) {
    child.translatesAutoresizingMaskIntoConstraints = false
    parent.addSubview(child)
    NSLayoutConstraint.activate([
        child.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
        child.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
        child.topAnchor.constraint(equalTo: parent.topAnchor),
        child.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
    ])
}
