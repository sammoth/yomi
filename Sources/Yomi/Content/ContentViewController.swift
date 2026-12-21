import AppKit
import YomiCore

/// The main pane: shows the open file with the controller for its kind.
/// Controllers are created once and reused, so the markdown editor keeps
/// its per-note undo and scroll state across switches.
///
/// Every view sits below the title bar (inside the safe area), so nothing
/// scrolls under it and the bar stays plain.
///
/// Switching is atomic on screen: every controller's view stays in the
/// window (hidden when not shown), a file loads into its view while that
/// view is hidden, and the pane swaps views only once it's ready. Until
/// then the previous file stays visible.
@MainActor
final class ContentViewController: NSViewController {
    private let workspace: Workspace
    /// The controller for the open file. Changes as soon as a file opens,
    /// so saving, titles and search act on the new file straight away.
    private(set) var current: NoteContentController?
    /// The controller on screen; catches up with `current` when it's ready.
    private var displayed: NoteContentController?
    /// Ignores ready calls from loads that were superseded.
    private var displayGeneration = 0
    /// Give the current editor keyboard focus once it's on screen.
    private var focusWhenDisplayed = false

    /// Focuses the current editor now if it's on screen, else when it is
    /// (a hidden view can't take focus). Opening anything else cancels it.
    func focusCurrentEditor() {
        if let current, current === displayed {
            current.focusEditor()
        } else {
            focusWhenDisplayed = true
        }
    }
    var onOpenNote: ((URL) -> Void)?

    private lazy var markdown: MarkdownEditorController = {
        let controller = MarkdownEditorController(workspace: workspace)
        controller.model.onOpenLink = { [weak self] link in self?.openLink(link) }
        return controller
    }()
    private lazy var plainText = PlainTextController(workspace: workspace)
    private lazy var richText = RichTextController()
    private lazy var web: WebController = {
        let controller = WebController(workspace: workspace)
        controller.onOpenFile = { [weak self] url in self?.onOpenNote?(url) }
        return controller
    }()
    private(set) lazy var image = ImageController()
    private lazy var pdf = PDFController()
    private lazy var quickLook = QuickLookController()
    private(set) lazy var results = SearchResultsController()
    /// The file that was open before the search results replaced it.
    private(set) var fileBeforeResults: URL?

    private let emptyLabel: NSTextField = {
        let label = NSTextField(labelWithString: "No note selected")
        label.font = .systemFont(ofSize: 15)
        label.textColor = .tertiaryLabelColor
        label.alignment = .center
        return label
    }()

    init(workspace: Workspace) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(workspaceDidChange),
                                               name: Workspace.didChange, object: workspace)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView()
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: root.centerYAnchor),
        ])
        view = root
    }

    var markdownModel: MarkdownEditorModel { markdown.model }

    func open(_ url: URL) {
        // Already showing it (Neovim showing the same file doesn't count).
        if !isShowingNeovim, current?.fileURL?.standardizedFileURL.path == url.standardizedFileURL.path { return }
        current?.flush()

        let next: NoteContentController
        switch NoteKind(url: url) {
        case .markdown: next = markdown
        case .plainText: next = plainText
        case .richText: next = richText
        case .html: next = web
        case .image where ImageController.canShow(url): next = image
        case .pdf: next = pdf
        default: next = quickLook
        }
        // In the pane and laid out at full size before loading, so loading
        // and any jump to a search match happen at the real geometry while
        // the view is still hidden.
        attach(next)
        next.load(url)
        show(next)
    }

    var isShowingResults: Bool { current === results }
    var isShowingNeovim: Bool { current is NeovimController }

    func showNeovim(_ controller: NeovimController) {
        current?.flush()
        show(controller)
    }

    func showResults(hits: [NoteSearch.Hit], terms: [String]) {
        if !isShowingResults {
            current?.flush()
            fileBeforeResults = current?.fileURL
        }
        results.show(hits: hits, terms: terms, snapshot: workspace.snapshot)
        show(results)
    }

    func close() {
        current?.flush()
        show(nil)
    }

    func flush() { current?.flush() }

    /// Makes `controller` current, then puts it on screen once its file
    /// has loaded. A controller already on screen updates in place.
    private func show(_ controller: NoteContentController?) {
        current = controller
        focusWhenDisplayed = false
        displayGeneration += 1
        let generation = displayGeneration
        guard let controller else {
            display(nil)
            return
        }
        attach(controller)
        if controller === displayed { return }
        controller.whenReady { [weak self] in
            guard let self, generation == self.displayGeneration else { return }
            self.display(controller)
        }
    }

    /// Adds a controller's view to the pane, hidden, the first time it's used.
    private func attach(_ controller: NoteContentController) {
        guard controller.parent !== self else { return }
        addChild(controller)
        controller.view.isHidden = true
        let child = controller.view
        child.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            child.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            child.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        view.layoutSubtreeIfNeeded()
    }

    private func display(_ controller: NoteContentController?) {
        if ProcessInfo.processInfo.environment["YOMI_DEBUG"] != nil {
            NSLog("Yomi: display \(controller.map { String(describing: type(of: $0)) } ?? "nothing") \(controller?.fileURL?.lastPathComponent ?? "")")
        }
        if let outgoing = displayed, outgoing !== controller {
            // Hidden views keep keyboard focus (removing them used to end
            // it), so typing would go to a note that's no longer visible.
            if let window = view.window, let responder = window.firstResponder as? NSView,
               responder.isDescendant(of: outgoing.view) {
                window.makeFirstResponder(nil)
            }
            outgoing.view.isHidden = true
            outgoing.visibilityChanged(false)
        }
        let appearing = displayed !== controller
        displayed = controller
        controller?.view.isHidden = false
        if ProcessInfo.processInfo.environment["YOMI_DEBUG"] != nil, let controller {
            func views(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(views) }
            if let scroll = views(controller.view).compactMap({ $0 as? NSScrollView }).first {
                let gap = (view.window?.contentView?.bounds.height ?? 0) - scroll.convert(scroll.bounds, to: nil).maxY
                NSLog("Yomi: shown with inset.top=\(scroll.contentInsets.top) origin.y=\(scroll.contentView.bounds.origin.y) gapBelowWindowTop=\(gap)")
            }
        }
        if appearing { controller?.visibilityChanged(true) }
        if focusWhenDisplayed, let controller, controller === current {
            focusWhenDisplayed = false
            controller.focusEditor()
        }
        emptyLabel.isHidden = controller != nil
    }

    @objc private func workspaceDidChange() {
        markdown.model.workspaceDidChange()
        // Neovim watches its own buffers.
        if isShowingNeovim { return }
        guard let current, let url = current.fileURL else { return }
        if FileManager.default.fileExists(atPath: url.path) {
            current.fileMayHaveChanged()
        } else {
            show(nil)
        }
    }

    /// A wiki-link id is a path relative to the root.
    private func openLink(_ link: String) {
        guard let root = workspace.root else { return }
        let url = root.appendingPathComponent(link)
        if FileManager.default.fileExists(atPath: url.path) {
            onOpenNote?(url)
        } else if let target = URL(string: link), target.scheme != nil {
            NSWorkspace.shared.open(target)
        }
    }
}
