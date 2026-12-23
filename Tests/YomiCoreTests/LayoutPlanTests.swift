import Foundation
import Testing
@testable import YomiCore

@Suite struct LayoutPlanTests {
    private func pane(_ notes: String...) -> LayoutPlan { .pane(.init(notes.map { .init($0) })) }

    @Test func typed() throws {
        #expect(try LayoutPlan("Plan.md") == pane("Plan.md"))
        #expect(try LayoutPlan("Plan.md#Next steps, Tasks.md | Log.txt / Work/Ideas.md:4")
            == .split(.init(isStacked: false, [pane("Plan.md#Next steps", "Tasks.md"), .split(.init(isStacked: true, [pane("Log.txt"), pane("Work/Ideas.md:4")]))])))
        #expect(try LayoutPlan("(a|b, c) / d") == .split(.init(isStacked: true, [.split(.init(isStacked: false, [pane("a"), pane("b", "c")])), pane("d")])))
        #expect(try LayoutPlan("Plan (old).md | (Plan (new) / x)")
            == .split(.init(isStacked: false, [pane("Plan (old).md"), .split(.init(isStacked: true, [pane("Plan (new)"), pane("x")]))])))
        #expect(try LayoutPlan(#""a, b | c.md":3, d"#) == pane("a, b | c.md:3", "d"))
        for wrong in ["", "a |", "| a", "a,, b", "(a | b", "a)", "(a) b", "\"a", "a / / b"] {
            #expect(throws: CommandProblem.self, "\(wrong)") { try LayoutPlan(wrong) }
        }
    }

    @Test func fromJSON() throws {
        let text = #"{"columns": [{"tabs": ["Plan.md:3", {"note": "Log.txt", "neovim": true}], "selected": 2, "focused": true}, {"rows": [{"tabs": ["a"]}, {"tabs": [{"search": "x y", "mode": "regex"}]}]}], "sizes": [30, 70]}"#
        var log = LayoutPlan.Tab("Log.txt"), search = LayoutPlan.Tab()
        log.isNeovim = true
        (search.search, search.mode) = ("x y", .regex)
        let plan = LayoutPlan.split(.init(isStacked: false, [
            .pane(.init([.init("Plan.md:3"), log], selected: 2, isFocused: true)),
            .split(.init(isStacked: true, [pane("a"), .pane(.init([search]))])),
        ], sizes: [30, 70]))
        #expect(try LayoutPlan(text) == plan)
        #expect(try LayoutPlan(String(decoding: JSONEncoder().encode(plan), as: UTF8.self)) == plan)
        for wrong in ["{", "{}", #"{"tabs": []}"#, #"{"tabs": ["a"], "select": 1}"#, #"{"tabs": ["a"], "selected": 0}"#, #"{"tabs": ["a"], "rows": []}"#, #"{"tabs": [{}]}"#,
                      #"{"tabs": [{"note": "a", "nvim": true}]}"#, #"{"rows": [{"tabs": ["a"]}], "sizes": [1, 2]}"#, #"{"tabs": [{"note": "a", "line": 0}]}"#] {
            #expect(throws: CommandProblem.self, "\(wrong)") { try LayoutPlan(wrong) }
        }
        #expect(throws: CommandProblem("The layout\u{2019}s JSON isn\u{2019}t right: columns[0].tabs[0]: a tab has a note or a search.")) {
            try LayoutPlan(#"{"columns": [{"tabs": [{}]}]}"#)
        }
    }

    @Test func openedAndPrinted() throws {
        let plan = LayoutPlan.split(.init(isStacked: false, [
            pane("a"), .split(.init(isStacked: true, [pane("b"), pane("c")], sizes: [50, 50])), .pane(.init([.init("d"), .init("e")], selected: 2, isFocused: true)),
        ], sizes: [20, 30, 50]))
        let saved = plan.saved { .init(path: $0.note!) }
        guard case .split(let outer) = saved, case .split(let inner) = outer.second else { Issue.record("no splits"); return }
        #expect(outer.position == 0.2)
        #expect(inner.position == 0.375)
        #expect(LayoutPlan(saved) { .init($0.path) } == plan)
        // The other way round, still three in a row.
        let left = SavedLayout.split(.init(isStacked: false, position: 0.5, first: .split(.init(isStacked: false, position: 0.5, first: try LayoutPlan("a").saved { .init(path: $0.note!) },
            second: try LayoutPlan("b").saved { .init(path: $0.note!) })), second: try LayoutPlan("c").saved { .init(path: $0.note!) }))
        #expect(LayoutPlan(left) { .init($0.path) } == .split(.init(isStacked: false, [pane("a"), pane("b"), pane("c")], sizes: [25, 25, 50])))
        #expect(LayoutPlan(left) { $0.path == "b" ? .init("b") : nil } == pane("b"))
        #expect(LayoutPlan(left) { _ in nil } == nil)
        guard case .split(let even) = try LayoutPlan("a | b | c").saved({ .init(path: $0.note!) }) else { Issue.record("no split"); return }
        #expect(abs(even.position - 1 / 3) < 0.001)
    }
}
