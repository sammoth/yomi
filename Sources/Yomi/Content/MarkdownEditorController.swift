import AppKit
import SwiftUI
import MarkdownEngine
import MarkdownEngineCodeBlocks
import MarkdownEngineLatex
import YomiCore

/// State behind the one engine editor. The editor view lives for the whole
/// window; switching notes changes `documentId` and `text`, and the engine
/// keeps undo history and scroll position per document.
@MainActor
final class MarkdownEditorModel: ObservableObject {
    @Published var text: String = "" {
        didSet { if text != oldValue, text != savedText { autosaver.schedule() } }
    }
    @Published private(set) var documentId: String = ""
    @Published private(set) var configuration: MarkdownEditorConfiguration = .default
    @Published var rawSource = false { didSet { rebuildConfiguration() } }
    @Published var fontSize: CGFloat = EdmundTypography.fontSize { didSet { rebuildConfiguration() } }

    private(set) var url: URL?
    private(set) var savedText: String = ""
    var onOpenLink: ((String) -> Void)?

    private let workspace: Workspace
    private lazy var autosaver = Autosaver { [weak self] in self?.save() }
    private var servicesVersion = 0
    private let highlighter = HighlightJSBridge()
    private let latex = SwiftMathBridge()

    init(workspace: Workspace) {
        self.workspace = workspace
    }

    var isDirty: Bool { text != savedText }

    func load(_ url: URL) {
        autosaver.flush()
        let contents = readText(url) ?? ""
        self.url = url
        rebuildConfiguration()
        savedText = contents
        documentId = url.path
        text = contents
    }

    func save() {
        autosaver.cancel()
        guard let url, isDirty else { return }
        do {
            try workspace.write(text, to: url)
            savedText = text
        } catch {
            NSLog("Yomi: saving \(url.path) failed: \(error)")
        }
    }

    func flush() { autosaver.flush() }

    /// Reload from disk when there are no unsaved edits. Disk content equal
    /// to the editor (our own save) is a no-op.
    func fileMayHaveChanged() {
        guard let url, let disk = readText(url) else { return }
        if disk == text { savedText = disk; return }
        guard !isDirty else { return }
        savedText = disk
        text = disk
    }

    /// Link and image lookups depend on which files exist. Rebuild them only
    /// when that set changes, since a new fingerprint restyles the document.
    func workspaceDidChange() {
        let version = Self.servicesVersion(workspace.snapshot)
        if version != servicesVersion { rebuildConfiguration() }
    }

    private static func servicesVersion(_ snapshot: FolderSnapshot?) -> Int {
        var hasher = Hasher()
        for entry in snapshot?.entries ?? [] where entry.kind == .markdown || entry.kind == .image {
            hasher.combine(entry.relativePath)
        }
        return hasher.finalize()
    }

    private func rebuildConfiguration() {
        let snapshot = workspace.snapshot
        servicesVersion = Self.servicesVersion(snapshot)
        let root = workspace.root ?? URL(fileURLWithPath: "/")
        let folder = url?.deletingLastPathComponent() ?? root

        var config = MarkdownEditorConfiguration.default
        config.services = MarkdownEditorServices(
            wikiLinks: WorkspaceWikiLinkResolver(snapshot: snapshot, noteFolder: relativeFolder(of: folder, in: root), version: servicesVersion),
            images: WorkspaceImageProvider(noteFolder: folder, root: root, snapshot: snapshot, version: servicesVersion),
            syntaxHighlighter: highlighter,
            latex: latex
        )
        config.extensions = [HighlightExtension(), StrikethroughExtension(), ContainerExtension()]
        config.directives = [FontDirective(), ColorDirective()]
        config.rawSourceMode = rawSource
        EdmundTypography.apply(to: &config, fontSize: fontSize)
        config.readingWidth = EdmundTypography.readingWidth()
        configuration = config
    }
}

private func relativeFolder(of folder: URL, in root: URL) -> String {
    let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
    let path = folder.standardizedFileURL.resolvingSymlinksInPath().path
    guard path.hasPrefix(rootPath) else { return "" }
    return path.dropFirst(rootPath.count).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
}

struct MarkdownEditorView: View {
    @ObservedObject var model: MarkdownEditorModel

    var body: some View {
        NativeTextViewWrapper(
            text: $model.text,
            configuration: model.configuration,
            fontName: EdmundTypography.fontName,
            fontSize: model.fontSize,
            documentId: model.documentId,
            onLinkClick: { link in model.onOpenLink?(link) }
        )
    }
}

@MainActor
final class MarkdownEditorController: NSViewController, NoteContentController {
    let model: MarkdownEditorModel

    init(workspace: Workspace) {
        model = MarkdownEditorModel(workspace: workspace)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSHostingView(rootView: MarkdownEditorView(model: model))
    }

    var fileURL: URL? { model.url }
    func load(_ url: URL) { model.load(url) }
    func flush() { model.flush() }
    func fileMayHaveChanged() { model.fileMayHaveChanged() }
}
