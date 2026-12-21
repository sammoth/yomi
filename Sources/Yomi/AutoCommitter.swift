import AppKit
import YomiCore

/// Commits changes in the notes folder to git when it's inside a repository.
///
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
        case failed(String)
    }

    private(set) var state: State = .notRepository {
        didSet { NotificationCenter.default.post(name: Self.didChange, object: self) }
    }
    private(set) var repository: GitRepository?

    static let settleDelay: TimeInterval = 2
    static let minimumInterval: TimeInterval = 10
    static let retryDelay: TimeInterval = 5

    private let workspace: Workspace
    private let queue = DispatchQueue(label: "yomi.git", qos: .utility)
    private var timer: Timer?
    private var isCommitting = false
    private var changedDuringCommit = false
    private var lastCommitAt: Date?
    private var lastMessage: String?
    private var detectGeneration = 0

    init(workspace: Workspace) {
        self.workspace = workspace
        NotificationCenter.default.addObserver(self, selector: #selector(workspaceDidChange(_:)),
                                               name: Workspace.didChange, object: workspace)
        NotificationCenter.default.addObserver(self, selector: #selector(rootDidChange),
                                               name: Workspace.didOpenRoot, object: workspace)
    }

    // MARK: Settings

    private var settingsKey: String? { workspace.root.map { "autoCommit:" + $0.path } }

    /// On by default for any folder in a repository.
    var isEnabled: Bool {
        get { settingsKey.map { UserDefaults.standard.object(forKey: $0) as? Bool ?? true } ?? false }
        set {
            guard let key = settingsKey else { return }
            UserDefaults.standard.set(newValue, forKey: key)
            refreshState()
            if newValue { schedule(after: 0) }
        }
    }

    var isRepository: Bool { repository != nil }

    // MARK: Folder changes

    /// A new root was opened: find its repository in the background.
    @objc func rootDidChange() {
        timer?.invalidate()
        timer = nil
        repository = nil
        state = .notRepository
        detectGeneration += 1
        let generation = detectGeneration
        guard let root = workspace.root else { return }
        queue.async { [weak self] in
            let found = GitRepository.find(for: root)
            DispatchQueue.main.async {
                guard let self, generation == self.detectGeneration else { return }
                self.repository = found
                self.lastCommitAt = nil
                self.lastMessage = nil
                self.refreshState()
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
        guard !paths.isEmpty else { return }
        schedule(after: Self.settleDelay)
    }

    // MARK: Committing

    /// Commit now (switching notes, the Commit Now menu item).
    func commitNow() {
        schedule(after: 0)
    }

    /// Schedules a commit `delay` seconds from now, pushed back so commits
    /// are at least `minimumInterval` apart. An earlier pending commit wins.
    private func schedule(after delay: TimeInterval) {
        guard repository != nil, isEnabled else { return }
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
        guard let repository, isEnabled, !isCommitting else { return }
        isCommitting = true
        changedDuringCommit = false
        state = .committing
        queue.async { [weak self] in
            let result = Result { try repository.commitChanges() }
            DispatchQueue.main.async { self?.finishCommit(result) }
        }
    }

    private func finishCommit(_ result: Result<GitRepository.Outcome, Error>) {
        debug("finish \(result) changedDuringCommit=\(changedDuringCommit)")
        isCommitting = false
        switch result {
        case .success(.committed(let message)):
            lastCommitAt = Date()
            lastMessage = message
            state = .idle(lastCommit: lastCommitAt, message: message)
        case .success(.nothingToCommit):
            state = .idle(lastCommit: lastCommitAt, message: lastMessage)
        case .failure(let error):
            if let failure = error as? GitRepository.Failure, failure.isLocked {
                // Another git (a terminal, an editor) is busy: try again shortly.
                state = .idle(lastCommit: lastCommitAt, message: lastMessage)
                schedule(after: Self.retryDelay)
                return
            }
            state = .failed("\(error)")
        }
        if changedDuringCommit { schedule(after: Self.settleDelay) }
    }

    /// On quit: commit what's left, waiting up to a few seconds.
    func commitBeforeQuit() {
        timer?.invalidate()
        timer = nil
        guard let repository, isEnabled else { return }
        let done = DispatchSemaphore(value: 0)
        queue.async {
            _ = try? repository.commitChanges()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 5)
    }

    /// Clears an error so the next change tries again.
    func dismissFailure() {
        if case .failed = state {
            state = .idle(lastCommit: lastCommitAt, message: lastMessage)
            schedule(after: 0)
        }
    }

    // MARK: Status text

    /// One line for the sidebar footer, nil to hide it.
    var statusText: String? {
        switch state {
        case .notRepository: nil
        case .off: "Auto-commit off"
        case .committing: "Committing…"
        case .failed: "Git commit failed"
        case .idle(let date?, _):
            "Committed " + date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
        case .idle(nil, _): "Auto-commit on"
        }
    }

    var statusDetail: String? {
        switch state {
        case .failed(let message): message
        case .idle(_, let message?): "Last commit: " + message
        default: nil
        }
    }
}
