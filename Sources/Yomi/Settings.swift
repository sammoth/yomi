import AppKit

/// User settings, stored in UserDefaults. Posting `didChange` after a change
/// lets views apply it live.
@MainActor
enum Settings {
    static let didChange = Notification.Name("YomiSettingsDidChange")

    /// The markdown editor's body font.
    enum FontStyle: String, CaseIterable {
        case serif, sans

        var title: String {
            switch self {
            case .serif: "Serif (Iowan Old Style)"
            case .sans: "Sans (Helvetica Neue Light)"
            }
        }

        /// PostScript name (the engine creates fonts with NSFont(name:size:)).
        var fontName: String {
            switch self {
            case .serif: EdmundTypography.fontName
            case .sans: "HelveticaNeue-Light"
            }
        }
    }

    static var fontStyle: FontStyle {
        get {
            // YOMI_FONT overrides (snapshot tests, without saving).
            if let forced = ProcessInfo.processInfo.environment["YOMI_FONT"].flatMap(FontStyle.init) { return forced }
            return UserDefaults.standard.string(forKey: "editor.fontStyle").flatMap(FontStyle.init) ?? .serif
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "editor.fontStyle"); changed() }
    }

    /// How Show All Matches lays out results.
    enum ResultsStyle: String, CaseIterable {
        case ruled, cards

        var title: String {
            switch self {
            case .ruled: "Ruled sections"
            case .cards: "Cards"
            }
        }
    }

    static var resultsStyle: ResultsStyle {
        get {
            if let forced = ProcessInfo.processInfo.environment["YOMI_RESULTS_STYLE"].flatMap(ResultsStyle.init) { return forced }
            return UserDefaults.standard.string(forKey: "results.style").flatMap(ResultsStyle.init) ?? .ruled
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "results.style"); changed() }
    }

    /// What the colours of the sidebar's icons tell.
    enum IconColors: String, CaseIterable {
        case byFolder, byType

        var title: String {
            switch self {
            case .byFolder: "By notes folder"
            case .byType: "By type"
            }
        }
    }

    /// Tests leave the real setting alone.
    private static var iconColorsInTest = IconColors.byFolder
    private static let isTest = ProcessInfo.processInfo.environment["YOMI_SNAPSHOT"] != nil

    /// The app bundle keeps settings under its identifier, and the program on
    /// its own under its name. The first time, the app takes over those.
    static func takeOver() {
        guard let identifier = Bundle.main.bundleIdentifier, identifier != "Yomi" else { return }
        let defaults = UserDefaults.standard
        let own = defaults.persistentDomain(forName: identifier) ?? [:]
        guard own["tookOverSettings"] == nil else { return }
        let all = (defaults.persistentDomain(forName: "Yomi") ?? [:]).merging(own) { $1 }
        defaults.setPersistentDomain(all.merging(["tookOverSettings": true]) { $1 }, forName: identifier)
    }

    static var iconColors: IconColors {
        get { isTest ? iconColorsInTest : UserDefaults.standard.string(forKey: "sidebar.iconColors").flatMap(IconColors.init) ?? .byFolder }
        set {
            if isTest { iconColorsInTest = newValue } else { UserDefaults.standard.set(newValue.rawValue, forKey: "sidebar.iconColors") }
            changed()
        }
    }

    static let columnWidthRange: ClosedRange<Double> = 360...1600

    /// The markdown editor's (centred) text column width in points;
    /// defaults to Edmund's 12 cm.
    static var columnWidth: CGFloat {
        get {
            if let forced = ProcessInfo.processInfo.environment["YOMI_COLUMN_WIDTH"].flatMap(Double.init) { return CGFloat(forced) }
            let stored = UserDefaults.standard.double(forKey: "editor.columnWidth")
            return stored > 0 ? CGFloat(stored) : EdmundTypography.readingWidth().rounded()
        }
        set {
            let clamped = min(max(Double(newValue), columnWidthRange.lowerBound), columnWidthRange.upperBound)
            UserDefaults.standard.set(clamped, forKey: "editor.columnWidth")
            changed()
        }
    }

    /// Edit ▸ Spelling and Grammar's three toggles, shared by every text
    /// view and kept across launches. Correcting is off until it's turned on.
    struct Spelling: Equatable {
        var checkSpelling = true
        var checkGrammar = true
        var correctSpelling = false

        init() {}

        init(of textView: NSTextView) {
            checkSpelling = textView.isContinuousSpellCheckingEnabled
            checkGrammar = textView.isGrammarCheckingEnabled
            correctSpelling = textView.isAutomaticSpellingCorrectionEnabled
        }

        func apply(to textView: NSTextView) {
            if textView.isContinuousSpellCheckingEnabled != checkSpelling { textView.isContinuousSpellCheckingEnabled = checkSpelling }
            if textView.isGrammarCheckingEnabled != checkGrammar { textView.isGrammarCheckingEnabled = checkGrammar }
            if textView.isAutomaticSpellingCorrectionEnabled != correctSpelling { textView.isAutomaticSpellingCorrectionEnabled = correctSpelling }
        }
    }

    static var spelling: Spelling {
        get {
            let defaults = UserDefaults.standard
            var spelling = Spelling()
            spelling.checkSpelling = defaults.object(forKey: "spelling.check") as? Bool ?? true
            spelling.checkGrammar = defaults.object(forKey: "spelling.grammar") as? Bool ?? true
            spelling.correctSpelling = defaults.object(forKey: "spelling.correct") as? Bool ?? false
            return spelling
        }
        set {
            guard newValue != spelling else { return }
            let defaults = UserDefaults.standard
            defaults.set(newValue.checkSpelling, forKey: "spelling.check")
            defaults.set(newValue.checkGrammar, forKey: "spelling.grammar")
            defaults.set(newValue.correctSpelling, forKey: "spelling.correct")
            changed()
        }
    }

    private static func changed() {
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

/// A text view whose spelling and grammar toggles are the shared setting:
/// flipping one here saves it, and a change made elsewhere applies here.
///
/// It shows a `StorageDocument`'s text. Several views can show one document,
/// which TextKit 2 doesn't support (a text storage has a single observer),
/// so it uses TextKit 1.
final class SpellingTextView: NSTextView {
    private var observing = false
    /// Kept here because the text storage, its usual owner, changes.
    private var ownLayoutManager: NSLayoutManager!
    private(set) var document: StorageDocument?

    /// In a scroll view, wrapping to its width.
    static func inScrollView() -> (NSScrollView, SpellingTextView) {
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.themeScrollers()
        let textView = SpellingTextView(frame: .zero, textContainer: container)
        textView.ownLayoutManager = layout
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        scroll.documentView = textView
        return (scroll, textView)
    }

    /// Shows a document's text, from the top (nil: none).
    func show(_ newDocument: StorageDocument?) {
        guard newDocument !== document else { return }
        breakUndoCoalescing()
        let old = document
        defer { old?.leftView() }
        if let old {
            setSelectedRange(NSRange(location: 0, length: 0))
            old.storage.removeLayoutManager(ownLayoutManager)
        }
        document = newDocument
        guard let newDocument else { return }
        newDocument.storage.addLayoutManager(ownLayoutManager)
        isEditable = newDocument.isEditable
        // While it's hidden (another kind of note is showing) AppKit would only
        // redraw where the new text is, leaving the rest of the old one.
        needsDisplay = true
        setSelectedRange(NSRange(location: 0, length: 0))
        scrollToBeginningOfDocument(nil)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !observing else { return }
        observing = true
        Settings.spelling.apply(to: self)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: Settings.didChange, object: nil)
    }

    @objc private func settingsChanged() { Settings.spelling.apply(to: self) }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        menu.map(Passage.addItems)
        return menu
    }

    override func toggleContinuousSpellChecking(_ sender: Any?) {
        super.toggleContinuousSpellChecking(sender)
        Settings.spelling = Settings.Spelling(of: self)
    }

    override func toggleGrammarChecking(_ sender: Any?) {
        super.toggleGrammarChecking(sender)
        Settings.spelling = Settings.Spelling(of: self)
    }

    override func toggleAutomaticSpellingCorrection(_ sender: Any?) {
        super.toggleAutomaticSpellingCorrection(sender)
        Settings.spelling = Settings.Spelling(of: self)
    }
}

/// Yomi > Settings…
@MainActor
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    private let font = NSPopUpButton(frame: .zero, pullsDown: false)
    private let resultsStyle = NSPopUpButton(frame: .zero, pullsDown: false)
    private let iconColors = NSPopUpButton(frame: .zero, pullsDown: false)
    private let width = NSSlider()
    private let widthLabel = NSTextField(labelWithString: "")

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 150),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Settings"
        super.init(window: window)

        for style in Settings.FontStyle.allCases {
            font.addItem(withTitle: style.title)
            font.lastItem?.representedObject = style.rawValue
        }
        font.target = self
        font.action = #selector(fontChosen)
        for style in Settings.ResultsStyle.allCases {
            resultsStyle.addItem(withTitle: style.title)
            resultsStyle.lastItem?.representedObject = style.rawValue
        }
        resultsStyle.target = self
        resultsStyle.action = #selector(resultsStyleChosen)
        for colors in Settings.IconColors.allCases {
            iconColors.addItem(withTitle: colors.title)
            iconColors.lastItem?.representedObject = colors.rawValue
        }
        iconColors.toolTip = "To choose a notes folder\u{2019}s color, right-click it in the sidebar"
        iconColors.target = self
        iconColors.action = #selector(iconColorsChosen)

        width.minValue = Settings.columnWidthRange.lowerBound
        width.maxValue = Settings.columnWidthRange.upperBound
        width.isContinuous = true
        width.target = self
        width.action = #selector(widthChanged)
        width.widthAnchor.constraint(equalToConstant: 200).isActive = true
        widthLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        widthLabel.widthAnchor.constraint(equalToConstant: 60).isActive = true

        let widthRow = NSStackView(views: [width, widthLabel])
        widthRow.spacing = 8
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "Markdown font:"), font],
            [NSTextField(labelWithString: "Markdown text width:"), widthRow],
            [NSTextField(labelWithString: "Search results:"), resultsStyle],
            [NSTextField(labelWithString: "Sidebar icon colors:"), iconColors],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 12
        grid.columnSpacing = 8
        grid.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -20),
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            grid.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
        ])
        window.contentView = content
        window.center()
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func refresh() {
        font.selectItem(at: Settings.FontStyle.allCases.firstIndex(of: Settings.fontStyle) ?? 0)
        resultsStyle.selectItem(at: Settings.ResultsStyle.allCases.firstIndex(of: Settings.resultsStyle) ?? 0)
        iconColors.selectItem(at: Settings.IconColors.allCases.firstIndex(of: Settings.iconColors) ?? 0)
        width.doubleValue = Double(Settings.columnWidth)
        widthLabel.stringValue = "\(Int(Settings.columnWidth)) pt"
    }

    @objc private func fontChosen() {
        guard let raw = font.selectedItem?.representedObject as? String,
              let style = Settings.FontStyle(rawValue: raw) else { return }
        Settings.fontStyle = style
    }

    @objc private func resultsStyleChosen() {
        guard let raw = resultsStyle.selectedItem?.representedObject as? String,
              let style = Settings.ResultsStyle(rawValue: raw) else { return }
        Settings.resultsStyle = style
    }

    @objc private func iconColorsChosen() {
        guard let raw = iconColors.selectedItem?.representedObject as? String,
              let colors = Settings.IconColors(rawValue: raw) else { return }
        Settings.iconColors = colors
    }

    @objc private func widthChanged() {
        // Whole multiples of 10, so the label and stored value stay tidy.
        Settings.columnWidth = (width.doubleValue / 10).rounded() * 10
        refresh()
    }
}
