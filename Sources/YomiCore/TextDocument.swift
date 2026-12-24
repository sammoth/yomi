import Foundation

/// An editor showing a `TextDocument`.
@MainActor
public protocol TextDocumentObserver: AnyObject {
    /// The text changed somewhere other than in this editor: in another
    /// editor, or on disk.
    func textDocument(_ document: TextDocument, didChange change: TextChange)
}

/// One open text file. Every editor showing the file shares its document, so
/// there is one text, one set of unsaved edits and one autosave, however
/// many tabs and panes show it.
@MainActor
public final class TextDocument: OpenDocument {
    public private(set) var url: URL
    public private(set) var text: String
    /// What's on disk, as far as the app knows.
    public private(set) var savedText: String

    private struct WeakObserver { weak var value: TextDocumentObserver? }
    private var observers: [WeakObserver] = []
    private var encoding = TextFile.Encoding.utf8
    /// The user is fine with one that's `unknown`.
    private var editsAnyway = false
    /// The file was there, so if it isn't now, it was deleted.
    private var wasOnDisk = false
    /// It's to be saved as it is, also with nothing changed in it.
    private var isWanted = false
    private let read: (URL) -> TextFile.Contents
    private let write: (String, TextFile.Encoding, URL) throws -> Void
    private let isReachable: (URL) -> Bool
    private lazy var autosaver = Autosaver(delay: autosaveDelay) { [weak self] in self?.save() }
    private let autosaveDelay: TimeInterval
    private lazy var retrier = Autosaver(delay: 5) { [weak self] in self?.save() }

    public private(set) var problem: DocumentProblem? {
        didSet {
            // The edits are nowhere else.
            kept = isDirty && problem != nil ? self : nil
            if problem != oldValue { NotificationCenter.default.post(name: DocumentProblem.didChange, object: self) }
        }
    }
    private var kept: TextDocument?

    /// `isReachable` is false for a file whose disk isn't connected.
    public init(url: URL, autosaveDelay: TimeInterval = 1,
                read: @escaping (URL) -> TextFile.Contents = TextFile.read,
                write: @escaping (String, TextFile.Encoding, URL) throws -> Void,
                isReachable: @escaping (URL) -> Bool = { _ in true }) {
        self.url = url
        self.autosaveDelay = autosaveDelay
        self.read = read
        self.write = write
        self.isReachable = isReachable
        (text, savedText) = ("", "")
        switch read(url) {
        case .text(let file):
            (text, savedText, encoding) = (file.text, file.text, file.encoding)
            wasOnDisk = true
            if encoding == .unknown { problem = .unknownEncoding }
        case .missing: break
        case .unreadable: problem = .unreadable
        }
    }

    public var isDirty: Bool { isWanted || !text.isExactly(savedText) }

    // MARK: Editors

    public func addObserver(_ observer: TextDocumentObserver) {
        removeObserver(observer)
        observers.append(WeakObserver(value: observer))
    }

    /// The editor stopped showing this file. Saves what's unsaved, since it
    /// may have been the last one.
    public func removeObserver(_ observer: TextDocumentObserver) {
        let count = observers.count
        observers.removeAll { $0.value == nil || $0.value === observer }
        guard observers.count != count else { return }
        flush()
        // There'd be nowhere left to choose, so nothing is lost.
        if observers.isEmpty, isDirty, problem == .deletedOnDisk { keepEdits() }
    }

    /// An editor changed the text: tell the others and save shortly.
    public func edit(_ newText: String, from editor: TextDocumentObserver?) {
        guard !newText.isExactly(text), problem?.preventsEditing != true else { return }
        let old = text
        text = newText
        autosaver.schedule()
        notify(from: old, except: editor)
    }

    private func notify(from old: String, except editor: TextDocumentObserver?) {
        let others = observers.compactMap(\.value).filter { $0 !== editor }
        guard !others.isEmpty, let change = TextChange.between(old, text) else { return }
        for other in others { other.textDocument(self, didChange: change) }
    }

    // MARK: Disk

    private func save() {
        autosaver.cancel()
        retrier.cancel()
        guard isDirty else {
            // The edits were undone: there's nothing to save or to choose.
            if let problem, !problem.preventsEditing { fileMayHaveChanged() }
            return
        }
        switch read(url) {
        case .text(let disk) where !disk.text.isExactly(savedText) && !disk.text.isExactly(text):
            problem = .changedOnDisk
            return
        case .unreadable:
            failed("The file can\u{2019}t be read.")
            return
        case .missing where isDeleted:
            problem = .deletedOnDisk
            return
        case .text, .missing: break
        }
        do {
            try write(text, encoding, url)
            savedText = text
            wasOnDisk = true
            isWanted = false
            if encoding == .unknown { encoding = .utf8 }
            problem = nil
        } catch {
            NSLog("Yomi: saving \(url.path) failed: \(error)")
            failed(error.localizedDescription)
        }
    }

    /// Given that it isn't there.
    private var isDeleted: Bool { wasOnDisk && isReachable(url) }

    private func failed(_ reason: String) {
        problem = .unsaved(reason)
        retrier.schedule()
    }

    /// Save now if there's anything to save.
    public func flush() { save() }

    /// The file may have changed on disk. If there are unsaved edits, the user
    /// is to choose; otherwise every editor takes the new text. Disk contents
    /// equal to the text (the app's own save) change nothing.
    public func fileMayHaveChanged() {
        let disk: TextFile
        switch read(url) {
        case .text(let file): disk = file
        case .missing:
            if isDirty, isDeleted { problem = .deletedOnDisk }
            return
        case .unreadable:
            if !isDirty { problem = .unreadable }
            return
        }
        if isDirty, !disk.text.isExactly(text) {
            if !disk.text.isExactly(savedText) { problem = .changedOnDisk }
            // It was changed back.
            else if problem?.isChoice == true { save() }
            return
        }
        take(disk)
    }

    private func take(_ disk: TextFile) {
        let old = text
        (text, savedText, encoding) = (disk.text, disk.text, disk.encoding)
        wasOnDisk = true
        isWanted = false
        problem = encoding == .unknown && !editsAnyway ? .unknownEncoding : nil
        notify(from: old, except: nil)
    }

    // MARK: Problems

    public func tryAgain() { if isDirty { save() } else { fileMayHaveChanged() } }

    public func editAnyway() {
        editsAnyway = true
        if problem == .unknownEncoding { problem = nil }
    }

    public func keepEdits() {
        switch read(url) {
        case .text(let disk): savedText = disk.text
        case .missing: (wasOnDisk, isWanted) = (false, true)
        case .unreadable: break
        }
        save()
        // They may be the same by now.
        if !isDirty { problem = nil }
    }

    public func takeDisk() {
        switch read(url) {
        case .text(let disk): take(disk)
        case .missing where problem == .deletedOnDisk:
            autosaver.cancel()
            let old = text
            text = savedText
            problem = nil
            notify(from: old, except: nil)
        // These edits are all there is.
        case .missing, .unreadable: save()
        }
    }

    public func move(to newURL: URL) { url = newURL }
}
