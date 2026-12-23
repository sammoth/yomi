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
    private let read: (URL) -> String?
    private let write: (String, URL) throws -> Void
    private lazy var autosaver = Autosaver(delay: autosaveDelay) { [weak self] in self?.save() }
    private let autosaveDelay: TimeInterval

    public init(url: URL, autosaveDelay: TimeInterval = 1,
                read: @escaping (URL) -> String?, write: @escaping (String, URL) throws -> Void) {
        self.url = url
        self.autosaveDelay = autosaveDelay
        self.read = read
        self.write = write
        let contents = read(url) ?? ""
        text = contents
        savedText = contents
    }

    public var isDirty: Bool { text != savedText }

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
        if observers.count != count { flush() }
    }

    /// An editor changed the text: tell the others and save shortly.
    public func edit(_ newText: String, from editor: TextDocumentObserver?) {
        guard newText != text else { return }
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
        guard isDirty else { return }
        do {
            try write(text, url)
            savedText = text
        } catch {
            NSLog("Yomi: saving \(url.path) failed: \(error)")
        }
    }

    /// Save now if there's anything to save.
    public func flush() { save() }

    /// The file may have changed on disk. Unsaved edits win; otherwise every
    /// editor takes the new text. Disk contents equal to the text (the app's
    /// own save) change nothing.
    public func fileMayHaveChanged() {
        guard let disk = read(url) else { return }
        if disk == text { savedText = disk; return }
        guard !isDirty else { return }
        let old = text
        savedText = disk
        text = disk
        notify(from: old, except: nil)
    }

    public func move(to newURL: URL) { url = newURL }
}
