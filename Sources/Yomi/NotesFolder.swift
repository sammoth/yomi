import Foundation
import YomiCore

/// One open notes folder: watches it, and reads it again when it changes.
@MainActor
final class NotesFolder {
    /// With symlinks resolved.
    let url: URL
    private(set) var name: String
    /// Set by the workspace, unlike the others' unless one was chosen.
    var color: FolderColor?
    var chosenColor: FolderColor?
    /// Nil until it's been read.
    private(set) var snapshot: FolderSnapshot?
    /// It isn't there: its disk isn't connected, say.
    private(set) var isMissing = false
    /// It was read again, after changes at these paths.
    var onChange: (([String]) -> Void)?

    private let scanner: FolderScanner
    private let dates: GitDates
    /// Finds the text in pictures and PDFs, after each scan.
    private var reader: FileTextReader!
    private var fileTexts: [String: FileText] = [:]
    private var watcher: FileWatcher?
    private let queue = DispatchQueue(label: "yomi.scan", qos: .userInitiated)
    private var pendingPaths: [String] = []
    private var isScanning = false
    private var isStale = false
    /// Something may have changed besides what git has.
    private var isChanged = false
    private var isClosed = false
    /// Waiting for a scan that has yet to start.
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(url: URL) {
        self.url = url
        name = url.lastPathComponent
        scanner = FolderScanner(root: url)
        dates = GitDates(root: url)
        isMissing = !Self.exists(url)
        reader = FileTextReader(root: url) { [weak self] texts in
            DispatchQueue.main.async {
                guard let self, !self.isClosed else { return }
                self.fileTexts = texts
                guard self.snapshot != nil else { return }
                self.snapshot?.fileTexts = texts
                self.onChange?([])
            }
        }
        if !isMissing { watch() }
        scan()
    }

    nonisolated static func resolved(_ url: URL) -> URL { url.standardizedFileURL.resolvingSymlinksInPath() }

    /// Also before a scan finds out that its disk is gone.
    var isAvailable: Bool { !isMissing && Self.exists(url) }

    nonisolated static func exists(_ url: URL) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue
    }

    static func setNames(_ folders: [NotesFolder]) {
        for (folder, name) in zip(folders, LibrarySnapshot.names(for: folders.map(\.url))) { folder.name = name }
    }

    private func watch() {
        watcher?.stop()
        watcher = FileWatcher(root: url) { [weak self] paths in
            if ProcessInfo.processInfo.environment["YOMI_DEBUG"] != nil { NSLog("Yomi: changed \(paths)") }
            self?.scan(paths: paths)
        }
    }

    func close() {
        isClosed = true
        watcher?.stop()
        reader.close()
        waiting.forEach { $0.resume() }
        waiting = []
    }

    /// Reads the folder in the background. One scan at a time; a change
    /// during one queues exactly one more.
    func scan(paths: [String] = []) {
        isChanged = true
        startScan(paths)
    }

    /// After a commit, which can change the notes' dates and nothing else. The
    /// watcher doesn't report those.
    func checkDates() { startScan([]) }

    /// Returns once `snapshot` has what's on disk now.
    func update() async {
        if isClosed { return }
        await withCheckedContinuation {
            waiting.append($0)
            startScan([])
        }
    }

    private func startScan(_ paths: [String]) {
        guard !isClosed else { return }
        pendingPaths += paths
        if isScanning { isStale = true; return }
        isScanning = true
        let paths = pendingPaths
        pendingPaths = []
        let isChanged = isChanged
        self.isChanged = false
        let done = waiting
        waiting = []
        let (url, scanner, dates) = (url, scanner, dates)
        queue.async { [weak self] in
            let isThere = Self.exists(url)
            let files = isThere ? scanner.scan() : FolderSnapshot(root: url)
            // The first time, a long history doesn't hold up the notes.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                guard let self, !self.isClosed, self.snapshot == nil else { return }
                self.snapshot = files
                self.onChange?([])
            }
            let result = isThere ? dates.dated(files) : files
            DispatchQueue.main.async {
                defer { done.forEach { $0.resume() } }
                guard let self, !self.isClosed else { return }
                self.isScanning = false
                let isSame = !isChanged && self.snapshot.map { $0.entries == result.entries && $0.folders == result.folders && $0.texts == result.texts && $0.pins == result.pins } == true
                    && self.isMissing == !isThere
                self.snapshot = result
                self.snapshot?.fileTexts = self.fileTexts
                if isThere, self.isMissing { self.watch() }
                self.isMissing = !isThere
                if !isSame { self.onChange?(paths) }
                if isThere { self.reader.update(result.entries) }
                if self.isStale {
                    self.isStale = false
                    self.startScan([])
                }
            }
        }
    }

    /// Looks again whether it's there.
    func checkAvailable() {
        if Self.exists(url) == isMissing { scan() }
    }

    /// The path of something in the folder, from it; "" for the folder
    /// itself and nil for what's elsewhere.
    func relativePath(of file: URL) -> String? {
        let root = FileWatcher.canonical(url.path)
        let path = FileWatcher.canonical(Self.resolved(file).path)
        if path == root { return "" }
        return path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : nil
    }
}
