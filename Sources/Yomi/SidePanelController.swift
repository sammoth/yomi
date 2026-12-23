import AppKit
import YomiCore

/// The panel at the window's right: the git history or the backlinks of what
/// the active tab shows. The toolbar has the switch.
@MainActor
final class SidePanelController: NSViewController {
    enum Mode: Int { case history, backlinks }

    let history: HistoryPanelController
    let backlinks: BacklinksController
    private(set) var mode = Mode.history
    var onModeChange: (() -> Void)?

    init(workspace: Workspace, git: GitCommitters) {
        history = HistoryPanelController(workspace: workspace, git: git)
        backlinks = BacklinksController(workspace: workspace)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = ThemedBackgroundView()
        for child in [history, backlinks] {
            addChild(child)
            child.view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child.view)
            NSLayoutConstraint.activate([
                child.view.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: -2),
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
        history.view.isHidden = mode != .history
        backlinks.view.isHidden = mode != .backlinks
        history.isShown = isShown && mode == .history
        backlinks.isShown = isShown && mode == .backlinks
    }
}
