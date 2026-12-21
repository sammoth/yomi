import AppKit
import YomiCore

/// The main pane: shows the open file with the controller for its kind.
/// Controllers are created once and reused, so the markdown editor keeps
/// its per-note undo and scroll state across switches.
@MainActor
final class ContentViewController: NSViewController {
    private let workspace: Workspace
    private(set) var current: NoteContentController?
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
        case .markdown:
            markdown.load(url)
            next = markdown
        case .plainText:
            plainText.load(url)
            next = plainText
        case .richText:
            richText.load(url)
            next = richText
        case .html:
            web.load(url)
            next = web
        case .image where ImageController.canShow(url):
            image.load(url)
            next = image
        case .pdf:
            pdf.load(url)
            next = pdf
        default:
            quickLook.load(url)
            next = quickLook
        }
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

    private func show(_ controller: NoteContentController?) {
        guard controller !== current else { return }
        if let current {
            current.view.removeFromSuperview()
            current.removeFromParent()
        }
        current = controller
        emptyLabel.isHidden = controller != nil
        if let controller {
            addChild(controller)
            pin(controller.view, to: view)
        }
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
