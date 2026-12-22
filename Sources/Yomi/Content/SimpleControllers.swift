import AppKit
import Quartz

/// Plain text in a monospaced `NSTextView`, saved automatically.
@MainActor
final class PlainTextController: NSViewController, NoteContentController, NSTextViewDelegate {
    private(set) var fileURL: URL?
    private let workspace: Workspace
    private var textView: NSTextView!
    private var savedText = ""
    private lazy var autosaver = Autosaver { [weak self] in self?.save() }

    init(workspace: Workspace) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let scroll = SpellingTextView.scrollableTextView()
        textView = scroll.documentView as? NSTextView
        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.backgroundColor = Theme.background
        textView.textContainerInset = NSSize(width: 24, height: 20)
        textView.isRichText = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.delegate = self
        view = scroll
    }

    func load(_ url: URL) {
        _ = view
        autosaver.flush()
        fileURL = url
        savedText = readText(url) ?? ""
        textView.string = savedText
        textView.undoManager?.removeAllActions()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.scrollToBeginningOfDocument(nil)
    }

    func textDidChange(_ notification: Notification) { autosaver.schedule() }

    private func save() {
        guard let fileURL, textView.string != savedText else { return }
        let text = textView.string
        do {
            try workspace.write(text, to: fileURL)
            savedText = text
        } catch {
            NSLog("Yomi: saving \(fileURL.path) failed: \(error)")
        }
    }

    func flush() { autosaver.flush() }

    func fileMayHaveChanged() {
        guard let fileURL, let disk = readText(fileURL) else { return }
        if disk == textView.string { savedText = disk; return }
        guard textView.string == savedText else { return }
        savedText = disk
        let selection = textView.selectedRanges
        textView.string = disk
        textView.selectedRanges = selection.filter { $0.rangeValue.upperBound <= (disk as NSString).length }
    }

    func reveal(line: Int?, terms: [String], scroll: Bool) {
        SearchHighlight.apply(terms, in: textView, line: line, scroll: scroll)
    }

    var caret: TextCaret? { TextCaret.of(textView) }

    func placeCaret(_ caret: TextCaret, atFraction fraction: Double) {
        SearchHighlight.place(caret, in: textView, atFraction: fraction)
    }

    func focusEditor() {
        view.window?.makeFirstResponder(textView)
    }
}

/// Anything else, through Quick Look: images, PDF, video, Office files.
///
/// A `QLPreviewView` deactivates itself when it leaves its window (switching
/// to a markdown note does that), and any later call on it, a new
/// `previewItem` or `close()`, aborts with the Quick Look assertion
/// `internalState == QLPreviewActivatedInternalState`. So each file gets a
/// fresh preview view inside a container that stays, and the old view is
/// only removed (which closes it), never called.
@MainActor
final class QuickLookController: NSViewController, NoteContentController {
    private(set) var fileURL: URL?
    private var preview: QLPreviewView?

    override func loadView() {
        view = NSView()
    }

    func load(_ url: URL) {
        _ = view
        fileURL = url
        replacePreview()
    }

    private func replacePreview() {
        preview?.removeFromSuperview()
        guard let fileURL, let fresh = QLPreviewView(frame: view.bounds, style: .normal) else { return }
        fresh.autostarts = true
        pin(fresh, to: view)
        fresh.previewItem = fileURL as NSURL
        preview = fresh
    }

    func flush() {}

    /// Rebuilt rather than refreshed, for the same reason.
    func fileMayHaveChanged() {
        replacePreview()
    }
}
