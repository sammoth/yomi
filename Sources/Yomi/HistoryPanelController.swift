import AppKit
import YomiCore

/// In the panel at the window's right: the git history of the active tab's note,
/// or of the whole notes folder it's in, by day.
@MainActor
final class HistoryPanelController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
    enum Scope: Int { case note, folder }

    /// A line of the panel. The same one has the same `id` after reading the
    /// history again, so it stays selected and open.
    final class Row: NSObject {
        enum Kind {
            case day
            /// What isn't committed yet.
            case uncommitted([GitRepository.Change])
            case entry(HistoryEntry)
            /// One of the commits of an entry.
            case commit(GitRepository.Commit)
            /// One of the files a commit changed, or an uncommitted one.
            case file(GitRepository.Change, commit: GitRepository.Commit?)
        }

        let id: String
        let kind: Kind
        let title: String
        let detail: String
        let children: [Row]
        /// It put back an earlier version.
        var isRestored: Bool { if case .entry(let entry) = kind { entry.commits[0].restored != nil } else { false } }

        init(id: String, kind: Kind, title: String, detail: String = "", children: [Row] = []) {
            self.id = id
            self.kind = kind
            self.title = title
            self.detail = detail
            self.children = children
        }

        override func isEqual(_ object: Any?) -> Bool { (object as? Row)?.id == id }
        override var hash: Int { id.hashValue }

        var isDay: Bool { if case .day = kind { true } else { false } }
        /// Whether drawing it again would make a difference.
        func looksLike(_ other: Row) -> Bool {
            id == other.id && title == other.title && detail == other.detail && children.elementsEqual(other.children) { $0.looksLike($1) }
        }
    }

    private let workspace: Workspace
    private let git: GitCommitters
    /// The active tab's note, or the one its difference is from.
    private var note: URL?
    /// The notes folder of the active tab's difference.
    private var folder: URL?
    /// The active tab's difference, if that's what it shows.
    private weak var diff: DiffController?
    private var comparison: Comparison?
    /// The line to select once the history is read, or none.
    private var rowToSelect: String??
    /// A line was picked, or ⌘- or middle-clicked, for a new tab.
    var onOpen: ((Comparison, _ inNewTab: Bool) -> Void)?
    private var isReloading = false
    var onSync: ((AutoCommitter, GitSync.Action) -> Void)?
    private let remoteLabel = NSTextField(labelWithString: "")
    private let pullButton = NSButton(title: "Pull", target: nil, action: nil)
    private let pushButton = NSButton(title: "Push", target: nil, action: nil)
    private let syncButton = NSButton(title: "Sync", target: nil, action: nil)
    private let automaticButton = NSButton(checkboxWithTitle: "Sync automatically", target: nil, action: nil)
    /// About the remote, at the foot. Hidden without a repository.
    private lazy var footer = NSStackView(views: [remoteLabel, buttons, automaticButton])
    private lazy var buttons = NSStackView(views: [pullButton, pushButton, syncButton])
    private var upstream: GitRepository.Upstream?

    private let scopeControl = NSSegmentedControl(labels: ["This Note", "Whole Folder"], trackingMode: .selectOne, target: nil, action: nil)
    private let nameLabel = NSTextField(labelWithString: "")
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let outlineView = PanelOutlineView()
    private(set) var rows: [Row] = []

    private(set) var scope = Scope.note
    /// The one chosen for notes. A difference has its own.
    private var noteScope = Scope.note
    private let queue = DispatchQueue(label: "yomi.history", qos: .userInitiated)
    private var generation = 0
    private var timer: Timer?
    private static let page = 200
    /// How many commits to read; more when scrolled to the end.
    private var limit = HistoryPanelController.page
    private var hasMore = false
    /// What the rows are for.
    private var shownSource: Source?
    private var shownRepository: GitRepository?

    private struct Source: Equatable {
        let folder: URL
        /// From the notes folder; nil for all of it.
        let path: String?
    }

    init(workspace: Workspace, git: GitCommitters) {
        self.workspace = workspace
        self.git = git
        super.init(nibName: nil, bundle: nil)
        for (name, object) in [(Workspace.didChange, workspace as AnyObject?), (AutoCommitter.didChange, nil), (NSApplication.didBecomeActiveNotification, nil)] {
            NotificationCenter.default.addObserver(self, selector: #selector(somethingChanged), name: name, object: object)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = ThemedBackgroundView()
        scopeControl.target = self
        scopeControl.action = #selector(scopeChosen)
        scopeControl.selectedSegment = scope.rawValue
        scopeControl.segmentDistribution = .fillEqually
        nameLabel.font = .systemFont(ofSize: 11)
        nameLabel.textColor = .secondaryLabelColor
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.alignment = .center
        messageLabel.isSelectable = false
        messageLabel.isHidden = true

        outlineView.setUpForPanel()
        outlineView.indentationPerLevel = 12
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.action = #selector(rowClicked)
        outlineView.onCommandClick = { [weak self] in self?.openInNewTab($0) }
        outlineView.middleClick.action = outlineView.onCommandClick
        let scroll = outlineView.inScrollView()
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)

        remoteLabel.font = .systemFont(ofSize: 11)
        remoteLabel.textColor = .secondaryLabelColor
        remoteLabel.lineBreakMode = .byTruncatingTail
        remoteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for (button, action, help) in [(pullButton, #selector(pull), "Get the commits on the remote"), (pushButton, #selector(push), "Send your commits to the remote"),
                                       (syncButton, #selector(syncBoth), "Pull, then push"), (automaticButton, #selector(automaticChosen), "After commits, every 5 minutes, and when you come back to Yomi")] {
            button.controlSize = .small
            button.font = .systemFont(ofSize: 11)
            button.target = self
            button.action = action
            button.toolTip = help
        }
        buttons.distribution = .fillEqually
        buttons.spacing = 6
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 7
        footer.isHidden = true
        for view in [scopeControl, nameLabel, scroll, messageLabel, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scopeControl.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            scopeControl.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            scopeControl.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            nameLabel.topAnchor.constraint(equalTo: scopeControl.bottomAnchor, constant: 8),
            nameLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -8),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
            buttons.widthAnchor.constraint(equalTo: footer.widthAnchor),
            messageLabel.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 40),
            messageLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            messageLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
        ])
        view = root
    }

    // MARK: What to show

    /// Only while it's on screen is the history read.
    var isShown = false {
        didSet { if isShown, !oldValue { reload() } }
    }

    /// For a tab with a note, or nothing.
    func show(_ note: URL?) {
        guard note?.path != self.note?.path || comparison != nil else { return }
        (self.note, folder, diff, comparison) = (note, nil, nil, nil)
        set(noteScope)
        rowToSelect = .some(nil)
        reload()
    }

    /// For a tab with a difference: the history it was picked in, and its line
    /// there. What the user chooses after that stays until another tab is active.
    func show(_ comparison: Comparison, in diff: DiffController) {
        guard diff !== self.diff || comparison != self.comparison else { return }
        let origin = comparison.origin
        (note, folder, self.diff, self.comparison) = (origin.note, comparison.repository.notesRoot, diff, comparison)
        set(origin.note == nil ? .folder : .note)
        rowToSelect = .some(origin.row)
        // It was picked just now.
        if shownSource == source(in: comparison.repository.notesRoot), selectedRow?.id == origin.row { rowToSelect = nil; return }
        reload(depth: origin.depth)
    }

    func show(_ scope: Scope) {
        if comparison == nil { noteScope = scope }
        guard scope != self.scope else { return }
        set(scope)
        reload()
    }

    private func set(_ scope: Scope) {
        self.scope = scope
        scopeControl.selectedSegment = scope.rawValue
    }

    private var selectedRow: Row? { outlineView.item(atRow: outlineView.selectedRow) as? Row }

    /// What to show the history of; nil without a note.
    private func source(in folder: URL) -> Source? {
        guard scope == .note else { return Source(folder: folder, path: nil) }
        guard let note, let relative = git.committer(for: note)?.folder.relativePath(of: note) else { return nil }
        // A rich text note's package is a folder, with its text in this.
        return Source(folder: folder, path: NotesFolder.exists(note) || note.pathExtension.lowercased() == "rtfd" ? relative + "/TXT.rtf" : relative)
    }

    @objc private func scopeChosen() { show(Scope(rawValue: scopeControl.selectedSegment) ?? .note) }

    /// Once for many changes together.
    @objc private func somethingChanged() {
        guard isShown else { return }
        updateFooter()
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    @objc private func scrolled() {
        guard hasMore, outlineView.numberOfRows > 0,
              outlineView.rows(in: outlineView.visibleRect).upperBound >= outlineView.numberOfRows - 5 else { return }
        hasMore = false
        limit += Self.page
        reload()
    }

    /// Reads the history again, in the background.
    private func reload(depth: Int = 0) {
        timer?.invalidate()
        timer = nil
        guard isShown else { return }
        _ = view
        generation += 1
        let committer = (note ?? self.folder).flatMap(git.committer(for:)) ?? git.all.first
        shownCommitter = committer
        updateFooter()
        guard let committer else { return show([], for: nil, name: "", message: "No notes folder is open.") }
        let folder = committer.folder
        guard let repository = committer.repository else {
            return show([], for: nil, name: folder.name,
                        message: folder.isMissing ? "This folder isn\u{2019}t available now." : "\u{201C}\(folder.name)\u{201D} isn\u{2019}t a git repository.")
        }
        guard let source = source(in: folder.url) else { return show([], for: nil, name: "", message: "No note selected.") }
        let path = source.path
        let name = scope == .note ? note?.lastPathComponent ?? "" : folder.name
        shownRepository = repository
        if source != shownSource { limit = Self.page }
        limit = max(limit, depth)
        let (generation, limit) = (generation, limit)
        queue.async { [weak self] in
            let result = Result {
                let changes = try repository.uncommittedChanges().filter { path == nil || $0.path == path }
                return (changes, try repository.history(of: path, limit: limit), try repository.upstream())
            }
            DispatchQueue.main.async {
                guard let self, self.generation == generation else { return }
                switch result {
                case .success(let (changes, commits, upstream)):
                    self.upstream = upstream
                    self.updateFooter()
                    self.hasMore = commits.count == limit
                    let rows = Self.rows(changes, commits, isOneFile: path != nil)
                    self.show(rows, for: source, name: name, message: rows.isEmpty ? "Nothing has been committed yet." : nil)
                case .failure(let error):
                    self.hasMore = false
                    self.show([], for: nil, name: name, message: "\(error)")
                }
            }
        }
    }

    // MARK: The remote

    private weak var shownCommitter: AutoCommitter?

    private func updateFooter() {
        let sync = shownCommitter?.sync
        footer.isHidden = shownCommitter?.isRepository != true
        let isIdle = sync?.activity == nil
        if let activity = sync?.activity { remoteLabel.stringValue = activity }
        else if let upstream {
            let counts = [upstream.ahead > 0 ? "\(upstream.ahead) to push" : nil, upstream.behind > 0 ? "\(upstream.behind) to pull" : nil].compactMap { $0 }
            remoteLabel.stringValue = "\(upstream.name):  " + (counts.isEmpty ? "nothing to push" : counts.joined(separator: ", "))
        } else { remoteLabel.stringValue = "Not connected to a remote branch" }
        remoteLabel.textColor = sync?.problem != nil && isIdle ? .systemOrange : .secondaryLabelColor
        if let problem = sync?.problem, isIdle { remoteLabel.stringValue = "Sync failed"; remoteLabel.toolTip = problem } else { remoteLabel.toolTip = nil }
        for button in [pullButton, pushButton, syncButton] { button.isEnabled = isIdle && upstream != nil }
        automaticButton.isEnabled = upstream != nil
        automaticButton.state = sync?.isAutomatic == true ? .on : .off
    }

    /// What it says about the remote (tests).
    var remoteText: String { footer.isHidden ? "" : remoteLabel.stringValue }

    @objc private func pull() { shownCommitter.map { onSync?($0, .pull) } }
    @objc private func push() { shownCommitter.map { onSync?($0, .push) } }
    @objc private func syncBoth() { shownCommitter.map { onSync?($0, .sync) } }
    @objc private func automaticChosen() { shownCommitter?.sync.isAutomatic = automaticButton.state == .on }

    private func show(_ new: [Row], for source: Source?, name: String, message: String?) {
        nameLabel.stringValue = name
        messageLabel.stringValue = message ?? ""
        // Even empty it's over the first rows, and would take their clicks.
        messageLabel.isHidden = message == nil
        let isSame = source != nil && source == shownSource
        shownSource = source
        let isAsBefore = isSame && new.elementsEqual(rows, by: { $0.looksLike($1) })
        defer { if source != nil, let row = rowToSelect { rowToSelect = nil; select(row) } }
        if isAsBefore { return }
        let open = isSame ? Set(rows.filter(outlineView.isItemExpanded).map(\.id)) : []
        let selected = isSame ? (outlineView.item(atRow: outlineView.selectedRow) as? Row)?.id : nil
        let top = outlineView.enclosingScrollView?.contentView.bounds.origin ?? .zero
        rows = new
        isReloading = true
        defer { isReloading = false }
        outlineView.reloadData()
        for row in rows where open.contains(row.id) { outlineView.expandItem(row) }
        if let row = (0..<outlineView.numberOfRows).first(where: { (outlineView.item(atRow: $0) as? Row)?.id == selected }) {
            outlineView.selectRowIndexes([row], byExtendingSelection: false)
        } else {
            outlineView.deselectAll(nil)
        }
        outlineView.scroll(isSame ? top : .zero)
    }

    /// Without opening it.
    private func select(_ id: String?) {
        isReloading = true
        defer { isReloading = false }
        if let id, let parent = rows.first(where: { $0.children.contains { $0.id == id } }) { outlineView.expandItem(parent) }
        guard let id, let row = (0..<outlineView.numberOfRows).first(where: { (outlineView.item(atRow: $0) as? Row)?.id == id }) else {
            return outlineView.deselectAll(nil)
        }
        outlineView.selectRowIndexes([row], byExtendingSelection: false)
        outlineView.scrollRowToVisible(row)
    }

    // MARK: Rows

    private static func rows(_ changes: [GitRepository.Change], _ commits: [GitRepository.Commit], isOneFile: Bool) -> [Row] {
        var rows: [Row] = []
        if !changes.isEmpty {
            let files = isOneFile ? [] : changes.map { Row(id: "file \($0.path)", kind: .file($0, commit: nil), title: title(of: $0)) }
            rows.append(Row(id: "uncommitted", kind: .uncommitted(changes), title: "Not committed yet",
                            detail: isOneFile ? title(of: changes[0], isOneFile: true) : count(changes.count, "file"), children: files))
        }
        var day: Date?
        for entry in HistoryEntry.grouped(commits) {
            let start = Calendar.current.startOfDay(for: entry.date)
            if start != day {
                day = start
                rows.append(Row(id: "day \(start.timeIntervalSince1970)", kind: .day, title: format(day: start)))
            }
            let (newest, oldest) = (entry.commits[0], entry.commits.last!)
            var detail = time(newest)
            var children: [Row] = []
            if entry.commits.count > 1 {
                let isOneMinute = time(newest) == time(oldest)
                detail = (isOneMinute ? "" : time(oldest) + " – ") + "\(time(newest))  ·  \(count(entry.commits.count, "commit"))"
                children = entry.commits.map { Row(id: "commit \($0.id)", kind: .commit($0), title: $0.date.formatted(date: .omitted, time: .standard)) }
            } else if newest.changes.count > 1 {
                detail += "  ·  " + count(newest.changes.count, "file")
                children = newest.changes.map { Row(id: "file \(newest.id) \($0.path)", kind: .file($0, commit: newest), title: title(of: $0)) }
            }
            if let version = newest.restored {
                let when = format(version: version.date)
                let name = newest.changes.first.map { Comparison.shownPath($0.path) } ?? ""
                rows.append(Row(id: "entry \(oldest.id)", kind: .entry(entry), title: isOneFile ? "Restored to \(when)" : "Restored \(name)",
                                detail: [time(newest), isOneFile ? nil : when, version.shortCommit].compactMap { $0 }.joined(separator: "  ·  "), children: children))
                continue
            }
            let title = isOneFile ? newest.changes.first.map { title(of: $0, isOneFile: true) } ?? newest.subject : newest.subject
            // By its oldest commit: newer ones may still join it.
            rows.append(Row(id: "entry \(oldest.id)", kind: .entry(entry), title: title, detail: detail, children: children))
        }
        return rows
    }

    private static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
    private static func time(_ commit: GitRepository.Commit) -> String { commit.date.formatted(date: .omitted, time: .shortened) }

    private static func title(of change: GitRepository.Change, isOneFile: Bool = false) -> String {
        let (verb, suffix): (String, String) = switch change.kind {
        case .added: ("Added", "")
        case .modified: ("Edited", "")
        case .deleted: ("Deleted", "")
        case .renamed(let from): ("Renamed", " from \(from)")
        }
        return isOneFile ? verb + suffix : "\(verb) \(change.path)\(suffix)"
    }

    private static func format(version date: Date) -> String {
        let isThisYear = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
        let day = date.formatted(isThisYear ? .dateTime.day().month(.abbreviated) : .dateTime.day().month(.abbreviated).year())
        return "\(day) at \(date.formatted(date: .omitted, time: .shortened))"
    }

    private static func format(day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Today" }
        if Calendar.current.isDateInYesterday(day) { return "Yesterday" }
        let isThisYear = Calendar.current.isDate(day, equalTo: .now, toGranularity: .year)
        return day.formatted(isThisYear ? .dateTime.weekday(.wide).day().month(.wide) : .dateTime.day().month(.wide).year())
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { ((item as? Row)?.children ?? rows).count }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { ((item as? Row)?.children ?? rows)[index] }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? Row)?.children.isEmpty == false }
    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { (item as? Row)?.isDay == false }
    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { FlatRowView() }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard let row = item as? Row else { return 24 }
        return row.isDay ? 30 : row.detail.isEmpty ? 24 : 40
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let row = item as? Row else { return nil }
        let title = NSTextField(labelWithString: row.title)
        title.font = row.isDay ? .systemFont(ofSize: 11, weight: .semibold) : .systemFont(ofSize: 12)
        title.textColor = row.isDay ? .secondaryLabelColor : Theme.text
        title.lineBreakMode = .byTruncatingMiddle
        if row.isRestored {
            title.font = .systemFont(ofSize: 12, weight: .semibold)
            let text = NSMutableAttributedString(attributedString: title.attributedStringValue)
            let icon = NSTextAttachment()
            icon.image = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold).applying(.init(paletteColors: [Theme.text])))
            text.insert(NSAttributedString(string: " "), at: 0)
            text.insert(NSAttributedString(attachment: icon), at: 0)
            title.attributedStringValue = text
        }
        var labels = [title]
        if !row.detail.isEmpty {
            let detail = NSTextField(labelWithString: row.detail)
            detail.font = .systemFont(ofSize: 11)
            detail.textColor = .tertiaryLabelColor
            detail.lineBreakMode = .byTruncatingTail
            labels.append(detail)
        }
        let stack = NSStackView(views: labels)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 1
        stack.translatesAutoresizingMaskIntoConstraints = false
        labels.forEach { $0.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        let cell = NSTableCellView()
        cell.addSubview(stack)
        cell.toolTip = row.title
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -10),
            row.isDay ? stack.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -4) : stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    // MARK: Opening

    /// The arrow keys open what they get to, and so do clicks, even on the
    /// line that's selected already.
    func outlineViewSelectionDidChange(_ notification: Notification) {
        if !isReloading, let row = outlineView.item(atRow: outlineView.selectedRow) as? Row { open(row) }
    }

    @objc private func rowClicked() {
        if let row = outlineView.item(atRow: outlineView.clickedRow) as? Row, !row.isDay { open(row) }
    }

    private func openInNewTab(_ index: Int) {
        guard let row = outlineView.item(atRow: index) as? Row, !row.isDay else { return }
        select(row.id)
        open(row, inNewTab: true)
    }

    private func open(_ row: Row, inNewTab: Bool = false) {
        guard let repository = shownRepository, let source = shownSource else { return }
        func files(_ changes: [GitRepository.Change], from old: String?, to new: String?) -> [Comparison.File] {
            changes.map { change in
                var oldPath = change.path
                if case .renamed(let from) = change.kind { oldPath = from }
                return .init(oldPath: oldPath, path: change.path, old: old, new: new, target: source.path ?? change.path)
            }
        }
        func when(_ commit: GitRepository.Commit) -> String {
            commit.date.formatted(date: .abbreviated, time: .shortened) + "  ·  " + commit.author
        }
        // As of the commit before.
        func files(_ commit: GitRepository.Commit) -> [Comparison.File] { files(commit.changes, from: commit.id + "^", to: commit.id) }
        // Not whatever is last later on: once they're committed, the changes
        // are still there to see.
        let last = rows.lazy.compactMap { row -> String? in if case .entry(let entry) = row.kind { entry.id } else { nil } }.first
        let title: String, detail: String, compared: [Comparison.File]
        var date: Date?
        switch row.kind {
        case .day: return
        case .uncommitted(let changes):
            (title, detail, compared) = ("Latest changes", "", files(changes, from: last, to: nil))
        case .entry(let entry):
            let (newest, oldest) = (entry.commits[0], entry.commits.last!)
            title = entry.commits.count > 1 ? "\(newest.subject) (\(entry.commits.count) commits)" : newest.subject
            detail = when(newest)
            date = newest.date
            compared = entry.commits.count > 1 ? files(newest.changes, from: oldest.id + "^", to: newest.id) : files(newest)
        case .commit(let commit): (title, detail, date, compared) = (commit.subject, when(commit), commit.date, files(commit))
        case .file(let change, let commit?): (title, detail, date, compared) = (commit.subject, when(commit), commit.date, files([change], from: commit.id + "^", to: commit.id))
        case .file(let change, nil): (title, detail, compared) = ("Latest changes", "", files([change], from: last, to: nil))
        }
        onOpen?(.init(repository: repository, title: title, detail: detail, date: date, files: compared,
                      origin: .init(note: source.path.map { source.folder.appendingPathComponent(Comparison.shownPath($0)) }, row: row.id, depth: limit)), inNewTab)
    }

    /// For tests.
    func pick(_ index: Int) { outlineView.selectRowIndexes([index], byExtendingSelection: false) }
    func expand(_ index: Int) { if rows.indices.contains(index) { outlineView.expandItem(rows[index]) } }
    var message: String { messageLabel.stringValue }
    var scopeText: String { "\(scope) \(nameLabel.stringValue)" }
    var selectedTitle: String { (outlineView.item(atRow: outlineView.selectedRow) as? Row).map { $0.title + " " + $0.detail } ?? "none" }
}

/// The list in the panel's history and backlinks.
final class PanelOutlineView: NSOutlineView {
    func setUpForPanel() {
        style = .plain
        backgroundColor = Theme.background
        headerView = nil
        intercellSpacing = .zero
        autoresizesOutlineColumn = false
        let column = NSTableColumn(identifier: .init("panel"))
        addTableColumn(column)
        outlineTableColumn = column
        columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    }

    func inScrollView() -> NSScrollView {
        let scroll = NSScrollView()
        scroll.documentView = self
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        return scroll
    }

    /// Return or Enter, if it does something.
    var onReturn: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if let onReturn, ["\r", "\u{3}"].contains(event.charactersIgnoringModifiers), selectedRow >= 0 { onReturn() } else { super.keyDown(with: event) }
    }

    /// ⌘-click on a row.
    var onCommandClick: ((Int) -> Void)?
    /// Does the same.
    var middleClick = RowMiddleClick()

    override func otherMouseDown(with event: NSEvent) {
        if !middleClick.down(event, in: self) { super.otherMouseDown(with: event) }
    }

    override func otherMouseUp(with event: NSEvent) {
        if !middleClick.up(event, in: self) { super.otherMouseUp(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        let row = row(at: convert(event.locationInWindow, from: nil))
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, row >= 0 {
            onCommandClick?(row)
        } else {
            super.mouseDown(with: event)
        }
    }
}
