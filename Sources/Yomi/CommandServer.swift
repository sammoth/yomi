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
            let library = try await library()
            switch request.command {
            case .open(let command): return try await reply(open(command, from: request.directory, in: library), to: request) { _ in "" }
            case .current: return try reply(current(in: library), to: request, text: \.text)
            }
        } catch let failure as NoteAddress.Failure {
            return .init(problem: Self.message(failure))
        } catch let error as CommandProblem {
            return .init(problem: error.description)
        } catch { return .init(problem: error.localizedDescription) }
    }

    private func reply<T: Encodable>(_ answer: T, to request: CommandRequest, text: (T) -> String) throws -> CommandReply {
        guard request.asJSON else { return .init(output: text(answer)) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return .init(output: String(decoding: try encoder.encode(answer), as: UTF8.self))
    }

    private static func message(_ failure: NoteAddress.Failure) -> String {
        switch failure {
        case .missing(let name): "There\u{2019}s no note \u{201C}\(name)\u{201D}."
        case .elsewhere(let name): "\u{201C}\(name)\u{201D} isn\u{2019}t in a notes folder that\u{2019}s open in Yomi."
        case .ambiguous(let name, let places): "Several notes are called \u{201C}\(name)\u{201D}:\n" + places.map { "  " + $0 }.joined(separator: "\n")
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

    /// One that isn't there may be so new that the folder is read again first.
    private func find(_ text: String, from directory: String, in library: LibrarySnapshot) async throws -> NoteAddress {
        do { return try NoteAddress.find(text, from: directory, in: library) } catch NoteAddress.Failure.missing {}
        workspace.rescan()
        for _ in 0..<15 {
            try await Task.sleep(for: .milliseconds(100))
            if let snapshot = workspace.snapshot, let found = try? NoteAddress.find(text, from: directory, in: snapshot) { return found }
        }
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

    private func open(_ command: Command.Open, from directory: String, in library: LibrarySnapshot) async throws -> Opened {
        let address = try await find(command.note, from: directory, in: library)
        let (url, kind) = (address.url, NoteKind(url: address.url))
        let place = command.words.map { NotePlace.passage(start: $0, end: nil, before: nil, after: nil) } ?? address.place
        // Known before anything is opened.
        var line = address.line
        if place != nil || line != nil {
            guard [.markdown, .plainText, .richText].contains(kind) else { throw CommandProblem("Yomi can\u{2019}t go to a place in \(self.address(of: url)).") }
            workspace.flushDocuments()
            let text = (kind == .richText ? workspace.snapshot?.texts[url.path] : readText(url)) ?? ""
            if let place {
                guard let found = place.line(in: text, isMarkdown: kind == .markdown) else { throw CommandProblem("\(Self.name(of: place)) isn\u{2019}t in \(self.address(of: url)).") }
                line = found
            }
        }
        if command.inNeovim, ![.markdown, .plainText, .html].contains(kind) { throw CommandProblem("\(self.address(of: url)) can\u{2019}t be edited in Neovim.") }

        if windows.all.isEmpty { windows.restoreLayout() }
        guard let front = windows.front else { throw CommandProblem("Yomi has no window.") }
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

    private static func name(of place: NotePlace) -> String {
        switch place {
        case .heading(let text): "The heading \u{201C}\(text)\u{201D}"
        case .block(let id): "The paragraph ^\(id)"
        case .passage(let start, _, _, _): "\u{201C}\(start)\u{201D}"
        }
    }

    // MARK: What's open

    struct Current: Encodable {
        var note: String?
        var path: String?
        /// Counted from 1; nil where there's no caret, and in Neovim.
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

    private func current(in library: LibrarySnapshot) throws -> Current {
        guard let content = windows.front?.content else { throw CommandProblem("No note is open.") }
        if let search = content.search { return Current(search: search.query.text) }
        guard let url = content.fileURL else { throw CommandProblem("No note is open.") }
        var current = Current(note: address(of: url), path: url.path)
        if content.isShowingNeovim {
            current.isInNeovim = true
        } else if let textView = content.current.flatMap({ SearchHighlight.findTextView(in: $0.view) }) {
            current.line = TextCaret.of(textView).line + 1
            let selected = (textView.string as NSString).substring(with: textView.selectedRange()).replacingOccurrences(of: "\u{FFFC}", with: "")
            if !selected.isEmpty { current.selection = selected }
        }
        return current
    }
}
