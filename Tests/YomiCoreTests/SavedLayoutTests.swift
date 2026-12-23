import Foundation
import Testing
@testable import YomiCore

@Suite struct SavedLayoutTests {
    private func pane(_ paths: String..., selected: Int = 0, focused: Bool = false) -> SavedLayout {
        .pane(.init(tabs: paths.map { .init(path: $0) }, selected: selected, isFocused: focused))
    }
    private func split(_ first: SavedLayout, _ second: SavedLayout) -> SavedLayout {
        .split(.init(isStacked: false, position: 0.3, first: first, second: second))
    }

    @Test func survivesSaving() throws {
        var layout = split(pane("a.md", "Work/b.md", selected: 1), split(pane("c.pdf"), pane("d.txt", focused: true)))
        #expect(try JSONDecoder().decode(SavedLayout.self, from: JSONEncoder().encode(layout)) == layout)
        layout = .pane(.init(tabs: [.init(path: "a.md", isNeovim: true, place: .init(line: 3, column: 4, fraction: 0.5))], selected: 0, isFocused: true))
        #expect(try JSONDecoder().decode(SavedLayout.self, from: JSONEncoder().encode(layout)) == layout)
    }

    @Test func searchTabsSurviveSaving() throws {
        let layout = SavedLayout.pane(.init(tabs: [.init(search: .init("\"two words\" garlic")), .init(search: .init("^- ", mode: .regex, note: "b.md")), .init(path: "a.md")], selected: 0, isFocused: true))
        #expect(try JSONDecoder().decode(SavedLayout.self, from: JSONEncoder().encode(layout)) == layout)
        // Saved before there were any.
        let old = Data(#"{"pane":{"_0":{"tabs":[{"path":"a.md","isNeovim":false}],"selected":0,"isFocused":true}}}"#.utf8)
        #expect(try JSONDecoder().decode(SavedLayout.self, from: old) == pane("a.md", focused: true))
    }

    @Test func tabsRememberWhichFolderTheyreIn() throws {
        var tab = SavedLayout.Tab(path: "a.md")
        tab.root = "/b/Work"
        let layout = SavedLayout.pane(.init(tabs: [tab], selected: 0, isFocused: true))
        #expect(try JSONDecoder().decode(SavedLayout.self, from: JSONEncoder().encode(layout)) == layout)
    }

    @Test func missingFilesGo() {
        let layout = split(pane("gone.md"), split(pane("a.md"), pane("gone.md", "b.md", "c.md", selected: 1)))
        #expect(layout.filtered { $0.path != "gone.md" } == split(pane("a.md"), pane("b.md", "c.md", selected: 0)))
        #expect(layout.filtered { _ in false } == nil)
    }

    @Test func theNextTabTakesAMissingOnesPlace() {
        let keep = { (tab: SavedLayout.Tab) in tab.path != "gone" }
        #expect(pane("a", "gone", "b", selected: 1).filtered(keep) == pane("a", "b", selected: 1))
        #expect(pane("a", "b", "gone", selected: 2).filtered(keep) == pane("a", "b", selected: 1))
        #expect(pane("a", "b", "gone", selected: 0).filtered(keep) == pane("a", "b", selected: 0))
    }

    @Test func windowsSurviveSaving() throws {
        let windows = [SavedWindow(layout: pane("a.md"), frame: "0 0 800 600 0 0 1920 1080 ", sidebarWidth: 250, showsFolders: true),
                       SavedWindow(layout: nil, isSidebarHidden: true, folderTree: .init(open: ["/b/Work", "/b/Work/Plans"], scroll: 140))]
        #expect(try SavedWindow.decode(JSONEncoder().encode(windows)) == windows)
        #expect(try SavedWindow.decode(JSONEncoder().encode(pane("a.md"))) == [SavedWindow(layout: pane("a.md"))])
        #expect(SavedWindow.decode(Data("nonsense".utf8)).isEmpty)
    }

    @Test func aSearchOfOneFolder() throws {
        let query = SearchQuery("garlic", mode: .fuzzy, folder: "/b/Work")
        let tab = SavedLayout.Tab(search: query)
        #expect(try JSONDecoder().decode(SavedLayout.Tab.self, from: JSONEncoder().encode(tab)).query == query)
        // The folder a searched note is in doesn't limit it to that too.
        var inNote = SavedLayout.Tab(search: .init("garlic", note: "Budget.md"))
        inNote.root = "/b/Work"
        #expect(inNote.query == SearchQuery("garlic", note: "Budget.md"))
    }
}
