import AppKit
import YomiCore

/// Does what the `yomi` command asks for.
@MainActor
final class CommandServer {
    private let windows: AppWindows
    private var workspace: Workspace { windows.workspace }
    private var listener: CommandListener?

    init(windows: AppWindows) {
        self.windows = windows
        listener = CommandListener { [weak self] request, reply in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return reply(.init(problem: "Yomi is quitting.")) }
                    Task { @MainActor in reply(await self.answer(request)) }
                }
            }
        }
        if listener == nil { NSLog("Yomi: not listening for commands") }
    }

    func stop() { listener?.stop() }

    private func answer(_ request: CommandRequest) async -> CommandReply {
        do {
            var library = try await library()
            switch request.command {
            case .search, .list, .backlinks:
                // A program may have changed a file just before asking.
                await update()
                library = workspace.snapshot ?? library
            case .open, .current, .layout, .new, .rename, .move: break
            }
            switch request.command {
            case .open(let command): return try await reply(open(command, from: request.directory, in: library), to: request) { _ in "" }
            case .layout(let command):
                let plan = try await layout(command, from: request.directory, in: library)
                // What's open is only told as JSON.
                return try reply(plan, to: request, asJSON: request.asJSON || command.plan == nil) { _ in "" }
            case .search(let command):
                let found = try await search(command, from: request.directory, in: library)
                let shown = found.notes.count
                return try reply(found, to: request, remark: shown == 0 ? "No notes match."
                    : shown < found.total ? "\(shown) of \(found.total) notes. More with --limit." : nil, text: \.text)
            case .list(let command):
                if command.showsFolders { return try reply(folders(command, from: request.directory, in: library), to: request) { $0.map(\.folder).joined(separator: "\n") } }
                return try reply(list(command, from: request.directory, in: library), to: request) { $0.map(\.note).joined(separator: "\n") }
            case .backlinks(let note):
                let links = try await backlinks(note, from: request.directory, in: library)
                return try reply(links, to: request, remark: links.linked.isEmpty ? "No notes link to it."
                    + (links.mentioned.isEmpty ? "" : " Some mention it: see --json.") : nil) { $0.linked.map(\.text).joined(separator: "\n") }
            case .new(let command): return try reply(await new(command, from: request.directory, in: library), to: request, text: \.path)
            case .rename(let old, let name): return try reply(await rename(old, to: name, from: request.directory, in: library), to: request, text: \.path)
            case .move(let notes, let folder):
                return try reply(await move(notes, into: folder, from: request.directory, in: library), to: request) { $0.map(\.path).joined(separator: "\n") }
            case .current: return try reply(await current(), to: request, text: \.text)
            }
        } catch let failure as NoteAddress.Failure {
            return .init(problem: Self.message(failure))
        } catch let error as CommandProblem {
            return .init(problem: error.description)
        } catch { return .init(problem: [error.localizedDescription, (error as NSError).localizedRecoverySuggestion].compactMap { $0 }.joined(separator: " ")) }
    }

    private func reply<T: Encodable>(_ answer: T, to request: CommandRequest, asJSON: Bool? = nil, remark: String? = nil, text: (T) -> String) throws -> CommandReply {
        guard asJSON ?? request.asJSON else { return .init(output: text(answer), remark: remark) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return .init(output: String(decoding: try encoder.encode(answer), as: UTF8.self), remark: remark)
    }

    private static func message(_ failure: NoteAddress.Failure) -> String {
        switch failure {
        case .missing(let name): "There\u{2019}s no note \u{201C}\(name)\u{201D}."
        case .elsewhere(let name): "\u{201C}\(name)\u{201D} isn\u{2019}t in a notes folder that\u{2019}s open in Yomi."
        case .ambiguous(let name, let places): "Several are called \u{201C}\(name)\u{201D}:\n" + places.map { "  " + $0 }.joined(separator: "\n")
        }
    }

    // MARK: The notes

    /// The notes, once they've been read: the app may only just have started.
    private func library() async throws -> LibrarySnapshot {
        for _ in 0..<200 {
            if workspace.folders.isEmpty { throw CommandProblem("No notes folder is open in Yomi.") }
            if let snapshot = workspace.snapshot, workspace.folders.allSatisfy({ $0.snapshot != nil }) { return snapshot }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw CommandProblem("Yomi is still reading the notes.")
    }

    /// Reads the notes again, with what's been typed.
    private func update() async {
        workspace.flushDocuments()
        for folder in workspace.folders { await folder.update() }
    }

    /// One that isn't there may be so new that the folder is read again first.
    private func find(_ text: String, from directory: String, in library: LibrarySnapshot) async throws -> NoteAddress {
        do { return try NoteAddress.find(text, from: directory, in: library) } catch NoteAddress.Failure.missing {}
        await update()
        return try NoteAddress.find(text, from: directory, in: workspace.snapshot ?? library)
    }

    /// How a note is named in answers, so that it can be asked for again.
    private func address(of url: URL) -> String {
        guard let folder = workspace.folder(of: url), let path = folder.relativePath(of: url) else { return url.path }
        return workspace.folders.count > 1 ? folder.name + "/" + path : path
    }

    // MARK: Opening

    struct Opened: Encodable {
        let note, path: String
        let line: Int?
    }

    /// The front window; the ones there were, if they're all closed.
    private func frontWindow() -> MainWindowController? {
        if windows.all.isEmpty { windows.restoreLayout() }
        return windows.front
    }

    /// Finds a note and the line to go to, so that what's wrong is known before
    /// anything is opened.
    private func locate(_ note: String, words: String? = nil, inNeovim: Bool, from directory: String,
                        in library: LibrarySnapshot) async throws -> (url: URL, place: NotePlace?, line: Int?) {
        let address = try await find(note, from: directory, in: library)
        let (url, kind) = (address.url, NoteKind(url: address.url))
        let place = words.map { NotePlace.passage(start: $0, end: nil, before: nil, after: nil) } ?? address.place
        var line = address.line
        if place != nil || line != nil {
            guard [.markdown, .plainText, .richText].contains(kind) else { throw CommandProblem("Yomi can\u{2019}t go to a place in \(self.address(of: url)).") }
            workspace.flushDocuments()
            let text = (kind == .richText ? workspace.snapshot?.texts[url.path] : TextFile.text(of: url)) ?? ""
            if let place {
                guard let found = place.line(in: text, isMarkdown: kind == .markdown) else { throw CommandProblem("\(Self.name(of: place)) isn\u{2019}t in \(self.address(of: url)).") }
                line = found
            }
        }
        if inNeovim, ![.markdown, .plainText, .html, .diagram].contains(kind) { throw CommandProblem("\(self.address(of: url)) can\u{2019}t be edited in Neovim.") }
        return (url, place, line)
    }

    private func open(_ command: Command.Open, from directory: String, in library: LibrarySnapshot) async throws -> Opened {
        let (url, place, line) = try await locate(command.note, words: command.words, inNeovim: command.inNeovim, from: directory, in: library)

        guard let front = frontWindow() else { throw CommandProblem("Yomi has no window.") }
        var window = front
        var destination: PanesController.Destination = switch command.destination {
        case nil: .currentTab
        case .tab: .newTab
        case .right: .rightPane
        case .down: .paneBelow
        case .window: .newWindow
        }
        // Typing goes on where it is, so another note opens behind that one or
        // beside it.
        let typing = !command.focuses && front.panes.isTyping ? front.content : nil
        if command.destination == nil, let typing, !typing.isShowing(url) { destination = .newTab }
        if destination == .newWindow {
            window = windows.open(url, line: place == nil ? line : nil, at: place, from: front, focuses: command.focuses)
        } else {
            front.panes.open(url, line: place == nil ? line : nil, at: place, in: destination, share: command.ratio.map { Double($0) / 100 })
        }
        defer { if let typing { front.panes.show(typing) } }
        if let line, !command.inNeovim, window.content !== typing { window.content.putCaret(atLine: line) }
        if command.inNeovim { window.panes.editInNeovim(at: line, focus: command.focuses) }
        if command.focuses {
            NSApp.activate(ignoringOtherApps: true)
            window.window?.makeKeyAndOrderFront(nil)
            if !command.inNeovim { window.focusNote() }
        }
        return Opened(note: self.address(of: url), path: url.path, line: line.map { $0 + 1 })
    }

    // MARK: Panes and tabs

    /// Opens a layout, and answers with it as it was opened; or as it is.
    private func layout(_ command: Command.Layout, from directory: String, in library: LibrarySnapshot) async throws -> LayoutPlan {
        guard let plan = command.plan else {
            guard let plan = windows.front?.panes.layout().flatMap(printed) else { throw CommandProblem("No note is open.") }
            return plan
        }
        var tabs: [SavedLayout.Tab] = []
        for tab in plan.tabs { tabs.append(try await found(tab, from: directory, in: library)) }
        let inNeovim = tabs.filter(\.isNeovim)
        if let twice = inNeovim.enumerated().first(where: { i, tab in inNeovim[..<i].contains { $0.path == tab.path && $0.root == tab.root } })?.element {
            throw CommandProblem("\((twice.path as NSString).lastPathComponent) can only be in one Neovim.")
        }
        guard let front = frontWindow() else { throw CommandProblem("Yomi has no window.") }

        // Typing goes on in a window that's kept, and nowhere in one that isn't.
        let window: MainWindowController
        if command.replaces || front.panes.tabCount == 1 && front.content.isEmpty {
            window = front
            window.closeAll()
        } else { window = windows.open(from: front, focuses: command.focuses) }
        // A note in Neovim stays in that one.
        let taken = Set(windows.all.flatMap(\.panes.all).filter(\.isShowingNeovim).compactMap(\.fileURL?.path))
        var rest = tabs[...]
        let saved = plan.saved { _ in
            var tab = rest.removeFirst()
            if let folder = workspace.folder(of: tab), taken.contains(folder.url.appendingPathComponent(tab.path).path) { tab.isNeovim = false }
            return tab
        }
        window.panes.restore(saved, takesFocus: command.focuses)
        if command.focuses {
            NSApp.activate(ignoringOtherApps: true)
            window.window?.makeKeyAndOrderFront(nil)
            window.focusNote()
        }
        return window.panes.layout().flatMap(printed) ?? plan
    }

    private func found(_ tab: LayoutPlan.Tab, from directory: String, in library: LibrarySnapshot) async throws -> SavedLayout.Tab {
        func file(_ url: URL) throws -> (NotesFolder, String) {
            guard let folder = workspace.folder(of: url), let path = folder.relativePath(of: url) else { throw NoteAddress.Failure.elsewhere(url.path) }
            return (folder, path)
        }
        if let text = tab.search {
            var query = SearchQuery(text, mode: tab.mode ?? .words)
            if let problem = query.pattern.problem { throw CommandProblem("\u{201C}\(text)\u{201D} can\u{2019}t be searched for: \(problem)") }
            var root: String?
            if let note = tab.note {
                let (folder, path) = try file(try await find(note, from: directory, in: library).url)
                (query.note, root) = (path, folder.url.path)
            } else if let name = tab.folder {
                guard let folder = workspace.folders.first(where: { $0.name.lowercased() == name.lowercased() }) else {
                    throw CommandProblem("There\u{2019}s no notes folder \u{201C}\(name)\u{201D} open in Yomi.")
                }
                root = folder.url.path
            }
            var saved = SavedLayout.Tab(search: query)
            saved.root = root
            return saved
        }
        let (url, _, line) = try await locate(tab.note ?? "", inNeovim: tab.isNeovim, from: directory, in: library)
        let (folder, path) = try file(url)
        var saved = SavedLayout.Tab(path: path, isNeovim: tab.isNeovim)
        if let line = tab.line.map({ $0 - 1 }) ?? line {
            saved.place = .init(line: line, column: (tab.column ?? 1) - 1, fraction: tab.fromTop.map { Double($0) / 100 } ?? 0.2)
        }
        saved.root = folder.url.path
        return saved
    }

    private func printed(_ layout: SavedLayout) -> LayoutPlan? {
        LayoutPlan(layout) { tab in
            let folder = workspace.folder(of: tab)
            @MainActor func note(_ path: String) -> String? { folder.map { address(of: $0.url.appendingPathComponent(path)) } }
            var printed = LayoutPlan.Tab()
            if let text = tab.search {
                (printed.search, printed.mode) = (text, tab.searchMode)
                if let path = tab.searchNote { printed.note = note(path) } else if tab.root != nil { printed.folder = folder?.name }
                return printed
            }
            guard let note = note(tab.path) else { return nil }
            (printed.note, printed.isNeovim) = (note, tab.isNeovim)
            if let place = tab.place {
                (printed.line, printed.column, printed.fromTop) = (place.line + 1, place.column + 1, min(max(Int((place.fraction * 100).rounded()), 0), 100))
            }
            return printed
        }
    }

    private static func name(of place: NotePlace) -> String {
        switch place {
        case .heading(let text): "The heading \u{201C}\(text)\u{201D}"
        case .block(let id): "The paragraph ^\(id)"
        case .passage(let start, _, _, _): "\u{201C}\(start)\u{201D}"
        }
    }

    // MARK: Finding

    struct Line: Encodable {
        /// Nil in pictures and PDFs, whose lines aren't ones to go to.
        var line: Int?
        /// In a PDF.
        var page: Int?
        let text: String

        /// After the note.
        var place: String { line.map { "\($0):" } ?? page.map { " page \($0):" } ?? "" }
    }

    struct Found: Encodable {
        struct Note: Encodable {
            let note, path, title: String
            var matches: Int?
            let lines: [Line]

            var text: String { lines.isEmpty ? note : lines.map { "\(note):\($0.place) \($0.text)" }.joined(separator: "\n") }
        }

        /// How many match, shown here or not.
        let total: Int
        let notes: [Note]
        var text: String { notes.map(\.text).joined(separator: "\n") }
    }

    /// What a note or folder has in it.
    private func entries(in place: String?, from directory: String, in library: LibrarySnapshot, orNote: Bool) throws -> [NoteEntry] {
        guard let place else { return library.entries }
        if orNote, let url = try? NoteAddress.find(place, from: directory, in: library).url { return library.entries.filter { $0.url == url } }
        let url = try folder(place, from: directory, in: library)
        return library.entries.filter { $0.url.path.hasPrefix(url.path + "/") }
    }

    private func folder(_ text: String, from directory: String, in library: LibrarySnapshot) throws -> URL {
        do { return try NoteAddress.folder(text, from: directory, in: library) } catch NoteAddress.Failure.missing {
            throw CommandProblem("There\u{2019}s no folder \u{201C}\(text)\u{201D} in Yomi.")
        }
    }

    private func search(_ command: Command.Search, from directory: String, in library: LibrarySnapshot) async throws -> Found {
        let entries = try entries(in: command.place, from: directory, in: library, orNote: true).sorted { $0.modified > $1.modified }
        let pattern = SearchQuery(command.text, mode: command.mode).pattern
        return await Task.detached(priority: .userInitiated) {
            // All of them in one note.
            let most = command.place != nil && entries.count == 1 ? Int.max : 10
            let hits = NoteSearch.search(pattern, entries: entries, texts: library.texts, fileTexts: library.fileTexts, maxLinesPerFile: most)
            let byID = Dictionary(entries.map { ($0.id, $0) }) { a, _ in a }
            return Found(total: hits.count, notes: hits.prefix(command.limit).compactMap { hit in
                guard let entry = byID[hit.id] else { return nil }
                let wanted = Set(hit.lines)
                var lines: [Line] = []
                Lines.each(in: library.searchableText(of: hit.id) ?? "") { line, i in
                    if wanted.contains(i) {
                        let text = NoteSearch.excerpt(line, around: pattern)
                        lines.append(entry.kind.isNote ? .init(line: i + 1, text: text) : .init(page: library.fileTexts[hit.id]?.page(ofLine: i), text: text))
                    }
                    return lines.count < wanted.count
                }
                return .init(note: library.address(of: entry), path: entry.url.path, title: entry.title, matches: hit.matchCount, lines: lines)
            })
        }.value
    }

    struct Listed: Encodable {
        let note, path, title: String
        let modified: Date
    }

    struct Folder: Encodable {
        let folder, path: String
    }

    private func list(_ command: Command.List, from directory: String, in library: LibrarySnapshot) throws -> [Listed] {
        let notes = try entries(in: command.place, from: directory, in: library, orNote: false).filter(\.kind.isNote)
            .sorted { $0.modified != $1.modified ? $0.modified > $1.modified : $0.id < $1.id }
        return notes.prefix(command.limit ?? .max).map { .init(note: library.address(of: $0), path: $0.url.path, title: $0.title, modified: $0.modified) }
    }

    private func folders(_ command: Command.List, from directory: String, in library: LibrarySnapshot) throws -> [Folder] {
        let inside = try command.place.map { try folder($0, from: directory, in: library).path + "/" }
        let all = library.folders.flatMap { folder in
            [Folder(folder: folder.name, path: folder.content.root.path)] + folder.content.folders.map {
                Folder(folder: library.folders.count > 1 ? folder.name + "/" + $0 : $0, path: folder.content.root.path + "/" + $0)
            }
        }
        return Array(all.filter { folder in inside.map(folder.path.hasPrefix) ?? true }.prefix(command.limit ?? .max))
    }

    struct Links: Encodable {
        let linked, mentioned: [Found.Note]
    }

    private func backlinks(_ note: String, from directory: String, in library: LibrarySnapshot) async throws -> Links {
        let url = try await find(note, from: directory, in: library).url
        guard let entry = library.entries.first(where: { $0.url == url }) else { throw NoteAddress.Failure.missing(note) }
        return await Task.detached(priority: .userInitiated) {
            let found = Backlinks.find(to: entry, in: library)
            func notes(_ sources: [Backlinks.Source]) -> [Found.Note] {
                sources.map { source in
                    .init(note: library.address(of: source.entry), path: source.entry.url.path, title: source.entry.title,
                          lines: source.mentions.map { .init(line: $0.line + 1, text: $0.text) })
                }
            }
            return Links(linked: notes(found.linked), mentioned: notes(found.unlinked))
        }.value
    }

    // MARK: Making and moving

    struct Made: Encodable {
        let note, path: String
    }

    private func made(_ url: URL) -> Made { .init(note: address(of: url), path: url.path) }

    /// A folder that isn't there may be new too.
    private func newestFolder(_ text: String, from directory: String, in library: LibrarySnapshot) async throws -> URL {
        if let url = try? NoteAddress.folder(text, from: directory, in: library) { return url }
        await update()
        return try folder(text, from: directory, in: workspace.snapshot ?? library)
    }

    private func new(_ command: Command.New, from directory: String, in library: LibrarySnapshot) async throws -> Made {
        let folder: URL
        if let place = command.folder {
            folder = try await newestFolder(place, from: directory, in: library)
        } else if let usual = workspace.folderForNewNotes {
            folder = usual
        } else if workspace.folders.count == 1 {
            folder = workspace.folders[0].url
        } else { throw CommandProblem("Yomi has no folder for new notes. Say where with --in, or choose one in Yomi\u{2019}s sidebar.") }
        if let title = command.title {
            // Another by that name would be "Title 2", which is easily missed.
            let url = folder.appendingPathComponent(Workspace.cleanName(title, fallback: "Untitled") + ".md")
            if FileManager.default.fileExists(atPath: url.path) { throw CommandProblem("There\u{2019}s already a note \(address(of: url)).") }
        }
        let title = command.title ?? CopiedText.name(for: command.text) ?? "Untitled"
        return made(try workspace.createNote(in: folder, named: title, text: command.text))
    }

    /// A note, or else a folder, but not a whole notes folder.
    private func item(_ text: String, from directory: String, in library: LibrarySnapshot) async throws -> URL {
        do { return try await find(text, from: directory, in: library).url } catch NoteAddress.Failure.missing {}
        guard let url = try? NoteAddress.folder(text, from: directory, in: workspace.snapshot ?? library) else {
            throw CommandProblem("There\u{2019}s no note or folder \u{201C}\(text)\u{201D}.")
        }
        if workspace.folder(of: url)?.relativePath(of: url) == "" { throw CommandProblem("\(url.lastPathComponent) is a whole notes folder, which Yomi doesn\u{2019}t move or rename.") }
        return url
    }

    private func rename(_ old: String, to name: String, from directory: String, in library: LibrarySnapshot) async throws -> Made {
        let url = try await item(old, from: directory, in: library)
        return made(try await windows.files.rename(url, to: name))
    }

    private func move(_ notes: [String], into folder: String, from directory: String, in library: LibrarySnapshot) async throws -> [Made] {
        let folder = try await newestFolder(folder, from: directory, in: library)
        // All are known to be there, and to fit, before any is moved.
        var items: [URL] = []
        for note in notes { items.append(try await item(note, from: directory, in: library)) }
        for (i, url) in items.enumerated() {
            let target = folder.appendingPathComponent(url.lastPathComponent)
            if items[..<i].contains(where: { $0.lastPathComponent.lowercased() == url.lastPathComponent.lowercased() }) {
                throw CommandProblem("Two of them are called \(url.lastPathComponent). Nothing was moved.")
            }
            if (folder.path + "/").hasPrefix(url.path + "/") { throw CommandProblem("\(address(of: url)) can\u{2019}t go in itself. Nothing was moved.") }
            if target.path != url.path, FileManager.default.fileExists(atPath: target.path) {
                throw CommandProblem("There\u{2019}s already a \(address(of: target)). Nothing was moved.")
            }
        }
        return try await windows.files.transfer(items, into: folder, copy: false).map(made)
    }

    // MARK: What's open

    struct Current: Encodable {
        var note: String?
        var path: String?
        /// Counted from 1; nil where there's no caret.
        var line: Int?
        var selection: String?
        var isInNeovim: Bool?
        /// In a search tab.
        var search: String?

        var text: String {
            if let search { return "Search: \(search)" }
            return (note ?? "") + (line.map { ":\($0)" } ?? "") + (selection.map { "\n\n" + $0 } ?? "")
        }
    }

    /// Saves it first, as the file is what's read next.
    private func current() async throws -> Current {
        guard let content = windows.front?.content else { throw CommandProblem("No note is open.") }
        if let search = content.search { return Current(search: search.query.text) }
        if content.isShowingNeovim, let session = content.neovim?.session {
            // First, as a new file is only there once it's saved. Fails if
            // Neovim doesn't answer.
            try await windows.files.save([])
            // It may have gone to another file by itself.
            guard let file = await withCheckedContinuation({ done in session.currentFile { done.resume(returning: $0) } }) else {
                throw CommandProblem("What\u{2019}s open in Neovim isn\u{2019}t a saved file.")
            }
            let note = NeovimController.note(for: file), url = workspace.entry(for: note)?.url ?? note
            try await windows.files.save([url])
            var current = Current(note: address(of: url), path: url.path, isInNeovim: true)
            // In a rich text note, that's a line of its source.
            if note == file { current.line = await withCheckedContinuation { done in session.cursor { done.resume(returning: $0.map { $0.caret.line + 1 }) } } }
            return current
        }
        guard let url = content.fileURL else { throw CommandProblem("No note is open.") }
        try await windows.files.save([url])
        var current = Current(note: address(of: url), path: url.path)
        if let textView = content.current.flatMap({ SearchHighlight.findTextView(in: $0.view) }) {
            current.line = TextCaret.of(textView).line + 1
            let selected = (textView.string as NSString).substring(with: textView.selectedRange()).replacingOccurrences(of: "\u{FFFC}", with: "")
            if !selected.isEmpty { current.selection = selected }
        }
        return current
    }
}
