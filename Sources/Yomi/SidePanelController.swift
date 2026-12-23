import AppKit
import YomiCore

/// The panel at the window's right: the git history or the backlinks of what
/// the active tab shows.
@MainActor
final class SidePanelController: NSViewController {
    enum Mode: Int { case history, backlinks }

    let history: HistoryPanelController
    let backlinks: BacklinksController
    private(set) var mode = Mode.history
    var onModeChange: (() -> Void)?
    private let modeControl = NSSegmentedControl(labels: ["History", "Backlinks"], trackingMode: .selectOne, target: nil, action: nil)

    init(workspace: Workspace, git: GitCommitters) {
        history = HistoryPanelController(workspace: workspace, git: git)
        backlinks = BacklinksController(workspace: workspace)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = ThemedBackgroundView()
        modeControl.target = self
        modeControl.action = #selector(modeChosen)
        modeControl.segmentDistribution = .fillEqually
        modeControl.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(modeControl)
        NSLayoutConstraint.activate([
            modeControl.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 6),
            modeControl.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            modeControl.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
        ])
        for child in [history, backlinks] {
            addChild(child)
            child.view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child.view)
            NSLayoutConstraint.activate([
                child.view.topAnchor.constraint(equalTo: modeControl.bottomAnchor),
                child.view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                child.view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                child.view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            ])
        }
        view = root
        update()
    }

    var isShown = false { didSet { if isShown != oldValue { update() } } }

    func show(_ mode: Mode) {
        guard mode != self.mode else { return }
        self.mode = mode
        update()
        onModeChange?()
    }

    private func update() {
        _ = view
        modeControl.selectedSegment = mode.rawValue
        history.view.isHidden = mode != .history
        backlinks.view.isHidden = mode != .backlinks
        history.isShown = isShown && mode == .history
        backlinks.isShown = isShown && mode == .backlinks
    }

    @objc private func modeChosen() { show(Mode(rawValue: modeControl.selectedSegment) ?? .history) }
}
