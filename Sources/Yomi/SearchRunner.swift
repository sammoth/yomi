import Foundation
import YomiCore

/// Runs one search at a time over the notes, off the main thread. A newer
/// search replaces an older one, whose answer never arrives.
@MainActor
final class SearchRunner {
    private var task: Task<Void, Never>?
    private var generation = 0

    /// Hits come newest note first.
    func run(_ terms: [String], in snapshot: FolderSnapshot, then done: @escaping @MainActor ([NoteSearch.Hit]) -> Void) {
        cancel()
        let generation = generation
        // Detached so cancelling it stops the search loop itself.
        task = Task.detached(priority: .userInitiated) { [weak self] in
            let entries = snapshot.entries.sorted { $0.modified > $1.modified }
            let found = NoteSearch.search(terms, entries: entries, texts: snapshot.texts)
            await self?.finish(generation, found, done)
        }
    }

    func cancel() {
        generation += 1
        task?.cancel()
    }

    private func finish(_ finished: Int, _ found: [NoteSearch.Hit], _ done: @MainActor ([NoteSearch.Hit]) -> Void) {
        if finished == generation { done(found) }
    }
}
