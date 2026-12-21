import Foundation
import CoreServices

/// Recursive FSEvents watch on one folder. Calls `onChange` on the main
/// queue with the paths that changed, batched by `latency`. Changes inside
/// hidden folders (`.git`, `.obsidian`) are dropped, so commits don't cause
/// rescans.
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
        let rootPath = root.path
        let visible = paths.filter { path in
            guard path.hasPrefix(rootPath) else { return true }
            return !path.dropFirst(rootPath.count).split(separator: "/").contains { $0.hasPrefix(".") }
        }
        if !visible.isEmpty { onChange(visible) }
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
