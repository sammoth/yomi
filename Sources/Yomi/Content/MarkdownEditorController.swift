import AppKit
import SwiftUI
import MarkdownEngine
import MarkdownEngineCodeBlocks
import MarkdownEngineLatex
import YomiCore

/// How markdown shows, in every tab: text size, and styled or as source.
@MainActor
final class MarkdownDisplay {
    static let shared = MarkdownDisplay()
    static let didChange = Notification.Name("YomiMarkdownDisplayDidChange")
    var rawSource = false { didSet { if rawSource != oldValue { changed() } } }
    var fontSize: CGFloat = EdmundTypography.fontSize { didSet { if fontSize != oldValue { changed() } } }
    private func changed() { NotificationCenter.default.post(name: Self.didChange, object: self) }
}

/// The engine hides the `|…` of `[[Name|…]]` and saves it from an attribute
/// on the name, or else by the link's position. In code it's not an attribute
/// (`[[ $a || $b ]]` in a shell script looks like a link too), and undo moves
/// text without the engine keeping count, so the end would be dropped from
/// the file. This knows the ends for every state the text has been in, and
/// an undo or redo always goes back to one of those.
@MainActor
final class HiddenLinkEnds {
    private var ends: [Int: [String?]] = [:]
    /// Most changes leave them as they are: then it's the same array again.
    private var last: [String?] = []

    func remember(_ text: String) {
        guard text.contains("[["), text.contains("|") else { return }
        let found = LinkEnds(in: text)
        guard found.ends.contains(where: { $0 != nil }) else { return }
        if ends.count > 20_000 { ends = [:] }
        if found.ends != last { last = found.ends }
        ends[found.key] = last
    }

    /// Puts the ends back as attributes, before the engine reads the text.
    func restore(in textView: NSTextView) {
        guard let storage = textView.textStorage, let ends = ends[LinkEnds.key(ofShown: textView.string)] else { return }
        let links = WikiLinkService.makeDisplayState(from: textView.string).metadata.keys.sorted { $0.location < $1.location }
        guard links.count == ends.count else { return }
        for (link, end) in zip(links, ends) {
            guard let end else { continue }
            // Between the brackets: `[[Name]]` or `![[Name]]`.
            let start = (storage.string as NSString).character(at: link.location) == 0x21 ? 3 : 2
            let name = NSRange(location: link.location + start, length: link.length - start - 2)
            if name.length > 0 { storage.addAttribute(.wikiLinkID, value: end, range: name) }
        }
    }
}

/// State behind one tab's engine editor. The editor view lives as long as
/// the tab; switching notes changes `documentId` and `text`, and the engine
/// keeps undo history and scroll position per document.
@MainActor
final class MarkdownEditorModel: ObservableObject, TextDocumentObserver {
    @Published var text: String = "" {
        didSet {
            guard !text.isExactly(oldValue) else { return }
            linkEnds.remember(text)
            if !isTakingDocumentText { document?.edit(text, from: self) }
        }
    }
    let linkEnds = HiddenLinkEnds()
    /// The note, shared with other tabs showing it.
    private(set) var document: TextDocument?
    @Published private(set) var isEditable = true
    private var isTakingDocumentText = false
    /// Runs the text's replacement when the note changed elsewhere (another
    /// tab, or on disk); the controller keeps the caret and scroll position.
    var onOutsideChange: ((_ replaceText: () -> Void) -> Void)?
    @Published private(set) var documentId: String = ""
    @Published private(set) var configuration: MarkdownEditorConfiguration = .default
    @Published private(set) var fontSize = MarkdownDisplay.shared.fontSize
    /// The body font, from Settings (serif or sans).
    @Published private(set) var fontName = Settings.fontStyle.fontName

    var url: URL? { document?.url }

    /// SwiftUI rebuilds the editor when its view moves to another pane; under
    /// this key the engine hands the old one back, with its caret and undo
    /// history. The engine never lets go of an editor it has kept, so a
    /// closed tab's key (and editor) goes to the next new tab.
    let editorKey = MarkdownEditorModel.freeKeys.popLast() ?? {
        MarkdownEditorModel.keyCount += 1
        return MarkdownEditorModel.keyCount
    }()
    private static var freeKeys: [Int] = []
    private static var keyCount = 0
    /// The line it's on is looked up if it isn't given.
    var onOpenLink: ((String, PanesController.Destination, _ line: Int?) -> Void)?
    /// Whether it goes to a file here.
    var opensLink: ((String) -> Bool)?
    /// Shows it near a point in the window.
    var onPreviewLink: ((String, NSPoint) -> LinkPreview?)?
    var onError: ((Error) -> Void)?

    private let workspace: Workspace
    private var servicesVersion = 0
    /// Kept clear each side of the text when the pane is narrower than the column.
    static let margin: CGFloat = 20
    private let highlighter = HighlightJSBridge()
    private let latex = SwiftMathBridge()

    init(workspace: Workspace) {
        self.workspace = workspace
        viewIdentity = identity()
        NotificationCenter.default.addObserver(self, selector: #selector(documentProblemDidChange), name: DocumentProblem.didChange, object: nil)
        // Before the view exists: the engine reads some settings only then.
        rebuildConfiguration()
    }

    func load(_ url: URL) {
        let next = workspace.textDocuments.document(for: url)
        if next !== document {
            letGoOfDocument()
            document = next
            diagrams.awaited.codes = []
            diagrams.awaited.files = [:]
            next.addObserver(self)
            documentProblemDidChange()
        }
        rebuildConfiguration()
        documentId = url.path
        takeDocumentText()
    }

    func close() {
        letGoOfDocument()
        document = nil
        // Once this tab's own editor is gone.
        let key = editorKey
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { Self.freeKeys.append(key) } }
    }

    private func letGoOfDocument() {
        guard let document else { return }
        document.removeObserver(self)
        // The engine may still have text for it: see `typed`.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { withExtendedLifetime(document) {} }
    }

    /// Text from the engine, for the note that was open when it was typed.
    func typed(_ new: String, in note: TextDocument?) {
        if note === document { text = new; return }
        note?.edit(new, from: nil)
        note?.flush()
    }

    @objc private func documentProblemDidChange() {
        let isEditable = document?.problem?.preventsEditing != true
        if isEditable != self.isEditable { self.isEditable = isEditable }
    }

    private func takeDocumentText() {
        guard let document, !document.text.isExactly(text) else { return }
        isTakingDocumentText = true
        text = document.text
        isTakingDocumentText = false
    }

    func textDocument(_ document: TextDocument, didChange change: TextChange) {
        if let onOutsideChange { onOutsideChange(takeDocumentText) } else { takeDocumentText() }
    }

    func flush() { document?.flush() }
    func fileMayHaveChanged() { document?.fileMayHaveChanged() }

    /// Has the engine style the note again, as only then does it fit images
    /// to the text's width.
    func fitImages() {
        imageFitting += 1
        rebuildConfiguration()
    }
    private var imageFitting = 0

    private let diagrams = NoteDiagrams(awaited: NoteDiagrams.Awaited())

    var hasDiagrams: Bool { !diagrams.awaited.files.isEmpty || !DiagramBlock.all(in: text).isEmpty }

    /// Whether any of these have to be shown now that they're drawn.
    func awaits(diagrams codes: Set<String>) -> Bool {
        defer { diagrams.awaited.codes.subtract(codes) }
        return !diagrams.awaited.codes.isDisjoint(with: codes)
    }

    /// Link and image lookups depend on which files exist. Rebuild them only
    /// when that set changes, since a new fingerprint restyles the document.
    func workspaceDidChange() {
        let version = workspace.filesVersion
        if version != servicesVersion { rebuildConfiguration() }
        if diagrams.noticeChangedFiles() { onDiagramFilesChange?() }
    }
    /// They're to be drawn again.
    var onDiagramFilesChange: (() -> Void)?

    /// The notes folder the note is in.
    private var root: URL? { url.flatMap { workspace.folder(of: $0)?.url } }

    /// To edit a diagram on the canvas: one in the note, counted from 0, or a
    /// file it embeds.
    var onEditDiagram: ((Int) -> Void)?
    /// In a new tab.
    var onOpenFile: ((URL) -> Void)?
    /// To look at a note's images over it, from one of them.
    var onViewImages: (([URL], Int) -> Void)?
    var onDoubleClickPicture: ((Int, NSEvent) -> Bool)?
    var onResizePicture: ((Int, CGFloat) -> Void)?
    var onPasteImage: (() -> String?)?
    var onContextMenu: ((NSMenu, NSEvent?) -> Void)?

    /// The file that the path or name of an image in the note stands for.
    func imageFile(for target: String) -> URL? { images?.file(for: target) }
    private var images: WorkspaceImageProvider?

    private var links: WorkspaceWikiLinkResolver {
        let root = root ?? URL(fileURLWithPath: "/")
        return WorkspaceWikiLinkResolver(links: workspace.links(from: root), noteFolder: relativeFolder(of: url?.deletingLastPathComponent() ?? root, in: root),
                                         note: url, version: servicesVersion)
    }

    /// The file a `[[link]]` in this note goes to, and where in it.
    func target(ofLink link: String) -> (url: URL, place: NotePlace?)? { links.target(of: link) }
    /// The file `[text](path)` in this note goes to.
    func target(ofDestination destination: String) -> URL? { links.target(ofDestination: destination) }

    // MARK: Dropped files

    /// Files dropped on the text go in on lines of their own.
    private(set) lazy var fileDrop = EditorFileDrop(
        action: { files, _ in files.contains(where: Self.isFolder) ? .refuse : .insert },
        markdown: { [weak self] files in self?.markdown(for: files) },
        handOff: { _ in })

    private static func isFolder(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return values?.isDirectory == true && values?.isPackage != true
    }

    /// Images show, other files are links. Files from outside the notes
    /// folder are copied into the note's attachments.
    func markdown(for files: [URL]) -> String? {
        guard let url else { return nil }
        return attaching { workspace in
            try files.map { file in
                let file = workspace.contains(file) ? file : try workspace.attach(file, to: url)
                return NoteKind(url: file) == .image ? MarkdownLink.image(file, from: url.deletingLastPathComponent()) : link(to: file)
            }.joined(separator: "\n")
        }
    }

    /// Tells the user if it fails.
    func attaching(_ markdown: (Workspace) throws -> String) -> String? {
        do { return try markdown(workspace) } catch {
            onError?(error)
            return nil
        }
    }

    func link(to file: URL) -> String {
        links.link(to: file)
    }

    private func rebuildConfiguration() {
        let snapshot = workspace.snapshot
        servicesVersion = workspace.filesVersion
        let root = root ?? URL(fileURLWithPath: "/")
        let folder = url?.deletingLastPathComponent() ?? root

        let images = WorkspaceImageProvider(noteFolder: folder, root: root, snapshot: snapshot, version: servicesVersion, fitting: imageFitting, diagrams: diagrams,
                                            scale: PictureSize.screenScale)
        self.images = images
        var config = MarkdownEditorConfiguration.default
        config.services = MarkdownEditorServices(
            wikiLinks: links,
            images: images,
            syntaxHighlighter: highlighter,
            latex: latex,
            codeBlocks: diagrams
        )
        config.extensions = [HighlightExtension(), StrikethroughExtension(), ContainerExtension()]
        config.directives = [FontDirective(), ColorDirective()]
        config.rawSourceMode = MarkdownDisplay.shared.rawSource
        EdmundTypography.apply(to: &config, fontSize: fontSize, fontName: Settings.fontStyle.fontName)
        config.theme.bodyText = Theme.text
        config.theme.strikethroughColor = Theme.text
        config.theme.mutedText = Theme.mutedText
        config.theme.disabledText = Theme.faintText
        config.theme.headingMarker = Theme.markerText
        // The engine's centred reading column (content such as wide tables
        // can still extend past it).
        config.readingWidth = Settings.columnWidth
        config.imageEmbed.extendsPastReadingColumn = true
        config.scrollers.makeScroller = { ThemedScroller() }
        config.textInsets.horizontal = Self.margin
        config.spellChecking.continuousSpellChecking = appliedSpelling.checkSpelling
        config.spellChecking.grammarChecking = appliedSpelling.checkGrammar
        config.spellChecking.automaticSpellingCorrection = appliedSpelling.correctSpelling
        configuration = config
    }

    /// The engine reads `readingWidth` and the spelling toggles only when
    /// it creates its view, so changing them rebuilds the editor (SwiftUI `.id`).
    @Published private(set) var viewIdentity = ""
    private var identityWork: DispatchWorkItem?

    /// The spelling toggles the live editor has. A toggle made in it is
    /// already there; one made in another view needs a rebuild.
    private var appliedSpelling = Settings.spelling
    private var spellingGeneration = 0

    private func identity() -> String {
        "column-\(Int(Settings.columnWidth))-spelling-\(spellingGeneration)"
    }

    /// The user flipped a toggle in the editor (context or Edit menu).
    func spellingChangedInEditor(_ policy: SpellCheckingPolicy) {
        var spelling = Settings.Spelling()
        spelling.checkSpelling = policy.continuousSpellChecking
        spelling.checkGrammar = policy.grammarChecking
        spelling.correctSpelling = policy.automaticSpellingCorrection
        appliedSpelling = spelling
        rebuildConfiguration()
        Settings.spelling = spelling
    }

    func displayChanged() {
        fontSize = MarkdownDisplay.shared.fontSize
        rebuildConfiguration()
    }

    /// Settings changed: new configuration now; a rebuild (if needed) once
    /// the slider has rested for a moment, not on every step.
    func settingsChanged() {
        fontName = Settings.fontStyle.fontName
        if Settings.spelling != appliedSpelling {
            appliedSpelling = Settings.spelling
            spellingGeneration += 1
        }
        rebuildConfiguration()
        identityWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let identity = self.identity()
            if identity != self.viewIdentity { self.viewIdentity = identity }
        }
        identityWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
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

    /// The engine passes on what was typed a moment later, when another note
    /// may be open: it's for the one that's open now.
    private var text: Binding<String> {
        Binding(get: { model.text }, set: { [weak document = model.document] in model.typed($0, in: document) })
    }

    var body: some View {
        NativeTextViewWrapper(
            text: text,
            configuration: model.configuration,
            fontName: model.fontName,
            fontSize: model.fontSize,
            documentId: model.documentId,
            parkingKey: "\(model.editorKey)-\(model.viewIdentity)",
            isEditable: model.isEditable,
            onPasteImage: { _ in model.onPasteImage?() },
            fileDrop: model.fileDrop,
            onLinkClick: { link in model.onOpenLink?(link, .currentTab, nil) },
            onBuildContextMenu: { menu, _ in
                let event = PathLinks.menuEvent
                Passage.addItems(to: menu)
                PathLinks.addItems(to: menu)
                model.onContextMenu?(menu, event ?? NSApp.currentEvent)
                return menu
            },
            onDoubleClickPicture: { index, event in model.onDoubleClickPicture?(index, event) ?? false },
            onResizePicture: { index, width in model.onResizePicture?(index, width) },
            onSpellCheckingPolicyChanged: { policy in model.spellingChangedInEditor(policy) }
        )
        .id(model.viewIdentity)
    }
}

@MainActor
final class MarkdownEditorController: NSViewController, NoteContentController {
    let model: MarkdownEditorModel
    var openDocument: (any OpenDocument)? { model.document }

    init(workspace: Workspace) {
        PathLinks.start()
        model = MarkdownEditorModel(workspace: workspace)
        super.init(nibName: nil, bundle: nil)
        model.onError = { [weak self] error in
            if let window = self?.view.window { NSAlert(error: error).beginSheetModal(for: window) }
        }
        model.onDiagramFilesChange = { [weak self] in self?.styleAgain() }
        model.onDoubleClickPicture = { [weak self] index, event in
            guard let self else { return false }
            return self.editDiagram(at: index) || self.viewImage(at: index, inNewTab: event.modifierFlags.contains(.command))
        }
        model.onResizePicture = { [weak self] index, width in self?.resizeImage(at: index, to: width) }
        model.onPasteImage = { [weak self] in self?.markdownForPastedImage() }
        model.onContextMenu = { [weak self] menu, event in
            self?.addDiagramItem(to: menu, for: event)
            self?.addImageItems(to: menu, for: event)
        }
        model.onOutsideChange = { [weak self] replaceText in self?.keepingPosition(replaceText) ?? replaceText() }
        NotificationCenter.default.addObserver(self, selector: #selector(displayChanged),
                                               name: MarkdownDisplay.didChange, object: nil)
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(undoneOrRedone(_:)), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(diagramsDrawn(_:)), name: DiagramDrawings.didDraw, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(diagramsOutdated), name: DiagramDrawings.willDrawAgain, object: nil)
        // From the start, not when the view loads: a change made before then
        // (spelling toggled in another view) must still reach the model.
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged),
                                               name: Settings.didChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSHostingView(rootView: MarkdownEditorView(model: model))
    }

    @objc private func settingsChanged() {
        model.settingsChanged()
    }

    @objc private func displayChanged() {
        model.displayChanged()
    }

    /// The engine doesn't report the text an undo or redo leaves (it would
    /// next be saved after more typing). Have it look again.
    @objc private func undoneOrRedone(_ notification: Notification) {
        guard isViewLoaded, let textView = SearchHighlight.findTextView(in: view),
              textView.undoManager === notification.object as? UndoManager else { return }
        DispatchQueue.main.async { [weak self] in
            self?.model.linkEnds.restore(in: textView)
            textView.didChangeText()
        }
    }

    /// Has the first undo in a new note leave this text instead.
    func letUndo(to text: String) {
        let url = model.url
        whenReady { [weak self] in
            guard let self, self.model.url == url, let textView = SearchHighlight.findTextView(in: self.view),
                  Self.sameNote(textView.string, self.model.text) else { return }
            guard let undoManager = textView.undoManager, undoManager.groupingLevel == 0 else { return }
            // A step of its own, also if more is typed right away: its own
            // groups stay open for a while.
            textView.breakUndoCoalescing()
            undoManager.groupsByEvent = false
            undoManager.beginUndoGrouping()
            self.registerUndo(to: text, of: url, in: textView)
            undoManager.endUndoGrouping()
            undoManager.groupsByEvent = true
        }
    }

    /// The text view can't undo what replaces all its text while undoing, so
    /// each of the two texts is put back by the step for it.
    private func registerUndo(to text: String, of url: URL?, in textView: NSTextView) {
        guard let undoManager = textView.undoManager else { return }
        undoManager.registerUndo(withTarget: self) { [weak textView] controller in
            guard let textView, controller.model.url == url, let storage = textView.textStorage else { return }
            var now = storage.string
            now.makeContiguousUTF8()
            controller.registerUndo(to: now, of: url, in: textView)
            undoManager.disableUndoRegistration()
            defer { undoManager.enableUndoRegistration() }
            let all = NSRange(location: 0, length: storage.length)
            guard textView.shouldChangeText(in: all, replacementString: text) else { return }
            storage.replaceCharacters(in: all, with: text)
            textView.didChangeText()
        }
        undoManager.setActionName("Formatting")
    }

    // MARK: Width

    /// In a pane narrower than the reading column, the text wraps to the
    /// pane instead of being cut off. (The engine sets its wrap width once,
    /// and a new editor would lose the caret and undo history.)
    override func viewDidLayout() {
        super.viewDidLayout()
        fitColumn()
    }

    /// While the width keeps changing (the window or a split is dragged, or
    /// slides), only the text in view is laid out again, which is fast however
    /// long the note is. The rest waits until that's over.
    private var resizing: Resizing?
    private struct Resizing {
        /// What stays at the top of the view.
        let position: Position?
        let timer: Timer
    }
    /// The editor whose width was set last, when, and the width its images
    /// were made for: the engine sizes them with the text's style, not when
    /// it's laid out.
    private weak var fitted: NSTextView?
    private var fittedAt = Date.distantPast
    private var imageWidths = Widths(column: 0, widest: 0)
    private struct Widths { var column, widest: CGFloat }
    private var imageFit: DispatchWorkItem?

    /// Images can be wider than the text, as far as the pane goes.
    var widestImage: CGFloat {
        max((fitted?.enclosingScrollView?.contentView.bounds.width ?? view.bounds.width) - 2 * MarkdownEditorModel.margin, fitted?.textContainer?.size.width ?? 0).rounded(.down)
    }

    /// For tests: as if the mouse button were down.
    static var isDraggingInTest = false
    private var isDragging: Bool { Self.isDraggingInTest || NSEvent.pressedMouseButtons & 1 != 0 || view.inLiveResize }

    private func fitColumn() {
        guard let textView = SearchHighlight.findTextView(in: view), let container = textView.textContainer, view.bounds.width > 0 else { return }
        let width = min(Settings.columnWidth, max(120, (view.bounds.width - 2 * MarkdownEditorModel.margin).rounded(.down)))
        let isNew = textView !== fitted
        if isNew {
            endResizing()
            fitted = textView
            PassageDrop.start(for: textView)
            imageWidths = Widths(column: Settings.columnWidth, widest: Settings.columnWidth)
        }
        guard abs(container.size.width - width) > 0.5 else { return fitImages(in: textView, after: 0.1) }
        if resizing == nil {
            let position = position()
            if !isNew, isDragging || Date().timeIntervalSince(fittedAt) < 0.2 { startResizing(textView, keeping: position) }
            fittedAt = Date()
            container.size.width = width
            if resizing == nil { settle(textView, keeping: isNew ? nil : position) } else { scroll(textView, to: position, roughly: true) }
        } else {
            fittedAt = Date()
            container.size.width = width
            scroll(textView, to: resizing?.position, roughly: true)
        }
    }

    private func startResizing(_ textView: NSTextView, keeping position: Position?) {
        // The engine lays out the whole note when these change.
        let clip = textView.enclosingScrollView?.contentView
        clip?.postsFrameChangedNotifications = false
        clip?.postsBoundsChangedNotifications = false
        // Not the end of live resizing: splits have none.
        let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] timer in
            if self == nil { timer.invalidate() }
            MainActor.assumeIsolated {
                guard let self, !self.isDragging, Date().timeIntervalSince(self.fittedAt) > 0.1 else { return }
                self.endResizing()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        resizing = Resizing(position: position, timer: timer)
    }

    private func endResizing() {
        guard let resizing else { return }
        resizing.timer.invalidate()
        self.resizing = nil
        guard let textView = fitted, let clip = textView.enclosingScrollView?.contentView else { return }
        clip.postsFrameChangedNotifications = true
        clip.postsBoundsChangedNotifications = true
        settle(textView, keeping: resizing.position)
    }

    /// Lays out the whole note at its new width, images included.
    private func settle(_ textView: NSTextView, keeping position: Position?) {
        guard let container = textView.textContainer, let clip = textView.enclosingScrollView?.contentView else { return }
        // Guesses left from resizing would pass for having been laid out.
        if let layout = textView.textLayoutManager { layout.invalidateLayout(for: layout.documentRange) }
        // The engine measures the note's height when its viewport changes.
        NotificationCenter.default.post(name: NSView.frameDidChangeNotification, object: clip)
        scroll(textView, to: position)
        fitImages(in: textView, after: 0)
    }

    /// Has images take up the space there is now, once it stays the same.
    private func fitImages(in textView: NSTextView, after delay: TimeInterval) {
        func isNew(_ widths: Widths) -> Bool { abs(widths.column - imageWidths.column) > 0.5 || abs(widths.widest - imageWidths.widest) > 0.5 }
        func widths() -> Widths { Widths(column: textView.textContainer?.size.width ?? 0, widest: widestImage) }
        imageFit?.cancel()
        guard isNew(widths()) else { return }
        // Not while the view is being laid out: it's SwiftUI that has the
        // engine style the text again.
        let work = DispatchWorkItem { [weak self, weak textView] in
            MainActor.assumeIsolated {
                guard let self, let textView, textView === self.fitted, self.resizing == nil else { return }
                if self.isDragging { return self.fitImages(in: textView, after: 0.1) }
                let old = self.imageWidths, new = Widths(column: textView.textContainer?.size.width ?? 0, widest: self.widestImage)
                self.imageWidths = new
                // It takes a while in a long note.
                guard Self.hasImages(in: textView, madeFor: old, thatChangeAt: new) else { return }
                self.styleAgain(textView)
            }
        }
        imageFit = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Its images can change size with that.
    private func styleAgain(_ textView: NSTextView) {
        let position = position()
        model.fitImages()
        view.layoutSubtreeIfNeeded()
        NotificationCenter.default.post(name: NSView.frameDidChangeNotification, object: textView.enclosingScrollView?.contentView)
        scroll(textView, to: position)
    }

    @objc private func diagramsDrawn(_ notification: Notification) {
        if let codes = notification.object as? Set<String>, model.awaits(diagrams: codes) { styleAgain() }
    }

    @objc private func diagramsOutdated() {
        if model.hasDiagrams { styleAgain() }
    }

    /// Changes the text with what's at the top of the view staying there.
    func keepingTop(of textView: NSTextView, _ change: () -> Void) {
        let top = textView.enclosingScrollView?.contentView.bounds.origin
        change()
        view.layoutSubtreeIfNeeded()
        guard let top, let scroll = textView.enclosingScrollView, scroll.contentView.bounds.origin != top else { return }
        scroll.contentView.scroll(to: top)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func styleAgain() {
        // While the pane's width changes, the text is laid out roughly.
        if resizing == nil, isViewLoaded, let textView = SearchHighlight.findTextView(in: view) { styleAgain(textView) } else { model.fitImages() }
    }

    /// Whether there are images too wide for `width`, or ones that could be
    /// wider than what they were made for. The engine keeps the size with the
    /// text, under a name of its own.
    private static func hasImages(in textView: NSTextView, madeFor old: Widths, thatChangeAt new: Widths) -> Bool {
        guard let storage = textView.textStorage else { return false }
        let text = storage.string as NSString
        let columns = (old.column, new.column)
        var found = false
        storage.enumerateAttribute(.init("LatexImageBounds"), in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            guard let shown = (value as? NSValue)?.rectValue.width else { return }
            // Drawn code is no wider than the text.
            let isCode = storage.attribute(.init("DrawnCode"), at: range.location, effectiveRange: nil) != nil
            let (old, width) = isCode ? (old.column, new.column) : (old.widest, new.widest)
            // One past the text is centred on it, wherever that ends now.
            guard shown > width + 0.5 || (width > old && shown > old - 0.5) || (!isCode && shown > min(columns.0, columns.1) && columns.0 != columns.1),
                  // Not a formula or a table.
                  isCode || text.substring(with: text.paragraphRange(for: range)).contains("![") else { return }
            found = true
            stop.pointee = true
        }
        return found
    }

    /// Has the same text at the top of the view as before. (Not at the very
    /// top of a note, where there may be a margin above it.) `roughly` goes
    /// by where TextKit guesses the text is, without laying out all that's
    /// above it; the height of the note isn't known then either.
    private func scroll(_ textView: NSTextView, to position: Position?, roughly: Bool = false) {
        guard let position, let scroll = textView.enclosingScrollView, let document = scroll.documentView else { return }
        let clip = scroll.contentView
        guard clip.bounds.minY > -scroll.contentInsets.top + 0.5, roughly || position.text == textView.string,
              let rect = SearchHighlight.lineRect(NSRange(location: position.top, length: 0), in: textView, roughly: roughly) else { return }
        let y = textView.convert(rect, to: document).minY - position.topOffset
        guard abs(y - clip.bounds.minY) > 0.5 else { return }
        if !roughly { SearchHighlight.measure(textView, toShow: y) }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(-scroll.contentInsets.top, min(y, max(document.frame.height - clip.bounds.height, 0)))))
        scroll.reflectScrolledClipView(clip)
    }

    /// For tests: what's drawn at the top of the view, without laying out more.
    var topText: String {
        guard let textView = SearchHighlight.findTextView(in: view), let clip = textView.enclosingScrollView?.contentView, let layout = textView.textLayoutManager,
              let content = layout.textContentManager else { return "" }
        let y = textView.convert(clip.bounds.origin, from: clip.documentView).y - textView.textContainerOrigin.y + 1
        guard let fragment = layout.textLayoutFragment(for: CGPoint(x: 1, y: y)) else { return "" }
        let at = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        return "\(at) \(Int(fragment.layoutFragmentFrame.minY - y)) " + (textView.string as NSString).substring(with: NSRange(location: at, length: min(30, (textView.string as NSString).length - at))).debugDescription
    }

    // MARK: Diagrams

    /// Edits the diagram there on the canvas. False if there's none.
    private func editDiagram(at index: Int) -> Bool {
        guard let textView = SearchHighlight.findTextView(in: view), let open = diagram(at: index, in: textView.string) else { return false }
        open()
        return true
    }

    /// What opens the diagram at a character of the text.
    private func diagram(at index: Int, in text: String) -> (() -> Void)? {
        if let number = DiagramBlock.all(in: text).firstIndex(where: { NSLocationInRange(index, $0.range) }) {
            return { [model] in model.onEditDiagram?(number) }
        }
        let ns = text as NSString
        guard index < ns.length else { return nil }
        let line = ns.substring(with: ns.lineRange(for: NSRange(location: index, length: 0)))
        let file = line.firstMatch(of: #/!\[\[([^\]|]+)/#).flatMap { model.target(ofLink: String($0.1))?.url }
            ?? line.firstMatch(of: #/!\[[^\]]*\]\(([^)]+)\)/#).flatMap { model.target(ofDestination: String($0.1)) }
        guard let file, NoteKind(url: file) == .diagram else { return nil }
        return { [model] in model.onOpenFile?(file) }
    }

    private func addDiagramItem(to menu: NSMenu, for event: NSEvent?) {
        guard let textView = SearchHighlight.findTextView(in: view), let window = textView.window, !menu.items.contains(where: { $0.action == #selector(editClickedDiagram(_:)) }),
              let event, event.window === window else { return }
        let index = textView.characterIndexForInsertion(at: textView.convert(event.locationInWindow, from: nil))
        guard diagram(at: index, in: textView.string) != nil else { return }
        let item = NSMenuItem(title: "Edit Diagram", action: #selector(editClickedDiagram(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = index
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
    }

    @objc private func editClickedDiagram(_ sender: NSMenuItem) { _ = (sender.representedObject as? Int).map(editDiagram(at:)) }

    /// Whether the caret is in a diagram, or on one.
    var isInDiagram: Bool {
        guard isViewLoaded, let textView = SearchHighlight.findTextView(in: view) else { return false }
        return diagram(at: textView.selectedRange().location, in: textView.string) != nil
    }

    /// Edits the diagram the caret is in on the canvas, or adds one there.
    func insertDiagram() {
        guard let textView = SearchHighlight.findTextView(in: view), textView.isEditable else { return NSSound.beep() }
        if editDiagram(at: textView.selectedRange().location) { return }
        // On lines of its own, after the caret's.
        let text = textView.string as NSString
        var start = 0, end = 0, contentsEnd = 0
        text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: textView.selectedRange().upperBound, length: 0))
        let isBlank = text.substring(with: NSRange(location: start, length: contentsEnd - start)).trimmingCharacters(in: .whitespaces).isEmpty
        let before = isBlank ? (start == 0 || text.substring(with: text.lineRange(for: NSRange(location: start - 1, length: 0))).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "\n") : "\n\n"
        let block = "```mermaid\nflowchart TD\n```"
        let location = (isBlank ? start : contentsEnd)
        textView.breakUndoCoalescing()
        textView.insertText(before + block + "\n", replacementRange: NSRange(location: location, length: contentsEnd - location))
        textView.breakUndoCoalescing()
        let index = location + (before as NSString).length
        // Once the engine has passed the text on.
        DispatchQueue.main.async { [weak self] in _ = self?.editDiagram(at: index) }
    }

    // MARK: Changes made elsewhere

    /// Where the reader was: the text shown, the selection in it, and which
    /// character was at the top of the view, how far below the edge.
    private struct Position {
        var text: String
        var selection: NSRange
        var top: Int
        var topOffset: CGFloat
    }
    /// Waiting for the engine to show changed text.
    private var positionToRestore: Position?
    private var restoreGeneration = 0

    /// The engine replaces all its text when the note changes outside it,
    /// moving the caret and scrolling to the top. Put both back, moved along
    /// with the text around them.
    private func keepingPosition(_ replaceText: () -> Void) {
        if positionToRestore == nil { positionToRestore = position() }
        replaceText()
        guard positionToRestore != nil else { return }
        restoreGeneration += 1
        // Usually at once, before anything draws; hidden tabs catch up when
        // they're next shown.
        view.layoutSubtreeIfNeeded()
        restorePosition(generation: restoreGeneration, tries: 0)
    }

    private func position() -> Position? {
        guard isViewLoaded, let textView = SearchHighlight.findTextView(in: view), let clip = textView.enclosingScrollView?.contentView,
              let document = clip.documentView else { return nil }
        if let leftAt, view.isHiddenOrHasHiddenAncestor, leftAt.text == textView.string { return leftAt }
        let top = clip.bounds.origin
        let index = SearchHighlight.character(at: NSPoint(x: textView.textContainerOrigin.x + 1, y: textView.convert(top, from: document).y + 1), in: textView)
        let y = SearchHighlight.lineRect(NSRange(location: index, length: 0), in: textView)
            .map { textView.convert($0, to: document).minY } ?? top.y
        return Position(text: textView.string, selection: textView.selectedRange(), top: index, topOffset: y - top.y)
    }

    private func restorePosition(generation: Int, tries: Int) {
        guard generation == restoreGeneration, let position = positionToRestore else { return }
        guard view.window != nil else { return }
        if let textView = SearchHighlight.findTextView(in: view), Self.sameNote(textView.string, model.text) {
            positionToRestore = nil
            let change = TextChange.between(position.text, textView.string)
            func moved(_ range: NSRange) -> NSRange { change?.map(range) ?? range }
            textView.setSelectedRange(moved(position.selection))
            let top = moved(NSRange(location: position.top, length: 0))
            guard let scroll = textView.enclosingScrollView, let document = scroll.documentView,
                  let rect = SearchHighlight.lineRect(top, in: textView) else { return }
            let clip = scroll.contentView
            let y = textView.convert(rect, to: document).minY - position.topOffset
            SearchHighlight.measure(textView, toShow: y)
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: max(-scroll.contentInsets.top, min(y, document.frame.height - clip.bounds.height))))
            scroll.reflectScrolledClipView(clip)
            if ProcessInfo.processInfo.environment["YOMI_DEBUG"] != nil {
                NSLog("Yomi: kept position after an outside change (tries=\(tries) caret=\(textView.selectedRange().location) y=\(clip.bounds.origin.y))")
            }
            return
        }
        guard tries < 25 else { positionToRestore = nil; return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
            MainActor.assumeIsolated { self?.restorePosition(generation: generation, tries: tries + 1) }
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        restorePosition(generation: restoreGeneration, tries: 0)
    }

    var fileURL: URL? { model.url }
    func load(_ url: URL) {
        positionToRestore = nil
        leftAt = nil
        model.load(url)
    }
    func close() { model.close() }
    func flush() { model.flush() }
    func fileMayHaveChanged() { model.fileMayHaveChanged() }

    /// Ready once the engine's text view holds this note. The engine applies
    /// new text on its next SwiftUI update; wait for it (half a second at
    /// most). Wiki-links show shorter than they're stored (`[[Name]]` for
    /// `[[Name|path]]`), so the part after `|` is ignored when comparing.
    func whenReady(_ ready: @escaping @MainActor () -> Void) {
        leftAt = nil  // it's to go somewhere
        attemptReady(ready, tries: 0)
    }

    private func attemptReady(_ ready: @escaping @MainActor () -> Void, tries: Int) {
        if tries >= 25 || SearchHighlight.findTextView(in: view).map({ Self.sameNote($0.string, model.text) }) == true {
            if ProcessInfo.processInfo.environment["YOMI_DEBUG"] != nil {
                NSLog("Yomi: markdown ready after \(tries) tries")
            }
            fitColumn()
            ready()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
            MainActor.assumeIsolated { self?.attemptReady(ready, tries: tries + 1) }
        }
    }

    private static func sameNote(_ shown: String, _ stored: String) -> Bool {
        func normalized(_ s: String) -> String {
            s.replacingOccurrences(of: #"\|[^\]\n]*\]\]"#, with: "]]", options: .regularExpression)
        }
        return shown == stored || normalized(shown) == normalized(stored)
    }

    /// What was at the top when the note went out of sight. If it's styled
    /// again before it's back, TextKit guesses at its height, and when that's
    /// too low the view is pushed up to where it thinks the note ends.
    private var leftAt: Position? { didSet { if leftAt == nil { placeLeft = nil } } }
    /// The same, to be remembered for the next launch.
    private(set) var placeLeft: SavedLayout.Place?

    func leavesScreen() {
        guard resizing == nil, isViewLoaded, !view.isHiddenOrHasHiddenAncestor else { return }
        leftAt = position()
        placeLeft = SearchHighlight.findTextView(in: view).flatMap(SearchHighlight.place(in:))
    }

    private func returnToWhereItWasLeft() {
        guard leftAt != nil else { return }
        // Once it's laid out, and unless it's sent elsewhere first.
        DispatchQueue.main.async { [weak self] in
            guard let self, let position = self.leftAt, !self.view.isHiddenOrHasHiddenAncestor else { return }
            self.leftAt = nil
            guard self.resizing == nil, self.positionToRestore == nil, let textView = SearchHighlight.findTextView(in: self.view) else { return }
            self.view.layoutSubtreeIfNeeded()
            self.scroll(textView, to: position)
        }
    }

    /// Shown again: redraw, so highlights and spelling marks applied while
    /// hidden appear straight away.
    func visibilityChanged(_ visible: Bool) {
        guard visible, let textView = SearchHighlight.findTextView(in: view) else { return }
        SearchHighlight.redraw(textView)
        if unplacedCaret == nil { returnToWhereItWasLeft() }
        if let waiting = unplacedCaret {
            unplacedCaret = nil
            // Once it's laid out.
            DispatchQueue.main.async { [weak self] in
                guard let self, waiting.url == self.model.url else { return }
                // Not back to before what's been typed since.
                if let length = self.lengthWhenPlaced, textView.window?.firstResponder === textView, (textView.string as NSString).length != length { return }
                self.view.layoutSubtreeIfNeeded()
                self.placeCaret(waiting.caret, atFraction: waiting.fraction)
            }
        }
    }

    /// Once the note's text is in the editor (as for search jumps).
    func placeCaret(_ caret: TextCaret, atFraction fraction: Double) {
        let url = model.url
        unplacedCaret = (caret, fraction, url)
        lengthWhenPlaced = nil
        whenReady { [weak self] in
            guard let self, self.model.url == url, let textView = SearchHighlight.findTextView(in: self.view),
                  Self.sameNote(textView.string, self.model.text) else { return }
            if !self.view.isHiddenOrHasHiddenAncestor { self.unplacedCaret = nil }
            SearchHighlight.place(caret, in: textView, atFraction: fraction)
            self.lengthWhenPlaced = (textView.string as NSString).length
        }
    }
    /// In a tab that isn't selected the text may only arrive once it is, and
    /// the size it has there can differ: placed (again) when it's shown.
    private var unplacedCaret: (caret: TextCaret, fraction: Double, url: URL?)?
    private var lengthWhenPlaced: Int?

    func focusEditor() {
        if let textView = SearchHighlight.findTextView(in: view) { view.window?.makeFirstResponder(textView) }
    }

    var caret: TextCaret? {
        SearchHighlight.findTextView(in: view).map { TextCaret.of($0) }
    }

    private var revealGeneration = 0
    /// Terms currently highlighted, re-applied whenever the text changes.
    private var highlighted = SearchPattern.none
    private weak var observedStorage: NSTextStorage?
    private var rehighlightPending = false
    /// The last jump, repeated if the engine replaces the text (and resets
    /// the scroll position) right after it.
    private var lastJump: (line: Int?, at: Date)?
    /// A scroll still waiting for the note's text to arrive.
    private var pendingScroll: (line: Int?, active: Bool) = (nil, false)

    /// The engine applies new text on its next SwiftUI update, so wait (up
    /// to a second) until the text view holds this note before highlighting.
    /// A highlight-only refresh (the search updating) keeps a pending scroll.
    func reveal(line: Int?, pattern: SearchPattern, scroll: Bool) {
        highlighted = pattern
        if scroll {
            pendingScroll = (line, true)
            leftAt = nil
        }
        revealGeneration += 1
        attemptReveal(pattern, generation: revealGeneration, tries: 0)
    }

    /// The engine can replace the whole text after a switch (coming back from
    /// an HTML or rich text file, for example), which drops highlights tied
    /// to the old text. Re-apply them after any character edit, typing included.
    private func observeEdits(of textView: NSTextView) {
        guard let storage = textView.textStorage, storage !== observedStorage else { return }
        if let old = observedStorage {
            NotificationCenter.default.removeObserver(self, name: NSTextStorage.didProcessEditingNotification, object: old)
        }
        observedStorage = storage
        NotificationCenter.default.addObserver(self, selector: #selector(storageEdited(_:)),
                                               name: NSTextStorage.didProcessEditingNotification, object: storage)
    }

    @objc private func storageEdited(_ notification: Notification) {
        guard let storage = notification.object as? NSTextStorage, storage.editedMask.contains(.editedCharacters),
              !highlighted.isEmpty, !rehighlightPending else { return }
        rehighlightPending = true
        // After the edit (and the engine's restyle) has finished.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.rehighlightPending = false
            guard let textView = SearchHighlight.findTextView(in: self.view) else { return }
            if ProcessInfo.processInfo.environment["YOMI_DEBUG"] != nil { NSLog("Yomi: re-highlighting after an edit") }
            if let jump = self.lastJump, Date().timeIntervalSince(jump.at) < 1.5 {
                SearchHighlight.apply(self.highlighted, in: textView, line: jump.line, scroll: true)
            } else {
                self.lastJump = nil
                SearchHighlight.apply(self.highlighted, in: textView, scroll: false)
            }
        }
    }

    private func attemptReveal(_ pattern: SearchPattern, generation: Int, tries: Int) {
        guard generation == revealGeneration else { return }
        if let textView = SearchHighlight.findTextView(in: view) {
            // Wiki-links display shorter than they're stored, but never span
            // lines, so equal line counts mean this note's text has arrived.
            func lines(_ s: String) -> Int { s.utf16.reduce(0) { $1 == 10 ? $0 + 1 : $0 } }
            if lines(textView.string) == lines(model.text) || tries >= 20 {
                let scroll = pendingScroll
                pendingScroll = (nil, false)
                observeEdits(of: textView)
                if scroll.active { lastJump = (scroll.line, Date()) }
                SearchHighlight.apply(pattern, in: textView, line: scroll.line, scroll: scroll.active)
                return
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.attemptReveal(pattern, generation: generation, tries: tries + 1)
        }
    }
}
