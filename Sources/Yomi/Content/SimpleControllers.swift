import AppKit
import Quartz
import YomiCore

/// Plain text in a monospaced `NSTextView`, saved automatically.
@MainActor
final class PlainTextController: NSViewController, NoteContentController, NSTextViewDelegate {
    private let workspace: Workspace
    private var textView: SpellingTextView!

    var fileURL: URL? { textView?.document?.url }
    var openDocument: (any OpenDocument)? { textView?.document }

    init(workspace: Workspace) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let scroll: NSScrollView
        (scroll, textView) = SpellingTextView.inScrollView()
        textView.backgroundColor = Theme.background
        textView.textContainerInset = NSSize(width: 24, height: 20)
        textView.isRichText = false
        textView.typingAttributes = StorageDocument.plainAttributes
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
        flush()
        textView.show(workspace.storageDocuments.document(for: url))
        textView.typingAttributes = StorageDocument.plainAttributes
    }

    func undoManager(for view: NSTextView) -> UndoManager? { textView.document?.undoManager }
    func textDidChange(_ notification: Notification) { textView.document?.edited(in: textView) }

    func flush() { textView?.document?.flush() }
    func fileMayHaveChanged() { textView.document?.fileMayHaveChanged() }
    func close() {
        flush()
        textView?.show(nil)
    }

    func reveal(line: Int?, pattern: SearchPattern, scroll: Bool) {
        SearchHighlight.apply(pattern, in: textView, line: line, scroll: scroll)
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
    private var loadedDate: Date?

    override func loadView() {
        let container = Container()
        container.onLeave = { [weak self] in
            self?.preview?.removeFromSuperview()
            self?.preview = nil
        }
        container.onReturn = { [weak self] in self?.replacePreview() }
        view = container
    }

    /// Reports when it's back in a window (its tab was selected again) or in
    /// another one (its tab was moved there). The preview goes before it
    /// leaves: moved along to another window, it aborts.
    private final class Container: NSView {
        var onLeave: (() -> Void)?
        var onReturn: (() -> Void)?
        private var left = false

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if let window, window !== newWindow { left = true; onLeave?() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil, left { left = false; onReturn?() }
        }
    }

    func load(_ url: URL) {
        _ = view
        fileURL = url
        loadedDate = modificationDate(url)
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
        guard let fileURL, case let date = modificationDate(fileURL), date != loadedDate else { return }
        loadedDate = date
        replacePreview()
    }
}
