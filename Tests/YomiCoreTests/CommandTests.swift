import Foundation
import Testing
@testable import YomiCore

@Suite struct CommandTests {
    @Test func whatsTyped() throws {
        func parse(_ words: String...) throws -> CommandLineCall { try CommandLineCall.parse(words) }
        var open = Command.Open(note: "Plan.md#Next steps")
        #expect(try parse("open", "Plan.md#Next steps") == .run(.open(open), asJSON: false))
        open.destination = .right
        open.words = "two words"
        open.focuses = true
        #expect(try parse("open", "--right", "Plan.md#Next steps", "--text", "two words", "--focus", "--json") == .run(.open(open), asJSON: true))
        #expect(try parse("open", "--text=two words", "--right", "--focus", "--", "Plan.md#Next steps") == .run(.open(open), asJSON: false))
        #expect(try parse("open", "--", "-odd.md") == .run(.open(.init(note: "-odd.md")), asJSON: false))
        #expect(try parse("layout") == .run(.layout(.init()), asJSON: false))
        var layout = Command.Layout(try LayoutPlan("a | b"))
        #expect(try parse("layout", "a | b") == .run(.layout(layout), asJSON: false))
        layout.replaces = true
        #expect(try CommandLineCall.parse(["layout", "-", "--replace"]) { "a|b" } == .run(.layout(layout), asJSON: false))
        #expect(try parse("current") == .run(.current, asJSON: false))
        var sized = Command.Open(note: "a")
        (sized.destination, sized.ratio) = (.down, 30)
        #expect(try parse("open", "a", "--down", "--ratio", "30") == .run(.open(sized), asJSON: false))
        for help in [[], ["help"], ["--help"]] { #expect(try CommandLineCall.parse(help) == .help(nil)) }
        for help in [["open", "-h"], ["help", "open"], ["open", "a", "--help"]] { #expect(try CommandLineCall.parse(help) == .help("open")) }
        #expect(CommandLineCall.help(for: nil).contains("\n  open      Open"))
        #expect(CommandLineCall.help(for: "open").contains("--ratio"))
        for wrong in [["open"], ["open", "a", "b"], ["open", "a", "--sideways"], ["open", "a", "--text"], ["open", "a", "--tab", "--down"], ["fly"], ["current", "x"], ["layout", "--replace"], ["layout", "a |"], ["--json"], ["current", "--text", "x"],
                      ["help", "fly"], ["open", "a", "--ratio", "30"], ["open", "a", "--down", "--ratio", "0"], ["open", "a", "--down", "--ratio", "x"]] {
            #expect(throws: CommandProblem.self) { try CommandLineCall.parse(wrong) }
        }
    }

    // MARK: Finding notes

    private func folder(_ name: String, _ root: String, _ paths: [String]) -> LibrarySnapshot.Folder {
        let root = URL(fileURLWithPath: root, isDirectory: true)
        return .init(name: name, content: .init(root: root, entries: paths.map { path in
            let url = root.appendingPathComponent(path)
            return NoteEntry(url: url, relativePath: path, kind: NoteKind(url: url), modified: .now, size: 0, title: path, preview: "")
        }))
    }

    private func find(_ text: String, from directory: String = "/elsewhere") throws -> NoteAddress {
        let library = LibrarySnapshot([folder("Home", "/n/Home", ["Plan.md", "Todo #1.md", "In/Groceries.md", "Log.txt", "At 10:30.md"]),
                                       folder("Work", "/n/Work", ["Plan.md", "In/Ideas.md", "Old/ideas.txt", "C#.md"])])
        // One is new.
        let files = Set(library.entries.map(\.url.path) + ["/n/Work/New.md", "/x/Other.md", "/n/Work/.hidden.md"])
        return try NoteAddress.find(text, from: directory, in: library) { files.contains($0) }
    }

    private func path(_ text: String, from directory: String = "/elsewhere") throws -> String { try find(text, from: directory).url.path }

    @Test func notesByPathAndName() throws {
        #expect(try path("/n/Work/Plan.md") == "/n/Work/Plan.md")
        #expect(try path("/n/Work/Plan") == "/n/Work/Plan.md")
        #expect(try path("Plan.md", from: "/n/Home") == "/n/Home/Plan.md")
        #expect(try path("../Work/Plan", from: "/n/Home") == "/n/Work/Plan.md")
        #expect(try path("Work/Plan") == "/n/Work/Plan.md")
        #expect(try path("work/plan.md") == "/n/Work/Plan.md")
        #expect(try path("In/Groceries") == "/n/Home/In/Groceries.md")
        #expect(try path("groceries") == "/n/Home/In/Groceries.md")
        #expect(try path("Log.txt") == "/n/Home/Log.txt")
        // The other is a text file, which goes by its whole name.
        #expect(try path("Ideas") == "/n/Work/In/Ideas.md")
        #expect(try path("/n/Work/New.md") == "/n/Work/New.md")
        #expect(try path("Work/New") == "/n/Work/New.md")
        #expect(try path("New") == "/n/Work/New.md")
    }

    @Test func placesInThem() throws {
        #expect(try find("Work/Plan:42") == .init(url: URL(fileURLWithPath: "/n/Work/Plan.md"), line: 41))
        #expect(try find("groceries.md#Next steps").place == .heading("Next steps"))
        #expect(try find("groceries#^id").place == .block("id"))
        // These are in the names.
        #expect(try find("Todo #1") == .init(url: URL(fileURLWithPath: "/n/Home/Todo #1.md")))
        #expect(try find("Todo #1#Next").place == .heading("Next"))
        #expect(try find("C##Why").url.path == "/n/Work/C#.md")
        #expect(try find("At 10:30") == .init(url: URL(fileURLWithPath: "/n/Home/At 10:30.md")))
    }

    @Test func notesThatArentFound() {
        #expect(throws: NoteAddress.Failure.ambiguous("Plan", ["Home/Plan.md", "Work/Plan.md"])) { try find("Plan") }
        #expect(throws: NoteAddress.Failure.ambiguous("Plan", ["Home/Plan.md", "Work/Plan.md"])) { try find("Plan:3") }
        #expect(throws: NoteAddress.Failure.missing("Nothing#Here")) { try find("Nothing#Here") }
        #expect(throws: NoteAddress.Failure.elsewhere("/x/Other.md")) { try find("/x/Other.md") }
        #expect(throws: NoteAddress.Failure.missing("Other.md")) { try find("Other.md", from: "/x") }
        #expect(throws: NoteAddress.Failure.missing("Work/.hidden.md")) { try find("Work/.hidden.md") }
        #expect(throws: NoteAddress.Failure.missing("Work/")) { try find("Work/") }
    }

    // MARK: The connection

    @Test func askingAndAnswering() async throws {
        let path = NSTemporaryDirectory() + "yomi-\(UUID().uuidString.prefix(8)).sock"
        let request = CommandRequest(.current, directory: "/a")
        #expect(throws: CommandSocket.Failure.self) { try CommandSocket.send(request, to: path) }
        let long = String(repeating: "å long answer ", count: 40_000)
        let listener = try #require(CommandListener(path: path) { request, reply in
            // Not at once, and not in turn.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { reply(.init(output: request.directory + long)) }
        })
        #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600)
        // It isn't taken from one that's listening.
        #expect(CommandListener(path: path) { _, _ in } == nil)
        let answers = try await withThrowingTaskGroup(of: String.self) { group in
            for name in ["/a", "/b", "/c"] { group.addTask { try CommandSocket.send(.init(.current, directory: name), to: path).output } }
            return try await group.reduce(into: Set<String>()) { $0.insert($1) }
        }
        #expect(answers == ["/a" + long, "/b" + long, "/c" + long])
        listener.stop()
        #expect(!FileManager.default.fileExists(atPath: path))

        // Left behind by one that crashed.
        let stale = socket(AF_UNIX, SOCK_STREAM, 0)
        _ = try CommandSocket.withAddress(path) { bind(stale, $0, $1) }
        close(stale)
        let second = try #require(CommandListener(path: path) { _, reply in reply(.init(problem: "no")) })
        #expect(try CommandSocket.send(request, to: path) == .init(problem: "no"))
        second.stop()
        // Something else isn't removed.
        try "x".write(toFile: path, atomically: true, encoding: .utf8)
        #expect(CommandListener(path: path) { _, _ in } == nil)
        #expect(FileManager.default.fileExists(atPath: path))
        try FileManager.default.removeItem(atPath: path)
    }
}
