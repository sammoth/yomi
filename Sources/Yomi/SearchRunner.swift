import Foundation
import YomiCore

/// Runs one search at a time over the notes, off the main thread. A newer
/// search replaces an older one, whose answer never arrives.
@MainActor
final class SearchRunner {
    private var task: Task<Void, Never>?
    private var generation = 0

    /// What was found, and for pictures and PDFs, which notes they're in.
    struct Found: Sendable {
        var hits: [NoteSearch.Hit]
        var uses: [String: [Backlinks.Use]] = [:]
    }

    /// Hits come newest note first. With `note`, only that one is searched,
    /// and with `folder` only the notes in that notes folder.
    func run(_ pattern: SearchPattern, note: String? = nil, folder: String? = nil, in snapshot: LibrarySnapshot, findsUses: Bool = false,
             then done: @escaping @MainActor (Found) -> Void) {
        cancel()
        let generation = generation
        // Detached so cancelling it stops the search loop itself.
        task = Task.detached(priority: .userInitiated) { [weak self] in
            var found = Found(hits: [])
            if let note {
                found.hits = snapshot.entries.first { $0.id == note }
                    .flatMap { NoteSearch.search(pattern, in: $0, text: snapshot.searchableText(of: note) ?? "") }.map { [$0] } ?? []
            } else {
                let entries = snapshot.entries(in: folder).sorted { $0.modified > $1.modified }
                found.hits = NoteSearch.search(pattern, entries: entries, texts: snapshot.texts, fileTexts: snapshot.fileTexts)
            }
            if findsUses {
                let ids = Set(found.hits.map(\.id))
                found.uses = Backlinks.uses(of: snapshot.entries.filter { [.image, .pdf].contains($0.kind) && ids.contains($0.id) }, in: snapshot)
            }
            await self?.finish(generation, found, done)
        }
    }

    func cancel() {
        generation += 1
        task?.cancel()
    }

    private func finish(_ finished: Int, _ found: Found, _ done: @MainActor (Found) -> Void) {
        if finished == generation { done(found) }
    }
}
