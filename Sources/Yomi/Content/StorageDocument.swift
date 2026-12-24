import AppKit
import YomiCore

/// Modification date, for noticing changes made by other apps to files
/// that can't be compared as text.
func modificationDate(_ url: URL) -> Date? { FolderScanner.modificationDate(of: url) }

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
    private let isWritable: Bool
    var isEditable: Bool { isWritable && problem?.preventsEditing != true }
    private let isRich: Bool
    private(set) var isDirty = false
    /// Plain text only: how it's written, and what's on disk as far as we know.
    private var encoding = TextFile.Encoding.utf8
    private var savedText = ""
    /// The user is fine with an encoding that's `unknown`.
    private var editsAnyway = false
    private(set) var problem: DocumentProblem? {
        didSet {
            // The edits are nowhere else.
            kept = isDirty && problem != nil ? self : nil
            guard problem != oldValue else { return }
            updateViews()
            NotificationCenter.default.post(name: DocumentProblem.didChange, object: self)
        }
    }
    private var kept: StorageDocument?
    private lazy var retrier = Autosaver(delay: 5) { [weak self] in self?.save() }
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
        isWritable = Self.isWritable(url)
        reload()
        // Undo can change the text through a view that has since closed, so
        // no view would report it.
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            undoObservers.append(NotificationCenter.default.addObserver(forName: name, object: undoManager, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.edited(in: nil) }
            })
        }
    }

    private static func isWritable(_ url: URL) -> Bool {
        NoteKind(url: url) != .richText || ["rtf", "rtfd"].contains(url.pathExtension.lowercased())
    }

    deinit { undoObservers.forEach(NotificationCenter.default.removeObserver) }

    private var textViews: [NSTextView] {
        storage.layoutManagers.flatMap(\.textContainers).compactMap(\.textView)
    }

    private func updateViews() { for view in textViews { view.isEditable = isEditable } }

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
        if let choice { return problem = choice }
        do {
            try workspace.replace(url, withPackage: rtfdWrapper())
            saved()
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

    private enum Loaded { case plain(TextFile), rich(NSAttributedString), missing, unreadable }

    private func read() -> Loaded {
        guard isRich else {
            return switch TextFile.read(url) {
            case .text(let file): .plain(file)
            case .missing: .missing
            case .unreadable: .unreadable
            }
        }
        // An empty file isn't valid RTF, but an empty note.
        if url.pathExtension.lowercased() == "rtf", (try? Data(contentsOf: url))?.isEmpty == true { return .rich(NSAttributedString()) }
        return (try? NSAttributedString(url: url, options: [:], documentAttributes: nil)).map(Loaded.rich) ?? .unreadable
    }

    private func reload() {
        let loaded = read()
        // Replacing text moves every view's caret and drops its selection.
        let selections = textViews.map { ($0, $0.selectedRange()) }
        var change: TextChange?
        switch loaded {
        case .missing: return
        case .unreadable:
            // What it was stays on show.
            problem = .unreadable
            return
        case .rich(let rich):
            let text = NSMutableAttributedString(attributedString: rich)
            // Text with no colour would draw black, invisible on the black
            // background: give it the standard text colour (other apps read
            // that back as plain black).
            text.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: text.length)) { color, range, _ in
                if color == nil { text.addAttribute(.foregroundColor, value: NSColor.textColor, range: range) }
            }
            change = TextChange.between(storage.string, text.string)
            storage.setAttributedString(text)
        case .plain(let file):
            (savedText, encoding) = (file.text, file.encoding)
            change = TextChange.between(storage.string, file.text)
            if let change {
                storage.replaceCharacters(in: change.range, with: NSAttributedString(string: change.replacement, attributes: Self.plainAttributes))
            }
        }
        loadedDate = modificationDate(url)
        isDirty = false
        problem = !isRich && encoding == .unknown && !editsAnyway ? .unknownEncoding : nil
        guard isRich || change != nil else { return }
        undoManager.removeAllActions()
        for (view, selection) in selections { view.setSelectedRange(change?.map(selection) ?? selection) }
    }

    /// Something else wrote the file since it was read or saved here.
    private var changedOnDisk: Bool {
        guard let date = modificationDate(url), date != loadedDate else { return false }
        // Only its date, perhaps.
        if !isRich, case .text(let file) = TextFile.read(url) { return !file.text.isExactly(savedText) && !file.text.isExactly(storage.string) }
        return true
    }

    /// It was there before, and somebody deleted it.
    private var isDeleted: Bool { loadedDate != nil && modificationDate(url) == nil && workspace.isReachable(url) }

    /// What the user has to choose about before the edits are saved.
    private var choice: DocumentProblem? { changedOnDisk ? .changedOnDisk : isDeleted ? .deletedOnDisk : nil }

    /// If there are unsaved edits, the user is to choose.
    func fileMayHaveChanged() {
        if isDirty {
            if let choice { problem = choice }
            // It was changed back.
            else if problem?.isChoice == true { save() }
        } else if modificationDate(url) == nil, loadedDate != nil {
            // Gone, with nothing to lose.
        } else if problem == .unreadable || modificationDate(url) != loadedDate { reload() }
    }

    func flush() { save() }

    private func save() {
        autosaver.cancel()
        retrier.cancel()
        guard isDirty else { return }
        if let choice { return problem = choice }
        // Replacing a file only takes a folder that can be written to.
        if FileManager.default.fileExists(atPath: url.path), !FileManager.default.isReadableFile(atPath: url.path) {
            return failed("The file can\u{2019}t be read.")
        }
        let range = NSRange(location: 0, length: storage.length)
        do {
            if !isRich {
                try workspace.write(storage.string, as: encoding, to: url)
                savedText = storage.string
                if encoding == .unknown { encoding = .utf8 }
            } else if url.pathExtension.lowercased() == "rtfd" {
                try workspace.makeFolder(for: url)
                try rtfdWrapper().write(to: url, options: .atomic, originalContentsURL: url)
            } else {
                let data = try storage.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
                try workspace.makeFolder(for: url)
                try data.write(to: url, options: .atomic)
            }
            saved()
        } catch {
            NSLog("Yomi: saving \(url.path) failed: \(error)")
            failed(error.localizedDescription)
        }
    }

    private func saved() {
        autosaver.cancel()
        retrier.cancel()
        isDirty = false
        loadedDate = modificationDate(url)
        problem = nil
    }

    private func failed(_ reason: String) {
        problem = .unsaved(reason)
        retrier.schedule()
    }

    // MARK: Problems

    func tryAgain() { if isDirty { save() } else { reload() } }

    func editAnyway() {
        editsAnyway = true
        if problem == .unknownEncoding { problem = nil }
    }

    func keepEdits() {
        loadedDate = modificationDate(url)
        if needsRTFD { convertToRTFD() } else { save() }
    }

    func takeDisk() {
        if modificationDate(url) != nil { reload() }
        else if problem == .deletedOnDisk {
            autosaver.cancel()
            isDirty = false
            problem = nil
        // These edits are all there is.
        } else { save() }
    }

    /// A text view stopped showing it. If that was the last, there'd be nowhere
    /// left to choose, so nothing is lost.
    func leftView() {
        flush()
        if problem == .deletedOnDisk, textViews.isEmpty { keepEdits() }
    }

    func move(to newURL: URL) { url = newURL }
    func canMove(to newURL: URL) -> Bool { isRich == (NoteKind(url: newURL) == .richText) && isWritable == Self.isWritable(newURL) }
}
