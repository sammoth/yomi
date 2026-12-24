import Foundation

/// What the `yomi` command asks the app for.
public enum Command: Codable, Equatable, Sendable {
    case open(Open)
    /// The open note, where the caret is and what's selected.
    case current
    /// Opens panes and tabs, or without them tells which are open.
    case layout(Layout)

    /// Notes with words in them.
    case search(Search)
    /// The notes, or folders, there are.
    case list(List)
    /// What links to a note.
    case backlinks(String)

    case new(New)
    /// A note or folder, and what to call it.
    case rename(String, to: String)
    /// Notes or folders, and the folder to put them in.
    case move([String], into: String)

    public struct New: Codable, Equatable, Sendable {
        /// Nil to name it after its text.
        public var title: String?
        public var text = ""
        public var folder: String?

        public init(_ title: String?) { self.title = title }
    }

    public struct Search: Codable, Equatable, Sendable {
        public var text: String
        public var mode = SearchQuery.Mode.words
        /// Only in this note or folder.
        public var place: String?
        /// How many notes to tell of.
        public var limit = 50

        public init(_ text: String) { self.text = text }
    }

    public struct List: Codable, Equatable, Sendable {
        public var place: String?
        public var limit: Int?
        public var showsFolders = false

        public init(_ place: String? = nil) { self.place = place }
    }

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
        case .open, .new: true
        case .layout(let layout): layout.plan != nil
        case .current, .search, .list, .backlinks, .rename, .move: false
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
    /// Something to know besides, which isn't part of the answer.
    public var remark: String?
    /// What went wrong, if something did.
    public var problem: String?

    public init(output: String = "", remark: String? = nil, problem: String? = nil) {
        self.output = output
        self.remark = remark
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
    /// Prints the guide for agents.
    case skill
    /// Tells agents about it: in this folder of skills, or where they look.
    case installSkill(String?)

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
            selected text, if there is any. What\u{2019}s been typed is saved first, also in Neovim. With --json: note, path, line, selection,
            isInNeovim, search.
            """),
        Guide(name: "search", summary: "Find notes by what\u{2019}s in them", details: """
            Usage: yomi search <words> [options]

            Finds the notes that have all the words, in any order, in their text, title or
            path. Put quotes inside the words for a phrase. The best matches come first,
            then the newest, as in Yomi. Prints each matching line as path:line: text, or
            the path alone if only the title or path matches.

            The text in pictures and PDFs is searched too, but not in scanned PDFs, and new
            pictures take a moment. Those come last, as path: text or path: page 3: text.

              --regex            the words are one regular expression
              --fuzzy            allow for typos
              --in <note|folder> only in this note, or this folder and those in it
              --limit <number>   how many notes to show (50); up to 10 lines of each are,
                                 or all of them with --in <note>
              --json             answer with the notes, their titles and their lines

            Examples:
              yomi search leeks garden
              yomi search '"next steps"' --in Work
              yomi search --regex 'TODO|FIXME'
            """),
        Guide(name: "list", summary: "List notes, newest first", details: """
            Usage: yomi list [<folder>] [options]

            Lists the notes in a folder and those in it, or in all of them. Files of other
            kinds are left out.

              --folders          list the folders
              --limit <number>   only so many
              --json             answer with titles, dates and full paths too

            Examples:
              yomi list --limit 10
              yomi list Work/Inbox
            """),
        Guide(name: "backlinks", summary: "Show which notes link to a note", details: """
            Usage: yomi backlinks <note> [--json]

            Prints each line with a link to the note as path:line: text. With --json,
            also the lines that mention its name without a link: linked, mentioned.
            """),
        Guide(name: "new", summary: "Make a note, and print its path", details: """
            Usage: yomi new [<title>] [-] [options]

            Makes a markdown note in the folder for new notes, and prints its full path.
            With - its text is read from the input. Without a title, it's named after its
            text. It isn't opened: for that, give the path to yomi open.

              --in <folder>   in this folder
              --text <text>   with this text
              --json          answer with the note and its path

            Examples:
              yomi new "Shopping list" --text "- eggs"
              date | yomi new "Log" - --in Work/Inbox
              yomi open "$(yomi new Ideas)"
            """),
        Guide(name: "rename", summary: "Rename a note or folder", details: """
            Usage: yomi rename <note|folder> <new name> [--json]

            Prints the new path. A note keeps its extension if the new name has none. Its
            tabs and pins follow, but links to it in other notes aren't changed: see
            yomi backlinks.
            """),
        Guide(name: "move", summary: "Move notes and folders to another folder", details: """
            Usage: yomi move <note|folder>... <folder> [--json]

            Prints the new paths. Tabs and pins follow, but links in notes aren't changed:
            see yomi backlinks.

            Example:
              yomi move Ideas "Old plan" Work/Archive
            """),
        Guide(name: "skill", summary: "Print a guide to all this for agents", details: """
            Usage: yomi skill [--install [--in <folder>]]

            Prints how an agent, such as Claude Code or Codex, should use this command.

              --install       add a skill that tells agents to read it, in ~/.claude/skills
                              and ~/.agents/skills, for the agents that are found
              --in <folder>   in this folder of skills instead, such as a project\u{2019}s
                              .claude/skills

            Examples:
              yomi skill --install
              yomi skill --install --in .claude/skills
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
        /// Nothing may be left.
        func finish() throws {
            if let extra = flags.sorted().first ?? values.keys.sorted().first { throw CommandProblem("yomi \(name) has no option \(extra).") }
            if let extra = words.first { throw CommandProblem("yomi \(name) doesn\u{2019}t take \u{201C}\(extra)\u{201D} as well. Put quotes around names with spaces.") }
        }
        func limit() throws -> Int? {
            try values.removeValue(forKey: "--limit").map {
                guard let number = Int($0), number > 0 else { throw CommandProblem("--limit is a number from 1.") }
                return number
            }
        }
        let command: Command
        switch name {
        case "skill":
            let installs = take("--install"), folder = values.removeValue(forKey: "--in")
            if folder != nil, !installs { throw CommandProblem("--in goes with --install.") }
            try finish()
            return installs ? .installSkill(folder) : .skill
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
        case "search":
            var search = Command.Search(words.joined(separator: " "))
            words = []
            let modes = [("--regex", SearchQuery.Mode.regex), ("--fuzzy", .fuzzy)].filter { take($0.0) }
            if modes.count > 1 { throw CommandProblem("Choose one of --regex and --fuzzy.") }
            search.mode = modes.first?.1 ?? .words
            search.place = values.removeValue(forKey: "--in")
            search.limit = try limit() ?? search.limit
            let pattern = SearchQuery(search.text, mode: search.mode).pattern
            if let problem = pattern.problem { throw CommandProblem("That can\u{2019}t be searched for: \(problem)") }
            if pattern.isEmpty { throw CommandProblem("yomi search needs words to look for.") }
            command = .search(search)
        case "list":
            var list = Command.List(words.popFirst())
            list.showsFolders = take("--folders")
            list.limit = try limit()
            command = .list(list)
        case "new":
            var texts = [values.removeValue(forKey: "--text")].compactMap { $0 }
            if let dash = words.firstIndex(of: "-") {
                words.remove(at: dash)
                texts.append(input())
            }
            if texts.count > 1 { throw CommandProblem("Choose one of --text and -.") }
            var new = Command.New(words.popFirst())
            new.text = texts.first ?? ""
            new.folder = values.removeValue(forKey: "--in")
            if new.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? new.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw CommandProblem("yomi new needs a title or a text.")
            }
            command = .new(new)
        case "rename":
            let old = try one("a note and a new name"), name = try one("a new name")
            if name.contains("/") { throw CommandProblem("A name can\u{2019}t have a / in it. To put it in another folder, use yomi move.") }
            command = .rename(old, to: name)
        case "move":
            guard words.count > 1, let folder = words.popLast() else { throw CommandProblem("yomi move needs a note and a folder.") }
            command = .move(Array(words), into: folder)
            words = []
        case "backlinks": command = .backlinks(try one("a note"))
        case "layout":
            var layout = Command.Layout(try words.popFirst().map { try LayoutPlan($0 == "-" ? input() : $0) })
            layout.replaces = take("--replace")
            layout.focuses = take("--focus")
            if layout.plan == nil, layout.replaces || layout.focuses { throw CommandProblem("yomi layout needs a layout for that.") }
            command = .layout(layout)
        default: throw unknown(name)
        }
        try finish()
        return .run(command, asJSON: asJSON)
    }

    private static func unknown(_ name: String) -> CommandProblem {
        CommandProblem("There\u{2019}s no command \u{201C}\(name)\u{201D}. See: yomi help")
    }

    private static let valued: Set<String> = ["--text", "--ratio", "--in", "--limit"]
}
