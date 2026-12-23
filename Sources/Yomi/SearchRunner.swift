import Foundation
import YomiCore

/// Runs one search at a time over the notes, off the main thread. A newer
/// search replaces an older one, whose answer never arrives.
@MainActor
final class SearchRunner {
    private var task: Task<Void, Never>?
    private var generation = 0

    /// Hits come newest note first. With `note`, only that one is searched,
    /// and with `folder` only the notes in that notes folder.
    func run(_ pattern: SearchPattern, note: String? = nil, folder: String? = nil, in snapshot: LibrarySnapshot, then done: @escaping @MainActor ([NoteSearch.Hit]) -> Void) {
        cancel()
        let generation = generation
        // Detached so cancelling it stops the search loop itself.
        task = Task.detached(priority: .userInitiated) { [weak self] in
            let found: [NoteSearch.Hit]
            if let note {
                found = snapshot.entries.first { $0.id == note }
                    .flatMap { NoteSearch.search(pattern, in: $0, text: snapshot.searchableText(of: note) ?? "") }.map { [$0] } ?? []
            } else {
                let entries = snapshot.entries(in: folder).sorted { $0.modified > $1.modified }
                found = NoteSearch.search(pattern, entries: entries, texts: snapshot.texts, fileTexts: snapshot.fileTexts)
            }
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
