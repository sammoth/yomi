import AppKit
import YomiCore

/// The open notes folders: their files, the text, and every write to them.
///
/// Views read `snapshot` and listen for `Workspace.didChange`. Saves go
/// through `write(_:to:)` so the app has one place that touches disk.
@MainActor
final class Workspace {
    static let didChange = Notification.Name("YomiWorkspaceDidChange")
    /// Posted when folders are opened, closed or put in another order.
    static let didChangeFolders = Notification.Name("YomiWorkspaceDidChangeFolders")
    /// Posted when a note was saved as another file; userInfo has the `old`
    /// and `new` URLs.
    static let didReplaceNote = Notification.Name("YomiWorkspaceDidReplaceNote")
    /// userInfo key: `[String]` of absolute paths FSEvents reported.
    static let changedPathsKey = "paths"

    /// In the order they're shown.
    private(set) var folders: [NotesFolder] = []
    /// What's in them. Nil until one has been read.
    private(set) var snapshot: LibrarySnapshot? {
        didSet { links = [:]; entriesByPath = nil; knownFilesVersion = nil }
    }
    /// Made when they're first asked for, as each goes through all the notes.
    private var links: [String: NoteLinks] = [:]
    private var entriesByPath: [String: NoteEntry]?
    private var knownFilesVersion: Int?

    /// Another one when there are other files than before, or folders have
    /// other names. Worked out once for all the editors that ask.
    var filesVersion: Int {
        if let knownFilesVersion { return knownFilesVersion }
        var hasher = Hasher()
        for entry in snapshot?.entries ?? [] { hasher.combine(entry.id) }
        for folder in snapshot?.folders ?? [] { hasher.combine(folder.name) }
        let version = hasher.finalize()
        knownFilesVersion = version
        return version
    }

    /// The notes being edited, shared by every tab and pane showing them.
    private(set) lazy var textDocuments = DocumentStore { [unowned self] url in
        TextDocument(url: url, write: { try self.write($0, as: $1, to: $2) }, isReachable: { self.isReachable($0) })
    }
    private(set) lazy var storageDocuments = DocumentStore { [unowned self] url in
        StorageDocument(url: url, workspace: self)
    }

    /// Saves every note with unsaved edits.
    func flushDocuments() {
        textDocuments.flushAll()
        storageDocuments.flushAll()
    }

    /// Notes with edits that couldn't be saved, or wait for the user to choose.
    var unsavedDocuments: [any OpenDocument] {
        flushDocuments()
        return (textDocuments.openDocuments as [any OpenDocument] + storageDocuments.openDocuments).filter(\.isDirty)
    }

    /// Shows what's on disk now in every open note without unsaved edits.
    func reloadDocuments() {
        textDocuments.reloadAll()
        storageDocuments.reloadAll()
    }

    private func documentsMoved(from old: URL, to new: URL) {
        textDocuments.moved(from: old, to: new)
        storageDocuments.moved(from: old, to: new)
        if let path = newNotesPath, let moved = Self.path(path, movedFrom: old, to: new) { newNotesPath = moved }
        movePins(from: old, to: new)
    }

    /// Where something is after a file or folder that it is, or is in, moved;
    /// nil if that's elsewhere.
    private static func path(_ path: String, movedFrom old: URL, to new: URL) -> String? {
        let (path, old) = (FileWatcher.canonical(path), FileWatcher.canonical(NotesFolder.resolved(old).path))
        guard path == old || path.hasPrefix(old + "/") else { return nil }
        return NotesFolder.resolved(new).path + path.dropFirst(old.count)
    }

    init() {
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(checkFolders), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(didBecomeActive), name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    // MARK: Folders

    /// Whether to open the same folders at the next launch.
    private var remembersFolders = true
    private var isOpening = false
    private var openings = 0

    /// Opens these folders in place of those that are open.
    func open(_ urls: [URL], remember: Bool = true) {
        folders.forEach { $0.close() }
        folders = []
        snapshot = nil
        remembersFolders = remember
        for url in urls where problem(adding: url) == nil && !isOpen(url) { folders.append(folder(at: url)) }
        // All of them appear together, unless one is slow to read.
        isOpening = true
        openings += 1
        let opening = openings
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isOpening, self.openings == opening else { return }
                self.isOpening = false
                self.contentChanged([])
            }
        }
        foldersChanged()
    }

    /// Opens another folder besides.
    func add(_ url: URL) throws {
        if let problem = problem(adding: url) { throw problem }
        guard !isOpen(url) else { return }
        folders.append(folder(at: url))
        foldersChanged()
    }

    func remove(_ folder: NotesFolder) {
        folder.close()
        folders.removeAll { $0 === folder }
        foldersChanged()
    }

    /// Puts a folder before the one at `index`, or last.
    func move(_ folder: NotesFolder, to index: Int) {
        guard let from = folders.firstIndex(where: { $0 === folder }) else { return }
        folders.remove(at: from)
        folders.insert(folder, at: min(max(index > from ? index - 1 : index, 0), folders.count))
        foldersChanged()
    }

    private func folder(at url: URL) -> NotesFolder {
        let folder = NotesFolder(url: NotesFolder.resolved(url))
        folder.onChange = { [weak self] paths in self?.contentChanged(paths) }
        return folder
    }

    private func isOpen(_ url: URL) -> Bool { folder(of: url)?.relativePath(of: url) == "" }

    /// Each note is in one notes folder, so they can't be inside each other.
    private func problem(adding url: URL) -> Error? {
        let url = NotesFolder.resolved(url)
        func path(_ url: URL) -> String { FileWatcher.canonical(url.path) + "/" }
        for folder in folders where path(folder.url) != path(url) {
            let (inner, outer) = path(url).hasPrefix(path(folder.url)) ? (url, folder.url) : (folder.url, url)
            guard path(inner).hasPrefix(path(outer)) else { continue }
            return CocoaError(.fileReadUnknown, userInfo: [
                NSLocalizedDescriptionKey: "\u{201C}\(url.lastPathComponent)\u{201D} can\u{2019}t be added.",
                NSLocalizedRecoverySuggestionErrorKey: "\u{201C}\(inner.lastPathComponent)\u{201D} is inside \u{201C}\(outer.lastPathComponent)\u{201D}. One notes folder can\u{2019}t be inside another."])
        }
        return nil
    }

    func setColor(_ color: FolderColor, of folder: NotesFolder) {
        folder.chosenColor = color
        if remembersFolders { Self.save([folder.url.path: color], in: Self.chosenColorsKey) }
        setColors()
        contentChanged([])
    }

    /// Those the user chose, and those folders had without, by path.
    private static let chosenColorsKey = "folderColors", givenColorsKey = "folderColorsGiven"

    private func setColors() {
        func saved(_ key: String, _ folder: NotesFolder) -> FolderColor? {
            guard remembersFolders else { return nil }
            return (UserDefaults.standard.dictionary(forKey: key)?[folder.url.path] as? String).flatMap(FolderColor.init)
        }
        let colors = FolderColor.assign(chosen: folders.map { $0.chosenColor ?? saved(Self.chosenColorsKey, $0) },
                                        before: folders.map { $0.color ?? saved(Self.givenColorsKey, $0) })
        for (folder, color) in zip(folders, colors) { folder.color = color }
        // One alone doesn't show its colour.
        if remembersFolders, folders.count > 1 {
            Self.save(Dictionary(zip(folders.map(\.url.path), colors), uniquingKeysWith: { a, _ in a }), in: Self.givenColorsKey)
        }
    }

    private static func save(_ colors: [String: FolderColor], in key: String) {
        let all = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        UserDefaults.standard.set(all.merging(colors.mapValues(\.rawValue)) { _, new in new }, forKey: key)
    }

    /// The colour that tells what's in a folder from the others' files; nil
    /// without others.
    func color(of url: URL) -> FolderColor? { folders.count > 1 ? folder(of: url)?.color : nil }

    /// The open notes folder at a path.
    func folder(at path: String?) -> NotesFolder? { path.flatMap { path in folders.first { $0.url.path == path } } }

    // MARK: The folder for new notes

    private static let newNotesKey = "newNotesFolder"
    private var newNotesPathInTest: String?

    /// Kept while the folder isn't there, as it may come back.
    private var newNotesPath: String? {
        get { remembersFolders ? UserDefaults.standard.string(forKey: Self.newNotesKey) : newNotesPathInTest }
        set { if remembersFolders { UserDefaults.standard.set(newValue, forKey: Self.newNotesKey) } else { newNotesPathInTest = newValue } }
    }

    /// Where new notes go when no folder is asked for. Nil if none was chosen,
    /// or it isn't there or open now.
    var folderForNewNotes: URL? {
        guard let path = newNotesPath else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        return NotesFolder.exists(url) && folder(of: url) != nil ? url : nil
    }

    func isForNewNotes(_ folder: URL) -> Bool {
        newNotesPath.map { FileWatcher.canonical($0) == FileWatcher.canonical(NotesFolder.resolved(folder).path) } ?? false
    }

    /// Nil has them go beside the open note again.
    func useForNewNotes(_ folder: URL?) {
        newNotesPath = folder.map { NotesFolder.resolved($0).path }
        contentChanged([])
    }

    // MARK: Pinning

    func isPinnedInList(_ entry: NoteEntry) -> Bool { snapshot?.pinnedInList.contains(entry.id) ?? false }
    func isPinnedInFolder(_ url: URL) -> Bool { snapshot?.pinnedInFolders.contains(url.path) ?? false }

    /// To the top of the list of notes, or not any more.
    func setPinnedInList(_ isPinned: Bool, _ entry: NoteEntry) throws {
        guard let folder = folder(of: entry.url) else { return }
        try Pins.setInList(isPinned, entry.relativePath, in: folder.url)
        rescan()
    }

    /// To the top of the folder it's in, or not any more.
    func setPinnedInFolder(_ isPinned: Bool, _ url: URL) throws {
        try Pins.setInFolder(isPinned, url)
        rescan()
    }

    /// After something moved, or is gone. A pin that's lost isn't worth
    /// stopping for.
    private func movePins(from old: URL, to new: URL?) {
        func place(_ url: URL) -> (root: URL, path: String)? {
            // The old one isn't there, so only its folder can be resolved.
            let url = NotesFolder.resolved(url.deletingLastPathComponent()).appendingPathComponent(url.lastPathComponent)
            guard let folder = folder(of: url), let path = folder.relativePath(of: url), !path.isEmpty else { return nil }
            return (folder.url, path)
        }
        guard let from = place(old) else { return }
        try? Pins.moved(from: from, to: new.flatMap(place))
    }

    private static let foldersKey = "rootPaths"

    private func foldersChanged() {
        NotesFolder.setNames(folders)
        setColors()
        if remembersFolders {
            UserDefaults.standard.set(folders.map(\.url.path), forKey: Self.foldersKey)
            folders.forEach { NSDocumentController.shared.noteNewRecentDocumentURL($0.url) }
        }
        NotificationCenter.default.post(name: Self.didChangeFolders, object: self)
        contentChanged([])
    }

    /// The folders open at the last launch, wherever they are now.
    static var lastFolders: [URL] {
        if let paths = UserDefaults.standard.stringArray(forKey: foldersKey) { return paths.map { URL(fileURLWithPath: $0, isDirectory: true) } }
        // Before there could be several.
        guard let path = UserDefaults.standard.string(forKey: "rootPath") else { return [] }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        return NotesFolder.exists(url) ? [url] : []
    }

    @objc private func checkFolders() { folders.forEach { $0.checkAvailable() } }

    /// Something may have been committed in a terminal.
    @objc private func didBecomeActive() {
        checkFolders()
        folders.forEach { $0.checkDates() }
    }

    private func contentChanged(_ paths: [String]) {
        if isOpening {
            if folders.contains(where: { $0.snapshot == nil }) { return }
            isOpening = false
        }
        let read = folders.compactMap { folder in folder.snapshot.map { LibrarySnapshot.Folder(name: folder.name, color: folder.color ?? .blue, content: $0) } }
        snapshot = read.isEmpty ? nil : LibrarySnapshot(read)
        NotificationCenter.default.post(name: Self.didChange, object: self, userInfo: [Self.changedPathsKey: paths])
    }

    /// Reads the folders again, after the app changed something in them.
    func rescan() { folders.forEach { $0.scan() } }

    // MARK: Lookup

    /// The notes folder something is in, or is.
    func folder(of url: URL) -> NotesFolder? { folders.first { $0.relativePath(of: url) != nil } }

    /// The one a saved tab was in.
    func folder(of tab: SavedLayout.Tab) -> NotesFolder? {
        guard let root = tab.root else { return folders.first }
        return self.folder(at: root)
    }

    func contains(_ url: URL) -> Bool { folder(of: url)?.relativePath(of: url).map { !$0.isEmpty } ?? false }

    /// The folder a note is in, as shown.
    func place(of entry: NoteEntry) -> String { snapshot?.place(of: entry) ?? entry.folderPath }

    func entry(for url: URL) -> NoteEntry? {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        if entriesByPath == nil { entriesByPath = Dictionary((snapshot?.entries ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
        return entriesByPath?[path]
    }

    /// Where links go from the notes in a notes folder.
    func links(from root: URL?) -> NoteLinks {
        let key = root?.path ?? ""
        if let known = links[key] { return known }
        let new = NoteLinks(snapshot: snapshot, root: root)
        links[key] = new
        return new
    }

    // MARK: Writing

    /// The folder a note was in may have been deleted with it.
    func makeFolder(for url: URL) throws {
        let parent = url.deletingLastPathComponent()
        if folder(of: url).map({ NotesFolder.exists($0.url) }) == true, !NotesFolder.exists(parent) {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
    }

    /// Atomic write of a note's text. The watcher will report it; views
    /// compare text, so the app's own writes don't cause reloads.
    func write(_ text: String, as encoding: TextFile.Encoding = .utf8, to url: URL) throws {
        try makeFolder(for: url)
        try TextFile.data(text, as: encoding).write(to: url, options: .atomic)
    }

    /// False when its notes folder isn't there: it's on a disk that was
    /// disconnected, say.
    func isReachable(_ url: URL) -> Bool { folder(of: url).map { NotesFolder.exists($0.url) } ?? true }

    /// The kinds of note Yomi creates: the editable ones.
    enum NewNoteKind {
        case markdown, plainText, richText, diagram

        var fileExtension: String {
            switch self {
            case .markdown: "md"
            case .plainText: "txt"
            // RTFD, not RTF: plain RTF can't keep images.
            case .richText: "rtfd"
            case .diagram: "mmd"
            }
        }
    }

    /// A new empty note in `folder`, named
    /// `Untitled.<ext>`, `Untitled 2.<ext>`, …
    func createNote(in folder: URL, kind: NewNoteKind = .markdown) throws -> URL {
        let url = Self.uniqueURL(in: folder, name: "Untitled.\(kind.fileExtension)")
        switch kind {
        case .markdown, .plainText:
            try "".write(to: url, atomically: true, encoding: .utf8)
        case .diagram:
            try "flowchart TD\n".write(to: url, atomically: true, encoding: .utf8)
        case .richText:
            let empty = NSAttributedString(string: "")
            let wrapper = try empty.fileWrapper(from: NSRange(location: 0, length: 0),
                                                documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
            try wrapper.write(to: url, options: .atomic, originalContentsURL: nil)
        }
        rescan()
        return url
    }

    /// A new markdown note with something in it already.
    func createNote(in folder: URL, named name: String, text: String) throws -> URL {
        let url = Self.uniqueURL(in: folder, name: Self.cleanName(name, fallback: "Untitled") + ".md")
        try write(text, to: url)
        rescan()
        return url
    }

    func createDiagram(in folder: URL, named name: String, code: String) throws -> URL {
        let url = Self.uniqueURL(in: folder, name: Self.cleanName(name, fallback: "Untitled") + ".mmd")
        try write(code, to: url)
        rescan()
        return url
    }

    func createFolder(in folder: URL, named name: String) throws -> URL {
        let url = Self.uniqueURL(in: folder, name: Self.cleanName(name, fallback: "New Folder"), isFolder: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        rescan()
        return url
    }

    /// Renames in place. A file keeps its extension when the new name has
    /// none (`Plan` → `Plan.md`): see `NoteKind.fileName`.
    func rename(_ url: URL, to newName: String) throws -> URL {
        var name = Self.cleanName(newName, fallback: url.lastPathComponent)
        if !Self.isFolder(url) {
            name = NoteKind.fileName(renaming: url.lastPathComponent, to: name, isPackage: NotesFolder.exists(url))
        }
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        if target.path == url.path { return url }
        if target.path.lowercased() == url.path.lowercased() {
            try CaseRename.rename(url, to: target)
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
        try makeFolder(for: target)
        try package.write(to: target, options: .atomic, originalContentsURL: nil)
        do { if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) } } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
        documentsMoved(from: url, to: target)
        NotificationCenter.default.post(name: Self.didReplaceNote, object: self, userInfo: ["old": url, "new": target])
        rescan()
    }

    /// A file as it was in a commit, read from git and ready to be written.
    struct OldVersion: Sendable {
        let version: GitRepository.Version
        fileprivate enum Contents { case file(Data), package([String: Data]) }
        fileprivate let contents: Contents

        /// As of a commit, or before one that deleted it. Git takes its time.
        init(of file: Comparison.File, at commit: String, in repository: GitRepository) throws {
            let source = repository.contents(of: file.path, at: commit) != nil ? (file.path, commit) : (file.oldPath, file.old ?? commit)
            func read(_ path: String) throws -> Data {
                guard let data = repository.contents(of: path, at: source.1) else { throw Self.missing(file) }
                return data
            }
            // A rich text note's package goes back whole, with its pictures.
            let package = Comparison.shownPath(source.0)
            version = try repository.version(of: package, at: source.1)
            if package == source.0 {
                contents = .file(try read(source.0))
            } else {
                var files: [String: Data] = [:]
                for path in try repository.files(in: package, at: source.1) { files[String(path.dropFirst(package.count + 1))] = try read(path) }
                guard files["TXT.rtf"] != nil else { throw Self.missing(file) }
                contents = .package(files)
            }
        }

        private static func missing(_ file: Comparison.File) -> Error {
            CocoaError(.fileReadNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "That version of \u{201C}\(Comparison.shownPath(file.path))\u{201D} couldn\u{2019}t be read from git."])
        }
    }

    /// Writes it in place of what's there.
    func restore(_ old: OldVersion, to target: URL) throws {
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        switch old.contents {
        case .file(let data): try data.write(to: target, options: .atomic)
        case .package(let files):
            let wrapper = FileWrapper(directoryWithFileWrappers: [:])
            for (name, data) in files { wrapper.addRegularFile(withContents: data, preferredFilename: name) }
            try wrapper.write(to: target, options: .atomic, originalContentsURL: nil)
        }
        rescan()
    }

    /// Moves (or copies, for files dragged in from elsewhere) into `folder`,
    /// adding " 2", " 3"… when the name is taken.
    func transfer(_ url: URL, into folder: URL, copy: Bool) throws -> URL {
        if !copy, url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path {
            return url
        }
        let target = Self.uniqueURL(in: folder, name: url.lastPathComponent, isFolder: Self.isFolder(url))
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
    nonisolated static let attachmentsFolder = NoteLinks.attachmentsFolder

    /// Copies a file into the note's attachments folder and returns the copy.
    /// A file that's already there, the same, isn't copied again.
    func attach(_ file: URL, to note: URL) throws -> URL {
        let folder = try makeAttachmentsFolder(in: note.deletingLastPathComponent())
        let name = MarkdownLink.linkableName(file.lastPathComponent)
        let existing = folder.appendingPathComponent(name)
        if FileManager.default.contentsEqual(atPath: file.path, andPath: existing.path) { return existing }
        let target = Self.uniqueURL(in: folder, name: name)
        try FileManager.default.copyItem(at: file, to: target)
        rescan()
        return target
    }

    /// Writes a new file in the attachments of the notes in `folder`.
    func attach(_ data: Data, named name: String, in folder: URL) throws -> URL {
        let target = Self.uniqueURL(in: try makeAttachmentsFolder(in: folder), name: name)
        try data.write(to: target, options: .atomic)
        rescan()
        return target
    }

    private func makeAttachmentsFolder(in folder: URL) throws -> URL {
        let attachments = folder.appendingPathComponent(Self.attachmentsFolder, isDirectory: true)
        try FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: true)
        return attachments
    }

    func trash(_ url: URL) throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        movePins(from: url, to: nil)
        if let path = newNotesPath, Self.path(path, movedFrom: url, to: url) != nil { newNotesPath = nil }
    }

    /// Not a package, which counts as a file.
    static func isFolder(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return values?.isDirectory == true && values?.isPackage != true
    }

    /// A folder's name has no extension: "v1.2" becomes "v1.2 2".
    static func uniqueURL(in folder: URL, name: String, isFolder: Bool = false) -> URL {
        let ext = isFolder ? "" : (name as NSString).pathExtension
        let base = isFolder ? name : (name as NSString).deletingPathExtension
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
