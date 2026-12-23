/// The places someone has been, as in a browser: going back keeps what's
/// ahead until they go somewhere else.
public struct Trail<Step> {
    private var steps: [Step] = []
    private var index = -1
    private let limit: Int

    public init(limit: Int = 100) { self.limit = limit }

    public var current: Step? {
        get { steps.indices.contains(index) ? steps[index] : nil }
        set { if let newValue, steps.indices.contains(index) { steps[index] = newValue } }
    }

    /// The one before (-1) or after (1) the current one.
    public func neighbour(_ offset: Int) -> Step? {
        steps.indices.contains(index + offset) ? steps[index + offset] : nil
    }

    /// Goes to a new place. `replacing` the current one leaves that out, as
    /// something only passed through; `isSame` says if that leads back to the
    /// one before.
    public mutating func add(_ step: Step, replacing: Bool = false, isSame: (Step, Step) -> Bool = { _, _ in false }) {
        steps.removeSubrange((index + 1)...)
        if replacing, !steps.isEmpty {
            steps.removeLast()
            if let last = steps.last, isSame(last, step) {
                index = steps.count - 1
                return
            }
        }
        steps.append(step)
        steps.removeFirst(max(0, steps.count - limit))
        index = steps.count - 1
    }

    public mutating func move(by offset: Int) {
        if steps.indices.contains(index + offset) { index += offset }
    }

    /// Leaves out the one before or after, which can't be gone to any more.
    public mutating func removeNeighbour(_ offset: Int) {
        guard offset != 0, steps.indices.contains(index + offset) else { return }
        steps.remove(at: index + offset)
        if offset < 0 { index -= 1 }
    }

    public mutating func updateAll(_ body: (inout Step) -> Void) {
        for i in steps.indices { body(&steps[i]) }
    }

    public mutating func removeAll() {
        steps = []
        index = -1
    }
}
