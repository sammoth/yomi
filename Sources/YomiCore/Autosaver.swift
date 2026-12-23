import Foundation

/// Debounced save: `schedule()` on every edit, the save runs `delay`
/// seconds after the last one; `flush()` runs a pending save now.
@MainActor
public final class Autosaver {
    private let delay: TimeInterval
    private let save: () -> Void
    private var pending: DispatchWorkItem?

    public init(delay: TimeInterval = 1.0, save: @escaping () -> Void) {
        self.delay = delay
        self.save = save
    }

    public func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pending = nil
            self?.save()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    public func flush() {
        guard let work = pending else { return }
        work.cancel()
        pending = nil
        save()
    }

    public func cancel() {
        pending?.cancel()
        pending = nil
    }
}
