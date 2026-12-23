import AppKit
import YomiCore

/// Modification date, for noticing changes made by other apps to files
/// that can't be compared as text.
func modificationDate(_ url: URL) -> Date? {
    (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
}

/// An open plain or rich text file. Every text view showing it lays out this
/// one `NSTextStorage` (each with its own layout manager), so an edit or a
/// formatting change in one shows in all of them, and they share one undo
/// history.
@MainActor
final class StorageDocument: OpenDocument {
    private(set) var url: URL
    let storage = NSTextStorage()
    let undoManager = UndoManager()
    /// Rich text with a format that can be written back (Word, ODT and .doc
    /// would lose their formatting), or plain text.
    let isEditable: Bool
    private let isRich: Bool
    private var isDirty = false
    /// Set when loading, to notice changes made by other apps.
    private var loadedDate: Date?
    private let workspace: Workspace
    private lazy var autosaver = Autosaver { [weak self] in self?.save() }
    private var undoObservers: [NSObjectProtocol] = []

    static let plainAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular), .foregroundColor: NSColor.textColor,
    ]

    /// For empty rich text: a readable font, not AppKit's Helvetica 12 (and
    /// a named font, so the font menu shows it), in the standard colour.
    static var emptyRichAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont(name: "HelveticaNeue", size: 15) ?? .systemFont(ofSize: 15), .foregroundColor: NSColor.textColor]
    }

    init(url: URL, workspace: Workspace) {
        self.url = url
        self.workspace = workspace
        isRich = NoteKind(url: url) == .richText
        isEditable = !isRich || ["rtf", "rtfd"].contains(url.pathExtension.lowercased())
        reload()
        // Undo can change the text through a view that has since closed, so
        // no view would report it.
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            undoObservers.append(NotificationCenter.default.addObserver(forName: name, object: undoManager, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.edited(in: nil) }
            })
        }
    }

    deinit { undoObservers.forEach(NotificationCenter.default.removeObserver) }

    private var textViews: [NSTextView] {
        storage.layoutManagers.flatMap(\.textContainers).compactMap(\.textView)
    }

    /// A text view changed the text or its formatting.
    func edited(in view: NSTextView?) {
        guard isEditable else { return }
        isDirty = true
        autosaver.schedule()
        // The others' typing no longer continues where it left off, so it
        // mustn't join up with an earlier undo step.
        for other in textViews where other !== view { other.breakUndoCoalescing() }
        // Not now: the text view is in the middle of the edit. Held strongly,
        // so closing the note meanwhile doesn't lose the image.
        if needsRTFD { DispatchQueue.main.async { self.convertToRTFD() } }
    }

    // MARK: Images

    private var conversionFailed = false

    /// An RTF file can't hold images; an RTFD package can.
    private var needsRTFD: Bool {
        isRich && !conversionFailed && url.pathExtension.lowercased() == "rtf"
            && storage.containsAttachments(in: NSRange(location: 0, length: storage.length))
    }

    /// Saves as RTFD in place of the RTF file. Views, their carets and the
    /// undo history carry on.
    private func convertToRTFD() {
        guard needsRTFD else { return }
        do {
            try workspace.replace(url, withPackage: rtfdWrapper())
            isDirty = false
            autosaver.cancel()
            loadedDate = modificationDate(url)
        } catch {
            conversionFailed = true
            NSLog("Yomi: converting \(url.path) to RTFD failed: \(error)")
            guard let window = textViews.lazy.compactMap(\.window).first else { return }
            let alert = NSAlert(error: error)
            alert.messageText = "This note couldn\u{2019}t be converted to RTFD, so its images won\u{2019}t be saved."
            alert.informativeText = error.localizedDescription
            alert.beginSheetModal(for: window)
        }
    }

    private func rtfdWrapper() throws -> FileWrapper {
        try storage.fileWrapper(from: NSRange(location: 0, length: storage.length),
                                documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
    }

    // MARK: Disk

    private func reload() {
        loadedDate = modificationDate(url)
        // Replacing text moves every view's caret and drops its selection.
        let selections = textViews.map { ($0, $0.selectedRange()) }
        var change: TextChange?
        if isRich {
            let text = NSMutableAttributedString(attributedString: (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))
                ?? NSAttributedString(string: "This file couldn't be read.", attributes: Self.emptyRichAttributes))
            // Text with no colour would draw black, invisible on the black
            // background: give it the standard text colour (other apps read
            // that back as plain black).
            text.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: text.length)) { color, range, _ in
                if color == nil { text.addAttribute(.foregroundColor, value: NSColor.textColor, range: range) }
            }
            change = TextChange.between(storage.string, text.string)
            storage.setAttributedString(text)
        } else {
            guard let text = readText(url), let found = TextChange.between(storage.string, text) else { return }
            change = found
            storage.replaceCharacters(in: found.range, with: NSAttributedString(string: found.replacement, attributes: Self.plainAttributes))
        }
        undoManager.removeAllActions()
        for (view, selection) in selections { view.setSelectedRange(change?.map(selection) ?? selection) }
    }

    /// Unsaved edits win over a change on disk.
    func fileMayHaveChanged() {
        guard !isDirty, modificationDate(url) != loadedDate else { return }
        reload()
    }

    func flush() { save() }

    private func save() {
        autosaver.cancel()
        guard isDirty else { return }
        let range = NSRange(location: 0, length: storage.length)
        do {
            if !isRich {
                try workspace.write(storage.string, to: url)
            } else if url.pathExtension.lowercased() == "rtfd" {
                try rtfdWrapper().write(to: url, options: .atomic, originalContentsURL: url)
            } else {
                let data = try storage.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
                try data.write(to: url, options: .atomic)
            }
            isDirty = false
            loadedDate = modificationDate(url)
        } catch {
            NSLog("Yomi: saving \(url.path) failed: \(error)")
        }
    }

    func move(to newURL: URL) { url = newURL }
}
