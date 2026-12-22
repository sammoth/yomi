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
    /// The body font, from Settings (serif or sans).
    @Published private(set) var fontName = Settings.fontStyle.fontName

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
        viewIdentity = identity()
        // Before the view exists: the engine reads some settings only then.
        rebuildConfiguration()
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
        EdmundTypography.apply(to: &config, fontSize: fontSize, fontName: Settings.fontStyle.fontName)
        config.theme.bodyText = Theme.text
        config.theme.strikethroughColor = Theme.text
        config.theme.mutedText = Theme.mutedText
        config.theme.disabledText = Theme.faintText
        config.theme.headingMarker = Theme.markerText
        // The engine's centred reading column (content such as wide tables
        // can still extend past it).
        config.readingWidth = Settings.columnWidth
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

    var body: some View {
        NativeTextViewWrapper(
            text: $model.text,
            configuration: model.configuration,
            fontName: model.fontName,
            fontSize: model.fontSize,
            documentId: model.documentId,
            onLinkClick: { link in model.onOpenLink?(link) },
            onSpellCheckingPolicyChanged: { policy in model.spellingChangedInEditor(policy) }
        )
        .id(model.viewIdentity)
    }
}

@MainActor
final class MarkdownEditorController: NSViewController, NoteContentController {
    let model: MarkdownEditorModel

    init(workspace: Workspace) {
        model = MarkdownEditorModel(workspace: workspace)
        super.init(nibName: nil, bundle: nil)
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

    var fileURL: URL? { model.url }
    func load(_ url: URL) { model.load(url) }
    func flush() { model.flush() }
    func fileMayHaveChanged() { model.fileMayHaveChanged() }

    /// Ready once the engine's text view holds this note. The engine applies
    /// new text on its next SwiftUI update; wait for it (half a second at
    /// most). Wiki-links show shorter than they're stored (`[[Name]]` for
    /// `[[Name|path]]`), so the part after `|` is ignored when comparing.
    func whenReady(_ ready: @escaping @MainActor () -> Void) {
        attemptReady(ready, tries: 0)
    }

    private func attemptReady(_ ready: @escaping @MainActor () -> Void, tries: Int) {
        if tries >= 25 || SearchHighlight.findTextView(in: view).map({ Self.sameNote($0.string, model.text) }) == true {
            if ProcessInfo.processInfo.environment["YOMI_DEBUG"] != nil {
                NSLog("Yomi: markdown ready after \(tries) tries")
            }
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

    /// Shown again: redraw, so highlights and spelling marks applied while
    /// hidden appear straight away.
    func visibilityChanged(_ visible: Bool) {
        guard visible, let textView = SearchHighlight.findTextView(in: view) else { return }
        SearchHighlight.redraw(textView)
    }

    /// Once the note's text is in the editor (as for search jumps).
    func placeCaret(_ caret: TextCaret, atFraction fraction: Double) {
        whenReady { [weak self] in
            guard let self, let textView = SearchHighlight.findTextView(in: self.view) else { return }
            SearchHighlight.place(caret, in: textView, atFraction: fraction)
        }
    }

    func focusEditor() {
        if let textView = SearchHighlight.findTextView(in: view) { view.window?.makeFirstResponder(textView) }
    }

    var caret: TextCaret? {
        SearchHighlight.findTextView(in: view).map { TextCaret.of($0) }
    }

    private var revealGeneration = 0
    /// Terms currently highlighted, re-applied whenever the text changes.
    private var highlightTerms: [String] = []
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
    func reveal(line: Int?, terms: [String], scroll: Bool) {
        highlightTerms = terms
        if scroll { pendingScroll = (line, true) }
        revealGeneration += 1
        attemptReveal(terms: terms, generation: revealGeneration, tries: 0)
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
              !highlightTerms.isEmpty, !rehighlightPending else { return }
        rehighlightPending = true
        // After the edit (and the engine's restyle) has finished.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.rehighlightPending = false
            guard let textView = SearchHighlight.findTextView(in: self.view) else { return }
            if ProcessInfo.processInfo.environment["YOMI_DEBUG"] != nil { NSLog("Yomi: re-highlighting after an edit") }
            if let jump = self.lastJump, Date().timeIntervalSince(jump.at) < 1.5 {
                SearchHighlight.apply(self.highlightTerms, in: textView, line: jump.line, scroll: true)
            } else {
                self.lastJump = nil
                SearchHighlight.apply(self.highlightTerms, in: textView, scroll: false)
            }
        }
    }

    private func attemptReveal(terms: [String], generation: Int, tries: Int) {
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
                SearchHighlight.apply(terms, in: textView, line: scroll.line, scroll: scroll.active)
                return
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.attemptReveal(terms: terms, generation: generation, tries: tries + 1)
        }
    }
}
