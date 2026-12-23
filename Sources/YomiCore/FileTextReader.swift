import CryptoKit
import Foundation
import os

/// Reads the text in a notes folder's pictures and PDFs in the background,
/// and keeps it.
///
/// It's kept in the notes folder, in `.yomi-text`, so that it's never
/// anywhere the notes aren't: it goes when they do. Git leaves the folder
/// alone. There's a file for each picture or PDF, named for a fingerprint of
/// what's in it, so those that are moved, renamed or copied aren't read
/// again; it's deleted when no file has those contents any more. Where
/// nothing can be written, the text is only kept in memory.
public final class FileTextReader: @unchecked Sendable {
    public static let folderName = ".yomi-text"

    private struct State {
        var entries: [NoteEntry]?
        var isClosed = false
    }

    /// Which contents a file had when it was last looked at.
    struct Stamp: Codable, Equatable {
        let size: Int
        let modified: Double
        let fingerprint: String
    }

    private let root: URL
    private let folder: URL
    private let queue = DispatchQueue(label: "yomi.text", qos: .utility)
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let onChange: @Sendable ([String: FileText]) -> Void
    /// Reads a file's contents; replaced in tests.
    private let read: @Sendable (Data, NoteEntry) -> FileText?

    // Used on the queue only.
    /// By path from the notes folder. Nil until they're loaded.
    private var stamps: [String: Stamp]?
    /// By fingerprint.
    private var texts: [String: FileText] = [:]
    /// Those that couldn't be read. They're tried again the next time Yomi
    /// opens.
    private var unreadable: Set<String> = []
    private var published: [String: FileText] = [:]
    private var lastPublished = Date.distantPast

    /// Larger files aren't read.
    private static let maxSize = 200_000_000
    /// Each change has the app draw things again: not after every picture.
    private static let interval: TimeInterval = 2

    /// `onChange` gets all the texts, by `NoteEntry.id`, on the reader's own
    /// queue.
    public convenience init(root: URL, onChange: @escaping @Sendable ([String: FileText]) -> Void) {
        self.init(root: root, read: { FileText.read($0, kind: $1.kind, isSVG: $1.url.pathExtension.lowercased() == "svg") }, onChange: onChange)
    }

    init(root: URL, read: @escaping @Sendable (Data, NoteEntry) -> FileText?, onChange: @escaping @Sendable ([String: FileText]) -> Void) {
        self.root = root
        folder = root.appendingPathComponent(Self.folderName, isDirectory: true)
        self.read = read
        self.onChange = onChange
    }

    /// The files there are now, after each scan.
    public func update(_ entries: [NoteEntry]) {
        state.withLock { $0.entries = entries }
        queue.async { [self] in
            // Only the last of several.
            guard let entries = state.withLock({ state -> [NoteEntry]? in
                defer { state.entries = nil }
                return state.isClosed ? nil : state.entries
            }) else { return }
            work(entries.filter { FileText.isRead($0.kind) }.sorted { $0.modified > $1.modified })
        }
    }

    public func close() { state.withLock { $0.isClosed = true } }

    /// The folder was closed, or changed again, which `update` comes back for.
    private var isInterrupted: Bool { state.withLock { $0.isClosed || $0.entries != nil } }

    func waitUntilDone() { queue.sync {} }

    // MARK: Reading

    private func work(_ files: [NoteEntry]) {
        let old = stamps ?? loadStamps()
        var new: [String: Stamp] = [:]
        for file in files {
            if state.withLock({ $0.isClosed }) { return }
            guard let info = Self.info(file.url) else { continue }
            if let stamp = old[file.relativePath], stamp.size == info.size, stamp.modified == info.modified {
                new[file.relativePath] = stamp
            } else if info.isHere, info.size <= Self.maxSize, let data = try? Data(contentsOf: file.url) {
                new[file.relativePath] = Stamp(size: info.size, modified: info.modified, fingerprint: Self.fingerprint(data))
            }
        }
        // Only now is it clear what was deleted and what only moved.
        let used = Set(new.values.map(\.fingerprint))
        texts = texts.filter { used.contains($0.key) }
        for fingerprint in used where texts[fingerprint] == nil { texts[fingerprint] = load(fingerprint) }
        stamps = new
        clean(keeping: used)
        if new != old { saveStamps(new) }
        publish(files)

        for file in files {
            if isInterrupted { return }
            guard let fingerprint = new[file.relativePath]?.fingerprint, texts[fingerprint] == nil, !unreadable.contains(fingerprint) else { continue }
            autoreleasepool {
                // One that has changed since is on its way here again.
                guard let data = try? Data(contentsOf: file.url), Self.fingerprint(data) == fingerprint else { return }
                if let text = read(data, file) {
                    texts[fingerprint] = text
                    save(text, as: fingerprint)
                } else {
                    unreadable.insert(fingerprint)
                }
            }
            if Date().timeIntervalSince(lastPublished) > Self.interval { publish(files) }
        }
        publish(files)
    }

    private func publish(_ files: [NoteEntry]) {
        var now: [String: FileText] = [:]
        for file in files { now[file.id] = stamps?[file.relativePath].flatMap { texts[$0.fingerprint] } }
        lastPublished = Date()
        guard now != published, !state.withLock({ $0.isClosed }) else { return }
        published = now
        onChange(now)
    }

    /// The file's own date, whatever its commit's, and whether it's on this
    /// disk: reading one that's only in iCloud would download it.
    private static func info(_ url: URL) -> (size: Int, modified: Double, isHere: Bool)? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
        return (Int(info.st_size), modified, info.st_flags & UInt32(SF_DATALESS) == 0)
    }

    static func fingerprint(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    // MARK: Keeping

    private var ignoreFile: URL { folder.appendingPathComponent(".gitignore") }
    private var stampsFile: URL { folder.appendingPathComponent("files.json") }
    private func file(_ fingerprint: String) -> URL { folder.appendingPathComponent(fingerprint + ".json") }

    private func loadStamps() -> [String: Stamp] {
        (try? Data(contentsOf: stampsFile)).flatMap { try? JSONDecoder().decode([String: Stamp].self, from: $0) } ?? [:]
    }

    private func saveStamps(_ stamps: [String: Stamp]) {
        if stamps.isEmpty { try? FileManager.default.removeItem(at: stampsFile) } else { write(stamps, to: stampsFile) }
    }

    private func load(_ fingerprint: String) -> FileText? {
        (try? Data(contentsOf: file(fingerprint))).flatMap { try? JSONDecoder().decode(FileText.self, from: $0) }
    }

    private func save(_ text: FileText, as fingerprint: String) { write(text, to: file(fingerprint)) }

    /// Nothing is written that git would commit.
    private func write(_ value: some Encodable, to url: URL) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: ignoreFile.path) {
            try? fm.createDirectory(at: folder, withIntermediateDirectories: false)
            guard (try? Data("*\n".utf8).write(to: ignoreFile)) != nil else { return }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try? encoder.encode(value).write(to: url, options: .atomic)
    }

    /// Deletes the text of what's gone, and the folder with the last of it.
    /// What isn't Yomi's stays.
    private func clean(keeping used: Set<String>) {
        let fm = FileManager.default
        guard var names = try? fm.contentsOfDirectory(atPath: folder.path) else { return }
        names.removeAll { name in
            guard name.hasSuffix(".json"), case let fingerprint = name.dropLast(5), fingerprint.count == 64,
                  fingerprint.allSatisfy(\.isHexDigit), !used.contains(String(fingerprint)) else { return false }
            return (try? fm.removeItem(at: folder.appendingPathComponent(name))) != nil
        }
        guard used.isEmpty, Set(names).isSubset(of: [ignoreFile.lastPathComponent, stampsFile.lastPathComponent]) else { return }
        try? fm.removeItem(at: stampsFile)
        try? fm.removeItem(at: ignoreFile)
        // Only if it's empty.
        rmdir(folder.path)
    }
}
