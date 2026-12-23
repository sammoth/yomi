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
            documents[newKey + suffix] = entry
            document.move(to: suffix.isEmpty ? new : URL(fileURLWithPath: new.path + suffix))
        }
    }
}
