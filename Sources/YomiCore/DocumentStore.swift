import Foundation

/// A file being edited, shared by every view showing it.
@MainActor
public protocol OpenDocument: AnyObject {
    /// Save now if there's anything to save.
    func flush()
    /// Take the file's new contents, unless there are unsaved edits.
    func fileMayHaveChanged()
    /// The file moved on disk: save there from now on.
    func move(to url: URL)
    /// Whether it can go on as a file of that name: its format can be another.
    func canMove(to url: URL) -> Bool

    var url: URL { get }
    /// What the user has to know, or decide.
    var problem: DocumentProblem? { get }
    /// There are edits that aren't on disk. Such a document stays, also when
    /// nothing shows it any more.
    var isDirty: Bool { get }
    /// Tries again to read or save it.
    func tryAgain()
    /// After `unknownEncoding`: edit it, and save it as UTF-8.
    func editAnyway()
    /// After `changedOnDisk`: which one to keep. After `deletedOnDisk`: save
    /// the edits as a new file, or let go of them.
    func keepEdits()
    func takeDisk()
}

extension OpenDocument {
    public func canMove(to url: URL) -> Bool { true }
}

public enum DocumentProblem: Equatable, Sendable {
    /// Saving would replace what can't be seen, so it can't be edited.
    case unreadable
    /// Saving would keep what was misread, so it can't be edited unless the
    /// user says so.
    case unknownEncoding
    /// Saving failed, with why. It's tried again.
    case unsaved(String)
    /// Something else changed it since the first unsaved edit. Nothing is
    /// saved until the user has chosen.
    case changedOnDisk
    /// It's gone, and there are unsaved edits. Saving them would bring back
    /// what somebody deleted, so that's for the user to say too.
    case deletedOnDisk

    /// It waits for the user to choose, unless the file is as it was again.
    public var isChoice: Bool { self == .changedOnDisk || self == .deletedOnDisk }
    public var preventsEditing: Bool { self == .unreadable || self == .unknownEncoding }

    /// Posted by a document when its problem changes.
    public static let didChange = Notification.Name("YomiDocumentProblemDidChange")
}

/// The open documents of one kind: the same one for every view asking for a
/// file. A document lives as long as something shows it.
@MainActor
public final class DocumentStore<Document: OpenDocument> {
    private struct WeakDocument { weak var value: Document? }
    private var documents: [String: WeakDocument] = [:]
    private let open: (URL) -> Document

    public init(open: @escaping (URL) -> Document) { self.open = open }

    private func key(_ url: URL) -> String {
        FileWatcher.canonical(url.standardizedFileURL.resolvingSymlinksInPath().path)
    }

    /// The document for a file, read from disk if it isn't open yet.
    public func document(for url: URL) -> Document {
        let key = key(url)
        if let shared = documents[key]?.value {
            // It may have been open a while: catch up with disk.
            shared.fileMayHaveChanged()
            return shared
        }
        documents = documents.filter { $0.value.value != nil }
        let document = open(url)
        documents[key] = WeakDocument(value: document)
        return document
    }

    public var openDocuments: [Document] { documents.values.compactMap(\.value) }

    public func flushAll() {
        for document in openDocuments { document.flush() }
    }

    /// Files changed on disk.
    public func reloadAll() {
        for document in openDocuments { document.fileMayHaveChanged() }
    }

    /// A file, or a folder holding open files, moved on disk. `new` exists by
    /// now and `old` doesn't.
    public func moved(from old: URL, to new: URL) {
        let oldKey = key(old), newKey = key(new)
        for (key, entry) in documents {
            guard let document = entry.value else { continue }
            let suffix: String
            if key == oldKey { suffix = "" }
            else if key.hasPrefix(oldKey + "/") { suffix = String(key.dropFirst(oldKey.count)) }
            else { continue }
            documents[key] = nil
            let target = suffix.isEmpty ? new : URL(fileURLWithPath: new.path + suffix)
            // Whoever asks for it there gets a new one.
            guard document.canMove(to: target) else { continue }
            documents[newKey + suffix] = entry
            document.move(to: target)
        }
    }
}
