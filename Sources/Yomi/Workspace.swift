import AppKit
import YomiCore

/// The open root folder: its files, their text, and every write to them.
///
/// Views read `snapshot` and listen for `Workspace.didChange`. Saves go
/// through `write(_:to:)` so the app has one place that touches disk.
@MainActor
final class Workspace {
    static let didChange = Notification.Name("YomiWorkspaceDidChange")
    /// Posted when a (new) root folder is opened.
    static let didOpenRoot = Notification.Name("YomiWorkspaceDidOpenRoot")
    /// Posted when a note was saved as another file; userInfo has the `old`
    /// and `new` URLs.
    static let didReplaceNote = Notification.Name("YomiWorkspaceDidReplaceNote")
    /// userInfo key: `[String]` of absolute paths FSEvents reported.
    static let changedPathsKey = "paths"

    private(set) var root: URL?
    private(set) var snapshot: FolderSnapshot?

    /// The notes being edited, shared by every tab and pane showing them.
    private(set) lazy var textDocuments = DocumentStore { [unowned self] url in
        TextDocument(url: url, read: readText, write: { try self.write($0, to: $1) })
    }
    private(set) lazy var storageDocuments = DocumentStore { [unowned self] url in
        StorageDocument(url: url, workspace: self)
    }

    /// Saves every note with unsaved edits.
    func flushDocuments() {
        textDocuments.flushAll()
        storageDocuments.flushAll()
    }

    private func documentsMoved(from old: URL, to new: URL) {
        textDocuments.moved(from: old, to: new)
        storageDocuments.moved(from: old, to: new)
    }

    private var scanner: FolderScanner?
    private var watcher: FileWatcher?
    private let scanQueue = DispatchQueue(label: "yomi.scan", qos: .userInitiated)
    private var scanGeneration = 0
    private var pendingPaths: [String] = []
    private var scanInFlight = false
    private var rescanQueued = false

    // MARK: Opening

    func open(root newRoot: URL, remember: Bool = true) {
        let resolved = newRoot.standardizedFileURL.resolvingSymlinksInPath()
        watcher?.stop()
        root = resolved
        snapshot = nil
        scanGeneration += 1
        scanner = FolderScanner(root: resolved)
        watcher = FileWatcher(root: resolved) { [weak self] paths in
            self?.filesChanged(paths)
        }
        if remember {
            UserDefaults.standard.set(resolved.path, forKey: "rootPath")
            NSDocumentController.shared.noteNewRecentDocumentURL(resolved)
        }
        NotificationCenter.default.post(name: Self.didOpenRoot, object: self)
        rescan()
    }

    static var lastRoot: URL? {
        guard let path = UserDefaults.standard.string(forKey: "rootPath") else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    // MARK: Scanning

    /// Scan on a background queue, then publish. Scans never overlap; a
    /// change during a scan queues exactly one more.
    func rescan(paths: [String] = []) {
        pendingPaths += paths
        guard let scanner else { return }
        if scanInFlight { rescanQueued = true; return }
        scanInFlight = true
        let generation = scanGeneration
        let paths = pendingPaths
        pendingPaths = []
        scanQueue.async { [weak self] in
            let result = scanner.scan()
            DispatchQueue.main.async {
                guard let self else { return }
                self.scanInFlight = false
                guard generation == self.scanGeneration else { self.rescan(); return }
                self.snapshot = result
                NotificationCenter.default.post(name: Self.didChange, object: self,
                                                userInfo: [Self.changedPathsKey: paths])
                if self.rescanQueued {
                    self.rescanQueued = false
                    self.rescan()
                }
            }
        }
    }

    private func filesChanged(_ paths: [String]) {
        if ProcessInfo.processInfo.environment["YOMI_DEBUG"] != nil { NSLog("Yomi: changed \(paths)") }
        rescan(paths: paths)
    }

    // MARK: Lookup

    func contains(_ url: URL) -> Bool {
        guard let root else { return false }
        let rootPath = FileWatcher.canonical(root.standardizedFileURL.resolvingSymlinksInPath().path)
        let path = FileWatcher.canonical(url.standardizedFileURL.resolvingSymlinksInPath().path)
        return path.hasPrefix(rootPath + "/")
    }

    func entry(for url: URL) -> NoteEntry? {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return snapshot?.entries.first { $0.url.path == path }
    }

    func entry(relativePath: String) -> NoteEntry? {
        snapshot?.entries.first { $0.relativePath == relativePath }
    }

    // MARK: Writing

    /// Atomic write of a note's text. The watcher will report it; views
    /// compare text, so the app's own writes don't cause reloads.
    func write(_ text: String, to url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// The kinds of note Yomi creates: the editable ones.
    enum NewNoteKind {
        case markdown, plainText, richText

        var fileExtension: String {
            switch self {
            case .markdown: "md"
            case .plainText: "txt"
            // RTFD, not RTF: plain RTF can't keep images.
            case .richText: "rtfd"
            }
        }
    }

    /// A new empty note in `folder` (the root when nil), named
    /// `Untitled.<ext>`, `Untitled 2.<ext>`, …
    func createNote(in folder: URL?, kind: NewNoteKind = .markdown) throws -> URL {
        guard let root else { throw CocoaError(.fileNoSuchFile) }
        let url = Self.uniqueURL(in: folder ?? root, name: "Untitled.\(kind.fileExtension)")
        switch kind {
        case .markdown, .plainText:
            try "".write(to: url, atomically: true, encoding: .utf8)
        case .richText:
            let empty = NSAttributedString(string: "")
            let wrapper = try empty.fileWrapper(from: NSRange(location: 0, length: 0),
                                                documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
            try wrapper.write(to: url, options: .atomic, originalContentsURL: nil)
        }
        rescan()
        return url
    }

    func createFolder(in folder: URL?, named name: String) throws -> URL {
        guard let root else { throw CocoaError(.fileNoSuchFile) }
        let url = Self.uniqueURL(in: folder ?? root, name: Self.cleanName(name, fallback: "New Folder"))
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        rescan()
        return url
    }

    /// Renames in place. A file keeps its extension when the new name has
    /// none (`Plan` → `Plan.md`).
    func rename(_ url: URL, to newName: String) throws -> URL {
        var name = Self.cleanName(newName, fallback: url.lastPathComponent)
        let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])).map { ($0.isDirectory ?? false) && !($0.isPackage ?? false) } ?? false
        if !isFolder, (name as NSString).pathExtension.isEmpty, !url.pathExtension.isEmpty {
            name += "." + url.pathExtension
        }
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        if target.path == url.path { return url }
        // A case-only rename on a case-insensitive volume: go via a temporary name.
        if target.path.lowercased() == url.path.lowercased() {
            let temp = url.deletingLastPathComponent().appendingPathComponent(".yomi-rename-\(UUID().uuidString)")
            try FileManager.default.moveItem(at: url, to: temp)
            try FileManager.default.moveItem(at: temp, to: target)
        } else {
            guard !FileManager.default.fileExists(atPath: target.path) else {
                throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: target.path])
            }
            try FileManager.default.moveItem(at: url, to: target)
        }
        documentsMoved(from: url, to: target)
        rescan()
        return target
    }

    /// Writes an RTFD package in place of an RTF file, with the same name
    /// unless that's taken. Open documents and tabs move to it.
    func replace(_ url: URL, withPackage package: FileWrapper) throws {
        let name = url.deletingPathExtension().lastPathComponent + ".rtfd"
        let target = Self.uniqueURL(in: url.deletingLastPathComponent(), name: name)
        try package.write(to: target, options: .atomic, originalContentsURL: nil)
        do { try FileManager.default.removeItem(at: url) } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
        documentsMoved(from: url, to: target)
        NotificationCenter.default.post(name: Self.didReplaceNote, object: self, userInfo: ["old": url, "new": target])
        rescan()
    }

    /// Moves (or copies, for files dragged in from elsewhere) into `folder`,
    /// adding " 2", " 3"… when the name is taken.
    func transfer(_ url: URL, into folder: URL, copy: Bool) throws -> URL {
        if !copy, url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path {
            return url
        }
        let target = Self.uniqueURL(in: folder, name: url.lastPathComponent)
        if copy {
            try FileManager.default.copyItem(at: url, to: target)
        } else {
            try FileManager.default.moveItem(at: url, to: target)
            documentsMoved(from: url, to: target)
        }
        rescan()
        return target
    }

    /// Where files dropped into a note go, beside it.
    nonisolated static let attachmentsFolder = "attachments"

    /// Copies a file into the note's attachments folder and returns the copy.
    /// A file that's already there, the same, isn't copied again.
    func attach(_ file: URL, to note: URL) throws -> URL {
        let folder = note.deletingLastPathComponent().appendingPathComponent(Self.attachmentsFolder, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = MarkdownLink.linkableName(file.lastPathComponent)
        let existing = folder.appendingPathComponent(name)
        if FileManager.default.contentsEqual(atPath: file.path, andPath: existing.path) { return existing }
        let target = Self.uniqueURL(in: folder, name: name)
        try FileManager.default.copyItem(at: file, to: target)
        rescan()
        return target
    }

    func trash(_ urls: [URL]) throws {
        for url in urls {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
        rescan()
    }

    static func uniqueURL(in folder: URL, name: String) -> URL {
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        var url = folder.appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return url
    }

    /// No slashes, no leading dot (which would hide it), no surrounding spaces.
    static func cleanName(_ name: String, fallback: String) -> String {
        var cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        return cleaned.isEmpty ? fallback : cleaned
    }
}
