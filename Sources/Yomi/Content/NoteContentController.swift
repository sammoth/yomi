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
}

extension NoteContentController {
    func reveal(line: Int?, terms: [String], scroll: Bool) {}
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
