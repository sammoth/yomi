import AppKit
import YomiCore

/// Commits changes in one notes folder to git when it's a repository.
///
/// Only when that's turned on for the folder: until then, just when asked.
/// Any change the folder watcher sees (the app's own saves, Neovim, Finder)
/// schedules a commit. Commits run one at a time on a background queue,
/// at most one every `minimumInterval` seconds, and straight away when you
/// switch notes or quit.
@MainActor
final class AutoCommitter {
    static let didChange = Notification.Name("YomiAutoCommitterDidChange")

    enum State: Equatable {
        case notRepository
        case off
        case idle(lastCommit: Date?, message: String?)
        case committing
        /// For a merge or the like to be finished, outside the app.
        case waiting
        case failed(String)
    }

    private(set) var state: State = .notRepository {
        didSet { NotificationCenter.default.post(name: Self.didChange, object: self) }
    }
    private(set) var repository: GitRepository?

    static let settleDelay: TimeInterval = 2
    static let minimumInterval: TimeInterval = 10
    static let retryDelay: TimeInterval = 5
    static let waitingDelay: TimeInterval = 15

    let folder: NotesFolder
    private let queue = DispatchQueue(label: "yomi.git", qos: .utility)
    private var timer: Timer?
    private var isCommitting = false
    private var changedDuringCommit = false
    private var lastCommitAt: Date?
    private var lastMessage: String?
    private lazy var wasMissing = folder.isMissing
    private(set) lazy var sync = GitSync(committer: self, workspace: workspace)
    private let workspace: Workspace

    init(folder: NotesFolder, workspace: Workspace) {
        self.folder = folder
        self.workspace = workspace
        _ = sync
        NotificationCenter.default.addObserver(self, selector: #selector(workspaceDidChange(_:)),
                                               name: Workspace.didChange, object: workspace)
        findRepository()
    }

    // MARK: Settings

    /// Tests leave the real settings alone.
    private var isEnabledInTest: Bool?
    private var settingsKey: String { "autoCommit:" + folder.url.path }

    /// Off until it's turned on: the first commit takes everything that isn't
    /// committed yet, and that may not be wanted.
    var isEnabled: Bool {
        get { isEnabledInTest ?? UserDefaults.standard.object(forKey: settingsKey) as? Bool ?? false }
        set {
            if ProcessInfo.processInfo.environment["YOMI_SNAPSHOT"] != nil { isEnabledInTest = newValue }
            else { UserDefaults.standard.set(newValue, forKey: settingsKey) }
            refreshState()
            if newValue { schedule(after: 0) }
        }
    }

    /// It used to be on by default. Keeps it on for the repositories that were
    /// open then, once.
    static func keepSettings(for folders: [URL], in defaults: UserDefaults = .standard) {
        let key = "autoCommitIsOffByDefault"
        guard !defaults.bool(forKey: key) else { return }
        for folder in folders where defaults.object(forKey: "autoCommit:" + folder.path) == nil {
            // One whose disk isn't connected can't be looked at.
            if !NotesFolder.exists(folder) || GitRepository.find(for: folder) != nil { defaults.set(true, forKey: "autoCommit:" + folder.path) }
        }
        defaults.set(true, forKey: key)
    }

    var isRepository: Bool { repository != nil }

    var hasFailed: Bool { failure != nil }

    /// What to call what went wrong, and what git said.
    var failure: (title: String, message: String)? {
        if case .failed(let message) = state { return ("Git commit failed", message) }
        return sync.problem.map { ("Git sync failed", $0) }
    }

    /// Something that's shown did.
    func changed() { NotificationCenter.default.post(name: Self.didChange, object: self) }

    // MARK: Folder changes

    private var isLooking = false

    /// Looks for the folder's repository in the background.
    private func findRepository() {
        guard !folder.isMissing, !isLooking else { return }
        isLooking = true
        let root = folder.url
        queue.async { [weak self] in
            let found = GitRepository.find(for: root)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isLooking = false
                self.repository = found
                self.refreshState()
                // What was changed while it wasn't open, before it mixes with
                // the first edit.
                self.commitNow()
            }
        }
    }

    private func refreshState() {
        guard repository != nil else { state = .notRepository; return }
        guard isEnabled else { state = .off; return }
        if case .failed = state { return }
        state = .idle(lastCommit: lastCommitAt, message: lastMessage)
    }

    @objc private func workspaceDidChange(_ notification: Notification) {
        // The first scan after opening a folder isn't a change to commit.
        let paths = notification.userInfo?[Workspace.changedPathsKey] as? [String] ?? []
        // Its disk was connected since.
        if wasMissing, !folder.isMissing { findRepository() }
        wasMissing = folder.isMissing
        guard paths.contains(where: { folder.relativePath(of: URL(fileURLWithPath: $0)) != nil }) else { return }
        schedule(after: Self.settleDelay)
    }

    // MARK: Committing

    /// Commit now, if that's on (switching notes).
    func commitNow() {
        schedule(after: 0)
    }

    /// The user wants a commit, also with auto-commit off.
    private var isAsked = false

    /// The Commit Changes Now menu item.
    func commitAsAsked() {
        isAsked = true
        if case .failed = state { state = .idle(lastCommit: lastCommitAt, message: lastMessage) }
        schedule(after: 0)
    }

    /// Schedules a commit `delay` seconds from now, pushed back so commits
    /// are at least `minimumInterval` apart. An earlier pending commit wins.
    private func schedule(after delay: TimeInterval) {
        guard repository != nil, isEnabled || isAsked, !folder.isMissing else { return }
        if isCommitting { changedDuringCommit = true; return }
        var wait = delay
        if let last = lastCommitAt, delay > 0 {
            wait = max(wait, Self.minimumInterval - Date().timeIntervalSince(last))
        }
        let fireDate = Date().addingTimeInterval(wait)
        if let timer, timer.fireDate <= fireDate { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.startCommit() }
        }
    }

    private func debug(_ message: String) {
        if ProcessInfo.processInfo.environment["YOMI_DEBUG"] != nil { NSLog("Yomi git: \(message)") }
    }

    private func startCommit() {
        debug("start (committing=\(isCommitting))")
        timer = nil
        guard let repository, isEnabled || isAsked, !isCommitting else { return }
        let asked = isAsked
        isAsked = false
        isCommitting = true
        changedDuringCommit = false
        // Not every time it looks whether it can.
        if state != .waiting { state = .committing }
        enqueue { [weak self] in
            let result = Result { try repository.commitChanges() }
            DispatchQueue.main.async { self?.finishCommit(result, asked: asked) }
        }
    }

    private func finishCommit(_ result: Result<GitRepository.Outcome, Error>, asked: Bool = false) {
        debug("finish \(result) changedDuringCommit=\(changedDuringCommit)")
        isCommitting = false
        switch result {
        case .success(.committed(let message)):
            lastCommitAt = Date()
            lastMessage = message
            folder.checkDates()
            sync.committed()
            state = .idle(lastCommit: lastCommitAt, message: message)
        case .success(.nothingToCommit):
            state = .idle(lastCommit: lastCommitAt, message: lastMessage)
        case .success(.waiting) where !isEnabled:
            state = .failed("A merge or rebase isn\u{2019}t finished in this folder.")
        case .success(.waiting):
            // Finishing it needn't change any notes, so look again.
            state = .waiting
            schedule(after: Self.waitingDelay)
            return
        case .failure(let error):
            if let failure = error as? GitRepository.Failure, failure.isLocked {
                // Another git (a terminal, an editor) is busy: try again shortly.
                state = .idle(lastCommit: lastCommitAt, message: lastMessage)
                if asked { isAsked = true }
                schedule(after: Self.retryDelay)
                return
            }
            state = .failed("\(error)")
        }
        if changedDuringCommit { schedule(after: Self.settleDelay) }
    }

    /// Commits what there is now, if that's on, without waiting any longer.
    /// Throws if it couldn't.
    func commitPending() async throws {
        guard let repository, isEnabled, !folder.isMissing else { return }
        timer?.invalidate()
        timer = nil
        let result = await withCheckedContinuation { done in
            enqueue { done.resume(returning: Self.retrying { try repository.commitChanges() }) }
        }
        finishCommit(result)
        if try result.get() == .waiting { throw Self.unfinished("commit") }
    }

    private nonisolated static func unfinished(_ command: String) -> GitRepository.Failure {
        .init(command: command, output: "A merge or rebase isn\u{2019}t finished in this folder.")
    }

    /// Another git (a terminal, an editor) can be busy for a moment.
    private nonisolated static func retrying(_ body: () throws -> GitRepository.Outcome) -> Result<GitRepository.Outcome, Error> {
        var result = Result(catching: body)
        for _ in 0..<10 {
            guard case .failure(let error as GitRepository.Failure) = result, error.isLocked else { break }
            Thread.sleep(forTimeInterval: 0.2)
            result = Result(catching: body)
        }
        return result
    }

    /// How many times something was put on the queue.
    private var turns = 0

    private func enqueue(_ body: @escaping () -> Void) {
        turns += 1
        queue.async(execute: body)
    }

    /// Does something between commits, off the main thread.
    func whenIdle(_ body: @escaping () -> Void) { enqueue(body) }

    /// What was found out about a file that's to be replaced.
    struct Replaceable {
        /// Not committed, so replacing it loses them.
        let changes: [GitRepository.Change]
        /// As it was then.
        let state: DiskState
        fileprivate let turn: Int
    }

    /// Commits what there is, if that's on, so that the file or package at
    /// `path` can be replaced without losing anything. Then says what isn't
    /// committed in it.
    func commitBeforeReplacing(_ path: String) async throws -> Replaceable {
        guard let repository else { throw GitRepository.Failure(command: "restore", output: "This folder isn\u{2019}t a git repository any more.") }
        let commits = isEnabled
        return try await withCheckedThrowingContinuation { done in
            enqueue { [turn = turns + 1] in
                done.resume(with: Result {
                    // What's put back couldn't be committed.
                    if try repository.isUnfinished() { throw Self.unfinished("restore") }
                    if commits { _ = try? repository.commitChanges() }
                    // First, so that whatever is written from here on is noticed.
                    let state = DiskState(of: repository.notesRoot.appendingPathComponent(path))
                    return Replaceable(changes: try repository.changesLost(byReplacing: path), state: state, turn: turn)
                })
            }
        }
    }

    /// Nothing was written to the file since, and no commit started that could
    /// take what's put back before it gets one of its own.
    func isCurrent(_ found: Replaceable, for url: URL) -> Bool {
        turns == found.turn && DiskState(of: url) == found.state
    }

    /// Gives a file that was just put back a commit of its own, even with
    /// auto-commit off. `done` gets what went wrong with it.
    func commitRestored(_ path: String, to version: GitRepository.Version, then done: @escaping @MainActor (Error?) -> Void) {
        guard let repository else { return }
        enqueue {
            let result = Self.retrying { try repository.commitRestored(path, to: version) }
            DispatchQueue.main.async {
                self.debug("restored \(path): \(result)")
                switch result {
                case .success(.committed(let message)):
                    self.lastCommitAt = Date()
                    self.lastMessage = message
                    self.folder.checkDates()
                    self.sync.committed()
                    self.refreshState()
                    done(nil)
                case .success: done(nil)
                case .failure(let error): done(error)
                }
            }
        }
    }

    /// Commits what's left. `group` is done when it is.
    func commitLast(in group: DispatchGroup) {
        timer?.invalidate()
        timer = nil
        guard let repository, isEnabled, !folder.isMissing else { return }
        queue.async(group: group) { _ = try? repository.commitChanges() }
    }

    /// Clears an error and tries again.
    func dismissFailure() {
        sync.dismissProblem()
        if case .failed = state { commitAsAsked() }
    }

    // MARK: Status text

    /// One line for the sidebar footer, nil to hide it.
    var statusText: String? {
        if let activity = sync.activity { return activity }
        if let failure { return failure.title }
        return switch state {
        case .notRepository: nil
        case .off: "Auto-commit off"
        case .committing: "Committing…"
        case .waiting: "Auto-commit is waiting"
        case .failed: "Git commit failed"
        case .idle(let date?, _):
            "Committed " + date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
        case .idle(nil, _): isEnabled ? "Auto-commit on" : "Auto-commit off"
        }
    }

    var statusDetail: String? {
        if let failure { return failure.message }
        return switch state {
        case .waiting: "A merge or rebase isn\u{2019}t finished in this folder. Changes will be committed once it is."
        case .idle(_, let message?): "Last commit: " + message
        default: nil
        }
    }
}

/// The committers of all the open notes folders.
@MainActor
final class GitCommitters {
    private(set) var all: [AutoCommitter] = []
    private let workspace: Workspace

    init(workspace: Workspace) {
        self.workspace = workspace
        NotificationCenter.default.addObserver(self, selector: #selector(foldersDidChange), name: Workspace.didChangeFolders, object: workspace)
        foldersDidChange()
    }

    @objc private func foldersDidChange() {
        let closed = all.filter { committer in !workspace.folders.contains { $0 === committer.folder } }
        all = workspace.folders.map { folder in all.first { $0.folder === folder } ?? AutoCommitter(folder: folder, workspace: workspace) }
        closed.forEach { $0.sync.stop() }
        Self.commitLast(closed)
        NotificationCenter.default.post(name: AutoCommitter.didChange, object: nil)
    }

    /// The one for the notes folder a file is in.
    func committer(for url: URL) -> AutoCommitter? {
        workspace.folder(of: url).flatMap { folder in all.first { $0.folder === folder } }
    }

    func commitNow() { all.forEach { $0.commitNow() } }
    func commitBeforeQuit() { Self.commitLast(all) }

    /// Waits up to a few seconds.
    private static func commitLast(_ committers: [AutoCommitter]) {
        let group = DispatchGroup()
        committers.forEach { $0.commitLast(in: group) }
        _ = group.wait(timeout: .now() + 5)
    }
}
