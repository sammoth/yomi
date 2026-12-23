import Foundation

/// What the `yomi` command asks the app for.
public enum Command: Codable, Equatable, Sendable {
    case open(Open)
    /// The open note, where the caret is and what's selected.
    case current
    /// Opens panes and tabs, or without them tells which are open.
    case layout(Layout)

    public struct Layout: Codable, Equatable, Sendable {
        public var plan: LayoutPlan?
        /// In the front window, instead of what it has. Otherwise a new one.
        public var replaces = false
        public var focuses = false

        public init(_ plan: LayoutPlan? = nil) { self.plan = plan }
    }

    public struct Open: Codable, Equatable, Sendable {
        /// As it was typed: see `NoteAddress`.
        public var note: String
        /// Words to go to in it.
        public var words: String?
        public var destination: Destination?
        /// How much of the space a new pane gets, in percent.
        public var ratio: Int?
        public var inNeovim = false
        /// Bring the app to the front, and type in the note.
        public var focuses = false

        public init(note: String) { self.note = note }
    }

    public enum Destination: String, Codable, Sendable { case tab, right, down, window }

    /// Whether the app is started for it.
    public var startsApp: Bool {
        switch self {
        case .open: true
        case .layout(let layout): layout.plan != nil
        case .current: false
        }
    }
}

/// A command with what's needed to answer it.
public struct CommandRequest: Codable, Equatable, Sendable {
    public var command: Command
    public var asJSON: Bool
    /// Where it was typed, which paths can start from.
    public var directory: String

    public init(_ command: Command, asJSON: Bool = false, directory: String) {
        self.command = command
        self.asJSON = asJSON
        self.directory = directory
    }
}

public struct CommandReply: Codable, Equatable, Sendable {
    public var output: String
    /// What went wrong, if something did.
    public var problem: String?

    public init(output: String = "", problem: String? = nil) {
        self.output = output
        self.problem = problem
    }
}

/// Something to tell whoever typed the command.
public struct CommandProblem: Error, Equatable, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

// MARK: The command line

/// What was typed after `yomi`.
public enum CommandLineCall: Equatable, Sendable {
    /// About one command, or all of them.
    case help(String?)
    case run(Command, asJSON: Bool)

    private struct Guide {
        let name, summary, details: String
    }

    private static let guides = [
        Guide(name: "open", summary: "Open a note in Yomi", details: """
            Usage: yomi open <note> [options]

            Opens a note in the current tab, or goes to its own if it has one. Yomi
            stays in the background, and what's being typed there goes on where it is:
            another note then opens in a tab behind it.

            <note> is a path, or its name if no other note has it. Add #heading or :line
            to go there.

              --tab            in a new tab
              --right          in the pane at the right, which is made if there's none
              --down           in a new pane below
              --window         in a new window
              --ratio <1-99>   how much of the space a new pane gets, in percent
              --text <words>   go to these words in the note
              --neovim         edit it in Neovim
              --focus          bring Yomi to the front, to type in the note
              --json           answer with the note, its path and the line

            Examples:
              yomi open Plan.md
              yomi open "Plan.md#Next steps" --right --ratio 30
              yomi open Work/Plan:42 --tab
              yomi open Ideas --text "some words"
            """),
        Guide(name: "layout", summary: "Open notes in panes and tabs, or show which are open", details: """
            Usage: yomi layout [<layout> | -] [options]

            Opens notes side by side, stacked and in tabs, in a new window. Without a
            layout, prints the front window's as JSON, which can be changed and given
            back. - reads the layout from the input.

            <layout> has notes as for yomi open, with | between panes side by side, / with
            spaces around it between stacked ones, and commas between tabs. Parentheses
            group. Put double quotes around names with any of these in them.

              --replace   in the front window, instead of what's open there
              --focus     bring Yomi to the front too
              --json      answer with the layout as it was opened

            As JSON, a layout is one of:
              {"tabs": [<tab>, ...], "selected": 1, "focused": true}
              {"columns": [<layout>, ...], "sizes": [30, 70]}
              {"rows": [<layout>, ...], "sizes": [50, 50]}
            <tab> is a note as for yomi open, or
              {"note": "Plan.md", "line": 42, "neovim": true}
              {"search": "some words", "mode": "words", "folder": "Work"}
            mode is words, regex or fuzzy. Only the main parts are needed.

            Examples:
              yomi layout "Plan.md#Next steps, Tasks.md | Log.txt / Ideas.md"
              yomi layout "(Plan | Tasks) / Log.txt" --replace
              yomi layout > layout.json; yomi layout - < layout.json
            """),
        Guide(name: "current", summary: "Show the open note, the caret's line and the selected text", details: """
            Usage: yomi current [--json]

            Prints the open note with the caret's line, as in Plan.md:42, then the
            selected text, if there is any. With --json: note, path, line, selection,
            isInNeovim, search.
            """),
    ]

    public static func help(for command: String?) -> String {
        if let guide = guides.first(where: { $0.name == command }) { return guide.details }
        let width = guides.map(\.name.count).max()! + 3
        return """
            Shows and finds notes in Yomi. To change a note, edit its file.

            Usage: yomi <command> [options]

            Commands:
            \(guides.map { "  " + $0.name.padding(toLength: width, withPad: " ", startingAt: 0) + $0.summary }.joined(separator: "\n"))

            yomi help <command> tells more, with examples. --json gives answers as JSON.
            Commands that open something start Yomi if it isn't running. A command that
            fails says why and exits with 1, or 2 if it wasn't typed right.
            """
    }

    /// `input` reads what was piped in.
    public static func parse(_ arguments: [String], input: () -> String = { "" }) throws -> CommandLineCall {
        var words: ArraySlice<String> = [], flags: Set<String> = [], values: [String: String] = [:]
        var rest = arguments[...], endsOptions = false
        while let argument = rest.popFirst() {
            if endsOptions || !argument.hasPrefix("-") || argument == "-" { words.append(argument); continue }
            if argument == "--" { endsOptions = true; continue }
            let parts = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            if valued.contains(parts[0]) {
                guard let value = parts.count > 1 ? parts[1] : rest.popFirst() else { throw CommandProblem("\(parts[0]) needs a value.") }
                values[parts[0]] = value
            } else { flags.insert(argument == "-h" ? "--help" : argument) }
        }
        if words.first == "help" || flags.contains("--help") || words.isEmpty && flags.isEmpty && values.isEmpty {
            let name = words.first == "help" ? words.dropFirst().first : words.first
            if let name, !guides.contains(where: { $0.name == name }) { throw unknown(name) }
            return .help(name)
        }
        guard !words.isEmpty else { throw CommandProblem("No command given. See: yomi help") }
        let name = words.removeFirst()
        let asJSON = flags.remove("--json") != nil

        func take(_ flag: String) -> Bool { flags.remove(flag) != nil }
        func one(_ what: String) throws -> String {
            guard let word = words.first, !word.isEmpty else { throw CommandProblem("yomi \(name) needs \(what).") }
            words.removeFirst()
            return word
        }
        let command: Command
        switch name {
        case "open":
            var open = Command.Open(note: try one("a note"))
            let places: [(String, Command.Destination)] = [("--tab", .tab), ("--right", .right), ("--down", .down), ("--window", .window)]
            let chosen = places.filter { take($0.0) }
            if chosen.count > 1 { throw CommandProblem("Choose one of \(chosen.map(\.0).joined(separator: " and ")).") }
            open.destination = chosen.first?.1
            if let ratio = values.removeValue(forKey: "--ratio") {
                guard let percent = Int(ratio), (1...99).contains(percent) else { throw CommandProblem("--ratio is a number from 1 to 99.") }
                guard open.destination == .right || open.destination == .down else { throw CommandProblem("--ratio goes with --right or --down.") }
                open.ratio = percent
            }
            open.words = values.removeValue(forKey: "--text")
            open.inNeovim = take("--neovim")
            open.focuses = take("--focus")
            command = .open(open)
        case "current": command = .current
        case "layout":
            var layout = Command.Layout(try words.popFirst().map { try LayoutPlan($0 == "-" ? input() : $0) })
            layout.replaces = take("--replace")
            layout.focuses = take("--focus")
            if layout.plan == nil, layout.replaces || layout.focuses { throw CommandProblem("yomi layout needs a layout for that.") }
            command = .layout(layout)
        default: throw unknown(name)
        }
        if let extra = flags.sorted().first ?? values.keys.sorted().first { throw CommandProblem("yomi \(name) has no option \(extra).") }
        if let extra = words.first { throw CommandProblem("yomi \(name) doesn\u{2019}t take \u{201C}\(extra)\u{201D} as well. Put quotes around names with spaces.") }
        return .run(command, asJSON: asJSON)
    }

    private static func unknown(_ name: String) -> CommandProblem {
        CommandProblem("There\u{2019}s no command \u{201C}\(name)\u{201D}. See: yomi help")
    }

    private static let valued: Set<String> = ["--text", "--ratio"]
}
