import AppKit

/// A view controller that shows one file in the main pane.
@MainActor
protocol NoteContentController: NSViewController {
    var fileURL: URL? { get }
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

/// Scrolls a scroll view to its top, below the title bar. Content runs
/// under the translucent title bar, so the top is at minus the top inset,
/// which is only known once the view is laid out in a visible window;
/// before that, "the top" is under the bar and the first scroll snaps it.
@MainActor
func scrollToTop(_ scrollView: NSScrollView) {
    scrollView.layoutSubtreeIfNeeded()
    scrollView.contentView.scroll(to: NSPoint(x: 0, y: -scrollView.contentInsets.top))
    scrollView.reflectScrolledClipView(scrollView.contentView)
}

/// Remembers that a newly loaded file should open at the top, and does it
/// as soon as its view is on screen.
@MainActor
final class PendingScrollToTop {
    private var pending = false

    /// After loading: scroll now if visible, else when shown.
    func request(_ scrollView: NSScrollView) {
        if scrollView.window != nil, !scrollView.isHiddenOrHasHiddenAncestor {
            scrollToTop(scrollView)
            pending = false
        } else {
            pending = true
        }
    }

    /// When the view is shown. Again on the next turn, in case the title
    /// bar inset only arrives with the layout pass after unhiding.
    func shown(_ scrollView: NSScrollView) {
        guard pending else { return }
        pending = false
        scrollToTop(scrollView)
        DispatchQueue.main.async { [weak scrollView] in
            MainActor.assumeIsolated {
                if let scrollView { scrollToTop(scrollView) }
            }
        }
    }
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
