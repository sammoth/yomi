import Foundation
import Testing
@testable import YomiCore

@Suite struct AgentSkillTests {
    /// As a shell would, for what the examples have.
    private func words(_ line: String) -> [String] {
        var words: [String] = [], word: String?, quote: Character?
        for character in line {
            if let open = quote {
                if character == open { quote = nil } else { word = (word ?? "") + String(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                word = word ?? ""
            } else if character == " " {
                if let done = word { words.append(done) }
                word = nil
            } else if "#<>;|".contains(character), word == nil { break } else { word = (word ?? "") + String(character) }
        }
        return words + (word.map { [$0] } ?? [])
    }

    @Test func examplesAreRight() throws {
        let guide = AgentSkill.guide.components(separatedBy: "```").enumerated().filter { $0.offset % 2 == 1 }.map(\.element).joined(separator: "\n")
        let help = ["open", "layout", "search", "list", "new", "move", "skill"].map { CommandLineCall.help(for: $0).components(separatedBy: "Example").last! }.joined(separator: "\n")
        var count = 0
        for line in (guide + "\n" + help).components(separatedBy: "\n") {
            guard let start = line.range(of: #"(^|\| ) *yomi "#, options: .regularExpression), !line.contains("$(") else { continue }
            let typed = words(String(line[start.upperBound...]))
            #expect(throws: Never.self, "\(line)") { try CommandLineCall.parse(typed) { typed.first == "layout" ? "a | b" : "text" } }
            count += 1
        }
        #expect(count > 25)
    }

    @Test func installing() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("yomi-skill-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        func folders(_ environment: [String: String] = [:]) -> [String] { AgentSkill.folders(home: home, environment: environment).map { String($0.path.dropFirst(home.path.count)) } }
        #expect(folders() == ["/.agents/skills"])
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        #expect(folders() == ["/.claude/skills"])
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        #expect(folders() == ["/.claude/skills", "/.agents/skills"])
        #expect(folders(["CLAUDE_CONFIG_DIR": home.path + "/.codex"]) == ["/.codex/skills", "/.agents/skills"])

        let folder = home.appendingPathComponent(".claude/skills")
        let url = try AgentSkill.install(in: folder)
        #expect(try String(contentsOf: url, encoding: .utf8).hasPrefix("---\nname: yomi\ndescription: "))
        #expect(try AgentSkill.install(in: folder) == url)
        try "mine".write(to: url, atomically: true, encoding: .utf8)
        #expect(throws: CommandProblem.self) { try AgentSkill.install(in: folder) }
        #expect(try String(contentsOf: url, encoding: .utf8) == "mine")
    }
}
