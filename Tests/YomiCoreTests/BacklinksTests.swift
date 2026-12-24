import Foundation
import Testing
@testable import YomiCore

@Suite struct BacklinksTests {
    private func folder(_ texts: [String: String]) -> LibrarySnapshot.Folder { folder("Home", texts) }

    private func folder(_ name: String, _ texts: [String: String]) -> LibrarySnapshot.Folder {
        let root = URL(fileURLWithPath: "/n/\(name)", isDirectory: true)
        let entries = texts.keys.sorted().map { path in
            let url = root.appendingPathComponent(path)
            return NoteEntry(url: url, relativePath: path, kind: NoteKind(url: url), modified: Date(timeIntervalSince1970: 0), size: 0,
                             title: NoteText.summarizeMarkdown(texts[path]!, fallbackTitle: url.deletingPathExtension().lastPathComponent).title, preview: "")
        }
        return .init(name: name, content: .init(root: root, entries: entries, texts: Dictionary(uniqueKeysWithValues: entries.filter { $0.kind.hasText }.map { ($0.id, texts[$0.relativePath]!) })))
    }

    private func find(_ path: String, _ folders: LibrarySnapshot.Folder...) -> Backlinks {
        let library = LibrarySnapshot(folders)
        return Backlinks.find(to: library.entries.first { $0.id == "/n/" + path }!, in: library)
    }

    /// `path:line text`, with the links or mentions in `<>`.
    private func shown(_ sources: [Backlinks.Source]) -> [String] {
        sources.flatMap { source in
            source.mentions.map { mention in
                let text = NSMutableString(string: mention.text)
                for range in mention.ranges.reversed() { text.replaceCharacters(in: range, with: "<\(text.substring(with: range))>") }
                return "\(source.entry.relativePath):\(mention.line) \(text)"
            }
        }
    }

    @Test func wikiLinks() {
        let found = find("Home/Plan.md", folder([
            "Plan.md": "# Plan\n[[Plan]]",
            "A.md": "# A\n\n- [ ] See [[plan]] and [[Plan#Goals]], **soon**.\n[[Other]]",
            "B.md": "> from [[Plan|Plan.md]]\n[[Plan|an alias]]",
            "C.md": "Not `[[Plan]]`\n```\n[[Plan]]\n```\n[[Plans]]",
            "D.md": "---\nup: [[Plan]]\n---\nx",
            "E.txt": "[[Plan]]",
            "Other.md": "",
        ]))
        #expect(shown(found.linked) == ["A.md:2 See <plan> and <Plan#Goals>, soon.", "B.md:0 from <Plan>", "B.md:1 <Plan>"])
        #expect(shown(found.unlinked) == ["E.txt:0 [[<Plan>]]"])
    }

    @Test func linksInTables() {
        let found = find("Home/Plan.md", folder(["Plan.md": "", "T.md": "| [[Plan\\|the plan]] | b |\n|---|---|"]))
        #expect(shown(found.linked) == ["T.md:0 | <Plan> | b |"])
    }

    @Test func theSameNameTwice() {
        let notes = folder(["Garden/Plan.md": "", "Yomi/Plan.md": "", "Yomi/Map.md": "[[Plan]]", "Top.md": "[[Plan]]", "Path.md": "[[Yomi/Plan]]"])
        #expect(shown(find("Home/Yomi/Plan.md", notes).linked) == ["Path.md:0 <Yomi/Plan>", "Yomi/Map.md:0 <Plan>"])
        #expect(shown(find("Home/Garden/Plan.md", notes).linked) == ["Top.md:0 <Plan>"])
    }

    @Test func markdownLinks() {
        let found = find("Home/Sub/My Note.md", folder([
            "Sub/My Note.md": "",
            "Sub/A.md": "[here](My%20Note.md) and [there](<My Note.md> \"T\")",
            "Other/B.md": "[up](../Sub/My%20Note.md#part) [web](https://example.com/My%20Note.md)",
            "C.md": "[from the top](/Sub/My%20Note.md)",
            "D.md": "[gone](My%20Note.md)",
        ]))
        #expect(shown(found.linked) == ["C.md:0 <from the top>", "Other/B.md:0 <up> web", "Sub/A.md:0 <here> and <there>"])
        #expect(found.unlinked.isEmpty)
    }

    @Test func destinations() {
        let text = "See [a](My%20Note.md), [b](<My Note.md> \"T\"), [c](x(1).md#p) [d] (no) [e]()" as NSString
        let ends = ["a](", "b](", "c](", "d] ", "e]("].map { MarkdownLink.destination(after: text.range(of: $0).location + 1, in: text) }
        #expect(ends == ["My%20Note.md", "My Note.md", "x(1).md#p", nil, nil])
        let links = NoteLinks(snapshot: LibrarySnapshot([folder(["Plan.md": "", "Sub/Plan.md": "", "Sub/A.md": ""])]), root: URL(fileURLWithPath: "/n/Home", isDirectory: true))
        func path(_ destination: String, _ folder: String) -> String? { links.url(forDestination: destination, from: folder)?.path }
        #expect(path("Plan.md", "Sub") == "/n/Home/Sub/Plan.md")
        #expect(path("../Plan.md#Goals", "Sub") == "/n/Home/Plan.md")
        #expect(path("Sub/A.md", "Sub") == "/n/Home/Sub/A.md")
        #expect(path("plan.md", "Sub") == "/n/Home/Sub/Plan.md")
        #expect(path("../plan.MD", "Sub") == "/n/Home/Plan.md")
        #expect(["https://Plan.md", "mailto:a@example.com", "#Goals", "Gone.md", "example.com"].allSatisfy { path($0, "") == nil })
    }

    @Test func placesInNotes() {
        let library = LibrarySnapshot([folder(["Plan.md": "", "C# tips.md": "", "Sub/Plan.md": "", "Sub/A.md": ""]), folder("Work", ["Plan.md": "", "W.md": ""])])
        let links = NoteLinks(snapshot: library, root: URL(fileURLWithPath: "/n/Home", isDirectory: true))
        func target(_ name: String) -> String? { links.target(of: name, from: "Sub", note: "Sub/A.md").map { $0.id + " " + ($0.fragment ?? "-") } }
        #expect(target("Plan#Goals") == "Sub/Plan.md Goals")
        #expect(target("Plan.md#One#Two") == "Sub/Plan.md One#Two")
        #expect(target("C# tips") == "C# tips.md -")
        #expect(target("C# tips#C# 9") == "C# tips.md C# 9")
        #expect(target("#Goals") == "Sub/A.md Goals")
        #expect(target("C# tips\\") == "C# tips.md -")
        #expect(target("Gone#Goals") == nil)
        func path(_ file: String) -> String? { NoteLinks.path(to: URL(fileURLWithPath: file), in: library) }
        #expect(path("/n/Home/Sub/A.md") == "Sub/A.md")
        #expect(path("/n/Home/Plan.md") == "Home/Plan.md")
        #expect(path("/n/Work/W.md") == "W.md")
        for file in ["/n/Home/Plan.md", "/n/Home/Sub/Plan.md", "/n/Work/Plan.md", "/n/Work/W.md"] {
            #expect(links.url(forDestination: path(file)!, from: "Sub")?.path == file)
        }
    }

    @Test func namesWithTheirExtension() {
        let library = LibrarySnapshot([folder(["Sub/Deep/Plan.md": "", "Other/Plan.md.md": "", "Sub/Deep/Trip.md": "", "A.md": ""])])
        let links = NoteLinks(snapshot: library, root: URL(fileURLWithPath: "/n/Home", isDirectory: true))
        #expect(links.id(for: "trip.md", from: "Other") == "Sub/Deep/Trip.md")
        #expect(links.id(for: "Sub/Deep/Trip.md", from: "") == "Sub/Deep/Trip.md")
        // One that's called just that goes first, but beside the note.
        #expect(links.id(for: "Plan.md", from: "") == "Other/Plan.md.md")
        #expect(links.id(for: "Plan.md", from: "Sub/Deep") == "Sub/Deep/Plan.md")
    }

    /// The notes folder "Work", and a folder "Work" in "Home".
    @Test func foldersWithTheSameName() {
        let home = folder(["Work/Plan.md": "", "A.md": "[[Work/Plan]]", "B.md": "[[../Work/Plan]] [[../Work/Only]]"])
        let library = LibrarySnapshot([home, folder("Work", ["Plan.md": "", "Only.md": "", "W.md": "[[Plan]]"])])
        let links = NoteLinks(snapshot: library, root: URL(fileURLWithPath: "/n/Home", isDirectory: true))
        func check(_ file: String, _ link: String) {
            #expect(links.link(to: URL(fileURLWithPath: file), from: "") == link)
            #expect(links.target(of: String(link.dropFirst(2).dropLast(2)), from: "").flatMap { links.url(forID: $0.id)?.path } == file)
        }
        check("/n/Home/Work/Plan.md", "[[Plan]]")
        check("/n/Work/Plan.md", "[[../Work/Plan]]")
        check("/n/Work/Only.md", "[[Work/Only]]")
        #expect(links.id(for: "../Work/Only", from: "") == "Work/Only.md")
        #expect(links.id(for: "../Work/Gone", from: "") == nil)
        #expect(links.url(forDestination: "../Work/Plan.md", from: "")?.path == "/n/Work/Plan.md")
        #expect(links.url(forDestination: "Work/Plan.md", from: "")?.path == "/n/Home/Work/Plan.md")
        func sources(_ file: String) -> [String] {
            Backlinks.find(to: library.entries.first { $0.id == file }!, in: library).linked.map(\.entry.relativePath).sorted()
        }
        #expect(sources("/n/Home/Work/Plan.md") == ["A.md"])
        #expect(sources("/n/Work/Plan.md") == ["B.md", "W.md"])
    }

    @Test func namesWithColonsAndBrackets() {
        let names = ["Meeting: plan.md", "Meeting:plan.md", "Plan [1].md", "Sub/A|B.md", "Sub [x]/Plan.md", "Sub/Budget [2].pdf"]
        let library = LibrarySnapshot([folder(Dictionary(uniqueKeysWithValues: (names + ["Sub/A.md", "Plan.md"]).map { ($0, "") }))])
        let links = NoteLinks(snapshot: library, root: URL(fileURLWithPath: "/n/Home", isDirectory: true))
        func written(_ path: String, _ folder: String) -> String { links.link(to: URL(fileURLWithPath: "/n/Home/" + path), from: folder) }
        #expect(written(names[0], "Sub") == "[[Meeting: plan]]")
        #expect(written(names[2], "Sub") == "[Plan 1](../Plan%20%5B1%5D.md)")
        #expect(written(names[2], "") == "[Plan 1](Plan%20%5B1%5D.md)")
        #expect(written(names[4], "") == "[Plan](Sub%20%5Bx%5D/Plan.md)")
        for path in names {
            for folder in ["", "Sub"] {
                let link = written(path, folder) as NSString
                let found = link.hasPrefix("[[") ? links.target(of: link.substring(with: NSRange(location: 2, length: link.length - 4)), from: folder).flatMap { links.url(forID: $0.id) }
                    : MarkdownLink.destination(after: link.range(of: "](").location, in: link).flatMap { links.url(forDestination: $0, from: folder) }
                #expect(found?.path == "/n/Home/" + path, "\(link) from \(folder)")
            }
        }
        for destination in ["Meeting:%20plan.md", "Meeting%3A%20plan.md#One", "Meeting: plan.md"] {
            #expect(links.url(forDestination: destination, from: "")?.path == "/n/Home/Meeting: plan.md")
        }
        #expect(links.url(forDestination: "https://example.com/Plan.md", from: "") == nil)
        #expect(links.url(forDestination: "mailto:a@example.com", from: "") == nil)
    }

    @Test func otherFilesAndFolders() {
        let home = folder("Home", ["attachments/photo.png": "", "A.md": "![[photo.png|200]]", "B.md": "![A photo](images/photo.png)", "C.md": "[[Work/Plan]] [[Budget]]"])
        let work = folder("Work", ["Plan.md": "", "Budget.md": "", "D.md": "[[Plan]]"])
        #expect(shown(find("Home/attachments/photo.png", home, work).linked) == ["A.md:0 <photo.png>", "B.md:0 <A photo>"])
        #expect(shown(find("Work/Plan.md", home, work).linked) == ["C.md:0 <Work/Plan> Budget", "D.md:0 <Plan>"])
        #expect(shown(find("Work/Budget.md", home, work).linked) == ["C.md:0 Work/Plan <Budget>"])
    }

    @Test func usesOfSeveralFiles() {
        let library = LibrarySnapshot([
            folder("Home", ["attachments/My photo.png": "", "plan.pdf": "", "alone.png": "",
                            "A.md": "x\n![[my photo.png|200]] ![[My photo.png]]\n[[plan.pdf#page=2]]", "B.md": "![A](images/My%20photo.png)",
                            "C.md": "```\n![[My photo.png]]\n```\nMy photo.png `[[plan.pdf]]`", "D.md": "[plan](plan.pdf)"]),
            folder("Work", ["plan.pdf": "", "E.md": "[[plan.pdf]] [[Home/plan.pdf]]"]),
        ])
        let files = library.entries.filter { !$0.kind.isNote }
        let uses = Backlinks.uses(of: files, in: library).mapValues { $0.map { "\($0.entry.relativePath):\($0.line)" } }
        #expect(uses == ["/n/Home/attachments/My photo.png": ["A.md:1", "B.md:0"], "/n/Home/plan.pdf": ["A.md:2", "D.md:0", "E.md:0"], "/n/Work/plan.pdf": ["E.md:0"]])
        // The same as one at a time.
        for file in files { #expect(Backlinks.find(to: file, in: library).linked.map(\.entry) == (Backlinks.uses(of: files, in: library)[file.id] ?? []).map(\.entry)) }
    }

    @Test func mentions() {
        let found = find("Home/sea.md", folder([
            "sea.md": "# The sea around us",
            "A.md": "Reading The Sea Around Us, by the sea.",
            "B.md": "The search. Overseas. `sea`",
            "C.md": "[[Sea level]] and [sea](https://example.com)",
            "D.md": "[[sea]] is linked, and the sea isn't",
        ]))
        #expect(shown(found.unlinked) == ["A.md:0 Reading <The Sea Around Us>, by the <sea>."])
        #expect(shown(found.linked) == ["D.md:0 <sea> is linked, and the sea isn't"])
    }

    @Test func namesThatSayLittle() {
        let texts = ["A.md": "Untitled 2, ab, 2026, C++ 日本語です"]
        for name in ["Untitled 2", "ab", "2026"] { #expect(find("Home/\(name).md", folder(texts.merging(["\(name).md": ""]) { a, _ in a })).unlinked.isEmpty) }
        for name in ["C++", "日本語"] { #expect(find("Home/\(name).md", folder(texts.merging(["\(name).md": ""]) { a, _ in a })).unlinked.count == 1) }
    }

    @Test func accentsWrittenEitherWay() {
        let (one, two) = ("Caf\u{E9}", "Cafe\u{301}")
        for (name, text) in [(one, two), (two, one)] {
            let found = find("Home/\(name).md", folder(["\(name).md": "", "A.md": "[[\(text)]]", "B.md": "The \(text) again"]))
            #expect(found.linked.count == 1 && found.unlinked.count == 1)
        }
    }

    @Test func manyNotesStayInOrder() {
        let texts = Dictionary(uniqueKeysWithValues: (100..<900).map { ("N\($0).md", $0 % 2 == 0 ? "[[Plan]]" : "plan") })
        let found = find("Home/Plan.md", folder(texts.merging(["Plan.md": ""]) { a, _ in a }))
        #expect(found.linked.map(\.entry.stem) == stride(from: 100, to: 900, by: 2).map { "N\($0)" })
        #expect(found.unlinked.count == 400)
    }

    @Test func longLinesAreCut() {
        let words = String(repeating: "word ", count: 100)
        let mention = find("Home/Plan.md", folder(["Plan.md": "", "A.md": words + "[[Plan]] " + words])).linked[0].mentions[0]
        #expect(mention.text.hasPrefix("…word ") && mention.text.hasSuffix("…"))
        #expect(mention.ranges.map { (mention.text as NSString).substring(with: $0) } == ["Plan"])
        #expect((55...70).contains(mention.ranges[0].location) && mention.text.count <= 301)
    }
}
