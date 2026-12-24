import AppKit
import os
import YomiCore

/// Pushes and pulls one notes folder. Made by its `AutoCommitter`, whose
/// queue the merges take turns on with commits.
@MainActor
final class GitSync {
    enum Action { case pull, push, sync }

    private unowned let committer: AutoCommitter
    /// Its folder can be closed while this is at it.
    private var kept: AutoCommitter?
    private let workspace: Workspace
    /// The network can be slow, and commits needn't wait for it.
    private let network = DispatchQueue(label: "yomi.git.network", qos: .userInitiated)

    /// "Pulling…" while it's at it.
    private(set) var activity: String? { didSet { committer.changed() } }
    /// Why the last one failed.
    private(set) var problem: String?
    /// What that was, to try again.
    private(set) var lastAction = Action.sync
    /// Saves what's open in a folder, also in Neovim. Throws if some of it
    /// couldn't be.
    static var saveNotes: ((URL) async throws -> Void)?

    init(committer: AutoCommitter, workspace: Workspace) {
        self.committer = committer
        self.workspace = workspace
        NotificationCenter.default.addObserver(self, selector: #selector(becameActive), name: NSApplication.didBecomeActiveNotification, object: nil)
        scheduleRegularly()
    }

    /// The notes folder was closed.
    func stop() {
        regularTimer?.invalidate()
        soonTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    func dismissProblem() { problem = nil }

    // MARK: Once

    /// `done` gets what went wrong, if anything did.
    func run(_ action: Action, then done: @escaping @MainActor (String?) -> Void = { _ in }) {
        guard activity == nil, let repository = committer.repository, !committer.folder.isMissing else { return }
        lastRun = Date()
        lastAction = action
        kept = committer
        activity = action == .pull ? "Pulling…" : action == .push ? "Pushing…" : "Syncing…"
        func finish(_ problem: String?) {
            self.problem = problem
            activity = nil
            done(problem)
            kept = nil
        }
        func failed(_ error: Error) {
            let advice = (error as? LocalizedError)?.recoverySuggestion.map { " " + $0 } ?? ""
            finish((error as? GitRepository.Failure)?.output ?? error.localizedDescription + advice)
        }
        /// Saves every open note, and commits if that's on. Nothing is merged
        /// or sent when that fails: it would leave out what's newest, and a
        /// merge could be saved over.
        func save(then next: @escaping @MainActor () -> Void) {
            Task {
                do {
                    try await Self.saveNotes?(committer.folder.url)
                    try await committer.commitPending()
                } catch { return failed(error) }
                next()
            }
        }

        /// The slow parts, off the main thread.
        func work<T>(_ body: @escaping () throws -> T, then next: @escaping @MainActor (T) -> Void) {
            network.async {
                let result = Result(catching: body)
                DispatchQueue.main.async {
                    switch result {
                    case .success(let value): next(value)
                    case .failure(let error): failed(error)
                    }
                }
            }
        }

        func push() {
            work({ () -> Bool in
                guard let upstream = try repository.upstream(), upstream.ahead > 0 else { return false }
                try repository.push(to: upstream)
                return true
            }) { _ in finish(nil) }
        }

        func merge(from upstream: GitRepository.Upstream, tries: Int) {
            save {
                self.merge(repository) { result in
                    switch result {
                    case .success(.conflicts(let files)): finish(Self.explain(files, upstream.name))
                    case .success: action == .pull ? finish(nil) : push()
                    case .failure(let error):
                        // Something was written since the commit.
                        if tries > 0, self.committer.isEnabled { merge(from: upstream, tries: tries - 1) } else { failed(error) }
                    }
                }
            }
        }

        save {
            work({ try repository.upstream() }) { upstream in
                guard let upstream else {
                    return finish("The current branch isn\u{2019}t connected to one on a remote. In a terminal, \u{201C}git push -u origin HEAD\u{201D} connects it.")
                }
                if action == .push { return push() }
                work({ try repository.fetch(from: upstream) }) { merge(from: upstream, tries: 2) }
            }
        }
    }

    private static func explain(_ files: [String], _ upstream: String) -> String {
        let names = files.prefix(5).map { "\u{201C}\(Comparison.shownPath($0))\u{201D}" }.joined(separator: ", ") + (files.count > 5 ? " and \(files.count - 5) more" : "")
        return "The same parts of \(names) were changed here and on \(upstream). Nothing was merged, and your files are as they were. Pull in a terminal to resolve it."
    }

    /// Merges what was fetched. The main thread waits for it, so nobody can
    /// type into a note between saving it and showing it merged: the next
    /// save would undo what came in.
    ///
    /// But not for good: something git starts may never end. Then it goes on
    /// by itself, as stopping it could leave a file half written, and a note
    /// that's typed in until it's done asks which of the two to keep.
    private func merge(_ repository: GitRepository, then next: @escaping @MainActor (Result<GitRepository.MergeOutcome, Error>) -> Void) {
        // Also what was typed since that was done before.
        guard !workspace.unsavedDocuments.contains(where: { committer.folder.relativePath(of: $0.url) != nil }) else {
            return next(.failure(GitRepository.Failure(command: "merge", output: "A note in this folder has changes that aren\u{2019}t saved.")))
        }
        let outcome = OSAllocatedUnfairLock<Result<GitRepository.MergeOutcome, Error>?>(uncheckedState: nil)
        let merged = DispatchSemaphore(value: 0)
        var isFinished = false
        let finish = { @MainActor in
            guard !isFinished, let result = outcome.withLockUnchecked({ $0 }) else { return }
            isFinished = true
            if case .success(.merged) = result {
                self.workspace.reloadDocuments()
                self.workspace.rescan()
            }
            next(result)
        }
        committer.whenIdle {
            let result = Result { try repository.mergeUpstream() }
            outcome.withLockUnchecked { $0 = result }
            merged.signal()
            DispatchQueue.main.async { finish() }
        }
        if merged.wait(timeout: .now() + Self.patience) == .success { finish() }
    }

    private static let patience: TimeInterval = 30

    // MARK: By itself

    private static let interval: TimeInterval = 5 * 60
    /// After a commit, in case another follows.
    private static let delay: TimeInterval = 30
    private var regularTimer: Timer?
    private var soonTimer: Timer?
    private var lastRun = Date.distantPast

    /// Tests leave the real settings alone.
    private var isAutomaticInTest: Bool?
    private var settingsKey: String { "autoSync:" + committer.folder.url.path }

    var isAutomatic: Bool {
        get { isAutomaticInTest ?? UserDefaults.standard.bool(forKey: settingsKey) }
        set {
            if ProcessInfo.processInfo.environment["YOMI_SNAPSHOT"] != nil { isAutomaticInTest = newValue }
            else { UserDefaults.standard.set(newValue, forKey: settingsKey) }
            scheduleRegularly()
            if newValue { run(.sync) } else { soonTimer?.invalidate() }
            committer.changed()
        }
    }

    private func scheduleRegularly() {
        regularTimer?.invalidate()
        regularTimer = nil
        guard isAutomatic else { return }
        regularTimer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.run(.sync) }
        }
    }

    /// There's something new to push.
    func committed() {
        guard isAutomatic, activity == nil else { return }
        soonTimer?.invalidate()
        soonTimer = Timer.scheduledTimer(withTimeInterval: Self.delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.run(.sync) }
        }
    }

    /// Something may have come in since.
    @objc private func becameActive() {
        if isAutomatic, Date().timeIntervalSince(lastRun) > 60 { run(.sync) }
    }
}
