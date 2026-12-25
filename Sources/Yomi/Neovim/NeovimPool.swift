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

    /// Saves what's in it first, however the tab came to leave it.
    func giveBack(_ controller: NeovimController) {
        let session = controller.session
        saveOrAsk(controller)
        session.onExit = nil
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
        NeovimSession.stop(all.map(\.session))
    }

    /// Saves what's in them. Calls back when that's done, or after a few
    /// seconds if one doesn't answer.
    func saveAll(then done: @escaping @MainActor () -> Void) { saveAll { (_: [NeovimSession.Unsaved]?) in done() } }

    /// With what couldn't be saved; nil if one doesn't answer.
    func saveAll(then done: @escaping @MainActor ([NeovimSession.Unsaved]?) -> Void) {
        var waiting = 1
        var unsaved: [NeovimSession.Unsaved]? = []
        var isDone = false
        func finish(_ result: [NeovimSession.Unsaved]?) {
            guard !isDone else { return }
            isDone = true
            done(result)
        }
        func answered(_ files: [NeovimSession.Unsaved]?) {
            waiting -= 1
            unsaved = files.flatMap { files in unsaved.map { $0 + files } }
            if waiting == 0 { finish(unsaved) }
        }
        for controller in all where controller.session.isRunning {
            waiting += 1
            controller.session.saveAll(then: answered)
        }
        if waiting > 1 { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { finish(nil) } } }
        answered([])
    }

    /// Saves them, waiting for it, and says what would be lost if they quit.
    func unsavedNow() -> [Unsaved] {
        all.flatMap { controller -> [Unsaved] in
            if let left = controller.session.saveAllNow() {
                return left.files.map { .note($0.url) } + left.unnamed.map { .unnamed(firstLine: $0) }
            }
            if let file = controller.fileURL { return [.note(file)] }
            // There's no telling what's in it.
            return controller.session.hasAnswered ? [.unnamed(firstLine: nil)] : []
        }
    }

    enum Unsaved {
        case note(URL)
        /// Neovim lets one write into a buffer that isn't a file yet.
        case unnamed(firstLine: String?)
    }

    /// A file or folder was moved, or is gone (nil).
    func moved(from old: URL, to new: URL?) { all.forEach { $0.session.moved(from: old, to: new) } }

    // MARK: Asking

    private var isAsking = false

    /// Saves what's in a Neovim that nobody sees now, and asks about the rest.
    private func saveOrAsk(_ controller: NeovimController) {
        let session = controller.session
        session.saveAll { [weak self] unsaved in
            if let unsaved { self?.ask(about: unsaved, in: session) }
            else if session.isRunning, session.hasAnswered { self?.askAboutNoAnswer(from: controller) }
        }
    }

    /// On a window, or by itself if the last one was closed.
    private func show(_ alert: NSAlert, then answered: @escaping @MainActor (NSApplication.ModalResponse) -> Void) {
        if let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeKey }) {
            alert.beginSheetModal(for: window) { response in MainActor.assumeIsolated { answered(response) } }
        } else {
            // From the run loop: in a block of the main queue, the queue would
            // stand still until the alert is answered.
            RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { answered(alert.runModal()) } }
        }
    }

    /// There's no telling what's unsaved in it.
    private func askAboutNoAnswer(from controller: NeovimController) {
        guard !isAsking else { return }
        let name = controller.fileURL.map { "\u{201C}\(NeovimController.note(for: $0).lastPathComponent)\u{201D}" } ?? "A note"
        guard ProcessInfo.processInfo.environment["YOMI_SNAPSHOT"] == nil else {
            return NSLog("Yomi: asks about no answer for \(name)")
        }
        isAsking = true
        let alert = NSAlert()
        alert.messageText = "\(name) may have changes in Neovim that aren\u{2019}t saved"
        alert.informativeText = "Neovim couldn\u{2019}t be asked to save. It may be waiting for a key: to see it, open the note and choose Edit in Neovim."
        alert.addButton(withTitle: "Try Again")
        alert.addButton(withTitle: "Not Now")
        show(alert) { [weak self] response in
            self?.isAsking = false
            if response == .alertFirstButtonReturn { self?.saveOrAsk(controller) }
        }
    }

    /// A tab left these in a Neovim that nobody sees now, so ask about them
    /// one by one.
    private func ask(about files: [NeovimSession.Unsaved], in session: NeovimSession) {
        guard let file = files.first, !isAsking else { return }
        let rest = Array(files.dropFirst())
        let name = NeovimController.note(for: file.url).lastPathComponent
        guard ProcessInfo.processInfo.environment["YOMI_SNAPSHOT"] == nil else {
            return NSLog("Yomi: asks about \(name), changed=\(file.changed)")
        }
        isAsking = true
        let alert = NSAlert()
        alert.messageText = "\u{201C}\(name)\u{201D} has changes in Neovim that aren\u{2019}t saved"
        alert.informativeText = file.changed ? "It was also changed on disk. Which version do you want to keep?" : "Neovim couldn\u{2019}t save it."
        alert.addButton(withTitle: file.changed ? "Neovim\u{2019}s Version" : "Try Again")
        alert.addButton(withTitle: file.changed ? "The One on Disk" : "Discard Changes").hasDestructiveAction = true
        alert.addButton(withTitle: "Not Now")
        show(alert) { [weak self] response in
            self?.isAsking = false
            guard response != .alertThirdButtonReturn else { self?.ask(about: rest, in: session); return }
            session.choose(file, keeping: response == .alertFirstButtonReturn) { left in
                // Again if it still couldn't be saved.
                self?.ask(about: (left ?? []).filter { $0.path == file.path } + rest, in: session)
            }
        }
    }
}
