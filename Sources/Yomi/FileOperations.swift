import AppKit
import YomiCore

/// Renames, moves and trashes files, for the menus, the sidebar and the `yomi`
/// command. What's being edited is saved first, also in Neovim, and the tabs
/// and Neovims follow.
@MainActor
final class FileOperations {
    private let workspace: Workspace
    private let neovims: NeovimPool
    private unowned let windows: AppWindows

    init(windows: AppWindows) {
        self.windows = windows
        workspace = windows.workspace
        neovims = windows.neovims
    }

    struct Problem: LocalizedError {
        let errorDescription: String?
        let recoverySuggestion: String?
    }

    /// Fails if something in one of `urls` can't be saved: it would be lost, or
    /// come back where it was.
    func save(_ urls: [URL]) async throws {
        let paths = urls.map { NotesFolder.resolved($0).path }.map(FileWatcher.canonical)
        func isTouched(_ url: URL) -> Bool {
            let path = FileWatcher.canonical(NotesFolder.resolved(url).path)
            return paths.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        let inNeovim = await withCheckedContinuation { done in neovims.saveAll { done.resume(returning: $0) } }
        guard let inNeovim else {
            throw Problem(errorDescription: "Neovim doesn\u{2019}t answer.",
                          recoverySuggestion: "It may be waiting for a key. Nothing was changed, as it may have unsaved changes.")
        }
        // Last, so that nothing is typed in between.
        let unsaved = workspace.unsavedDocuments.map(\.url) + inNeovim.map(\.url)
        if let file = unsaved.first(where: isTouched) {
            throw Problem(errorDescription: "\u{201C}\(NeovimController.note(for: file).lastPathComponent)\u{201D} has changes that aren\u{2019}t saved.",
                          recoverySuggestion: "Open it to save them or choose which version to keep, then try again.")
        }
    }

    func rename(_ url: URL, to name: String) async throws -> URL {
        try await save([url])
        let renamed = try workspace.rename(url, to: name)
        followMove(from: url, to: renamed)
        return renamed
    }

    /// All that can be, also when one can't. Then says why.
    func transfer(_ urls: [URL], into folder: URL, copy: Bool) async throws -> [URL] {
        let urls = NoteAddress.outermost(urls)
        try await save(urls)
        return try each(urls, copy ? "copied" : "moved") { url in
            let moved = try workspace.transfer(url, into: folder, copy: copy)
            if !copy { followMove(from: url, to: moved) }
            return moved
        }
    }

    func trash(_ urls: [URL]) async throws {
        // Asked for twice while saving, perhaps.
        let urls = NoteAddress.outermost(urls)
        try await save(urls)
        _ = try each(urls.filter { FileManager.default.fileExists(atPath: $0.path) }, "moved to the Trash") { url in
            try workspace.trash(url)
            neovims.moved(from: url, to: nil)
            windows.closeTabs(on: [url])
        }
        workspace.rescan()
    }

    /// Does it with all that it works for. Then says which are left, and why.
    private func each<T>(_ urls: [URL], _ done: String, _ body: (URL) throws -> T) throws -> [T] {
        var failed: [(url: URL, error: Error)] = []
        let results = urls.compactMap { url -> T? in
            do { return try body(url) } catch {
                failed.append((url, error))
                return nil
            }
        }
        guard !failed.isEmpty else { return results }
        workspace.rescan()
        throw Self.problem(failed, of: urls.count, done)
    }

    static func problem(_ failed: [(url: URL, error: Error)], of count: Int, _ done: String) -> Error {
        if count == 1 { return failed[0].error }
        let lines = failed.prefix(10).map { "\u{201C}\($0.url.lastPathComponent)\u{201D}: \($0.error.localizedDescription)" }
            + (failed.count > 10 ? ["and \(failed.count - 10) more"] : [])
        let rest = failed.count == count ? "" : count - failed.count == 1 ? "\n\nThe other one was \(done)." : "\n\nThe other \(count - failed.count) were \(done)."
        return Problem(errorDescription: "\(failed.count) of \(count) couldn\u{2019}t be \(done).", recoverySuggestion: lines.joined(separator: "\n") + rest)
    }

    private func followMove(from old: URL, to new: URL) {
        guard old.path != new.path else { return }
        neovims.moved(from: old, to: new)
        windows.followMove(from: old, to: new)
    }
}
