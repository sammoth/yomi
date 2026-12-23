import AppKit

/// The Neovims, shared by every window. A tab takes one while it shows Neovim and gives it
/// back after, still running with its buffers, for whichever tab wants one
/// next. So there's normally one, and more only while several tabs show
/// Neovim at the same time.
@MainActor
final class NeovimPool {
    private var all: [NeovimController] = []
    private(set) var idle: [NeovimController] = []
    private var checkTimeScheduled = false
    /// The latest request by a tab to have a note in Neovim. Answers to
    /// earlier ones are ignored.
    var request = 0

    func take() -> NeovimController {
        if let controller = idle.popLast() { return controller }
        let session = NeovimSession()
        if ProcessInfo.processInfo.environment["YOMI_SNAPSHOT"] != nil {
            // Tests mustn't load the user's config or write swap files.
            // YOMI_NVIM_USER_CONFIG loads the config (still no swap or shada).
            session.extraArguments = ProcessInfo.processInfo.environment["YOMI_NVIM_USER_CONFIG"] != nil
                ? ["-n", "-i", "NONE"] : ["--clean", "-n"]
        }
        let controller = NeovimController(session: session)
        all.append(controller)
        return controller
    }

    func giveBack(_ controller: NeovimController) {
        controller.session.onExit = nil
        controller.removeFromParent()
        controller.view.removeFromSuperview()
        if !idle.contains(where: { $0 === controller }) { idle.append(controller) }
    }

    /// Has the other Neovims save a file and drop its buffer, so opening it
    /// in `controller` doesn't run into their swap file.
    func release(_ url: URL, for controller: NeovimController, then ready: @escaping @MainActor () -> Void) {
        let others = all.filter { $0 !== controller && $0.session.isRunning }
        guard !others.isEmpty else { ready(); return }
        var waiting = others.count
        for other in others {
            other.session.release(NeovimController.editableFile(for: url)) {
                waiting -= 1
                if waiting == 0 { ready() }
            }
        }
    }

    /// Files changed on disk (Yomi's saves, git, Finder): each Neovim
    /// reloads buffers it hasn't modified.
    func checkTime() {
        guard !checkTimeScheduled, all.contains(where: \.session.isRunning) else { return }
        checkTimeScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.checkTimeScheduled = false
                self.all.forEach { $0.session.checkTime() }
            }
        }
    }

    /// Saves and quits them all (on quit, or when another folder opens).
    func stopAll() {
        all.forEach { $0.session.stop() }
    }

    /// Saves what's in them. Calls back when that's done, or after a few
    /// seconds if one doesn't answer.
    func saveAll(then done: @escaping @MainActor () -> Void) {
        let group = DispatchGroup()
        for controller in all where controller.session.isRunning {
            group.enter()
            controller.session.saveAll { group.leave() }
        }
        var isDone = false
        func finish() {
            guard !isDone else { return }
            isDone = true
            done()
        }
        group.notify(queue: .main) { MainActor.assumeIsolated { finish() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { finish() } }
    }
}
