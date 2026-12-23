import Testing
@testable import YomiCore

struct TrailTests {
    private func trail(_ steps: String, limit: Int = 100) -> Trail<Character> {
        var trail = Trail<Character>(limit: limit)
        steps.forEach { trail.add($0) }
        return trail
    }

    @Test func backAndForward() {
        var trail = trail("abc")
        #expect(trail.neighbour(1) == nil)
        trail.move(by: -1)
        #expect(trail.current == "b")
        trail.move(by: -1)
        trail.move(by: -1)
        #expect(trail.current == "a" && trail.neighbour(-1) == nil && trail.neighbour(1) == "b")
        trail.add("d")
        #expect(trail.current == "d" && trail.neighbour(-1) == "a" && trail.neighbour(1) == nil)
    }

    @Test func passingThrough() {
        var trail = trail("ab")
        trail.add("c", replacing: true, isSame: ==)
        #expect(trail.current == "c" && trail.neighbour(-1) == "a")
        trail.add("a", replacing: true, isSame: ==)
        #expect(trail.current == "a" && trail.neighbour(-1) == nil)
        var empty = Trail<Character>()
        empty.add("a", replacing: true)
        #expect(empty.current == "a")
    }

    @Test func leavingOut() {
        var trail = trail("abcd")
        trail.move(by: -1)
        trail.removeNeighbour(-1)
        #expect(trail.current == "c" && trail.neighbour(-1) == "a" && trail.neighbour(1) == "d")
        trail.removeNeighbour(1)
        #expect(trail.current == "c" && trail.neighbour(1) == nil)
    }

    @Test func limit() {
        var trail = trail("abcd", limit: 2)
        #expect(trail.current == "d" && trail.neighbour(-1) == "c" && trail.neighbour(-2) == nil)
        trail.removeAll()
        #expect(trail.current == nil && trail.neighbour(-1) == nil)
        trail.add("e")
        #expect(trail.current == "e")
    }
}
