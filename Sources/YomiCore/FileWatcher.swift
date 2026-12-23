import Foundation
import CoreServices

/// Recursive FSEvents watch on one folder. Calls `onChange` on the main
/// queue with the paths that changed, batched by `latency`. Changes inside
/// hidden folders (`.git`, `.obsidian`) and to hidden files, except for pins,
/// are dropped, so commits don't cause rescans.
public final class FileWatcher {
    public let root: URL
    private var stream: FSEventStreamRef?
    private let onChange: ([String]) -> Void

    public init(root: URL, latency: TimeInterval = 0.3, onChange: @escaping ([String]) -> Void) {
        self.root = root
        self.onChange = onChange

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil)

        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FileWatcher>.fromOpaque(info).takeUnretainedValue()
            let array = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            watcher.deliver(Array(array.prefix(count)))
        }

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
        stream = FSEventStreamCreate(
            nil, callback, &context, [root.path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags)
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            FSEventStreamStart(stream)
        }
    }

    private func deliver(_ paths: [String]) {
        let rootPath = Self.canonical(root.path)
        let visible = paths.filter { path in
            let path = Self.canonical(path)
            guard path.hasPrefix(rootPath) else { return true }
            return !Self.isHidden(String(path.dropFirst(rootPath.count)))
        }
        if !visible.isEmpty { onChange(visible) }
    }

    /// Pins aren't shown, but what they do is.
    static func isHidden(_ path: String) -> Bool {
        let path = Pins.isPinsFile(path) ? (path as NSString).deletingLastPathComponent : path
        return path.split(separator: "/").contains { $0.hasPrefix(".") }
    }

    /// FSEvents reports real paths (`/private/tmp/…`), while a resolved URL
    /// may drop the `/private` (`/tmp/…`). Compare without it.
    public static func canonical(_ path: String) -> String {
        for prefix in ["/private/tmp", "/private/var", "/private/etc"] where path.hasPrefix(prefix + "/") || path == prefix {
            return String(path.dropFirst("/private".count))
        }
        return path
    }

    public func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    deinit { stop() }
}
