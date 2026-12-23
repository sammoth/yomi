import AppKit
import YomiCore

/// A search field with two small buttons at its end, for searching by
/// regular expression and for allowing typos. One at most is on.
@MainActor
final class SearchField: NSSearchField {
    /// The user pressed one of the buttons.
    var onModeChange: (() -> Void)?

    var mode: SearchQuery.Mode = .words {
        didSet { if mode != oldValue { updateToggles() } }
    }

    private lazy var regexToggle = Toggle(".*", label: "Regular expression", help: "Regular expression, all of it. For one part, put slashes around it: /wav.*/", target: self, action: #selector(toggleRegex))
    private lazy var fuzzyToggle = Toggle("≈", label: "Allow typos", help: "Allow typos. For one word, put a tilde before it: ~harbour. Quotes match exactly.", target: self, action: #selector(toggleFuzzy))
    private static let toggleSize = NSSize(width: 22, height: 18)
    private static let togglesWidth = toggleSize.width * 2 + 7

    override init(frame: NSRect) {
        super.init(frame: frame)
        for toggle in [regexToggle, fuzzyToggle] {
            toggle.translatesAutoresizingMaskIntoConstraints = false
            addSubview(toggle)
            NSLayoutConstraint.activate([
                toggle.centerYAnchor.constraint(equalTo: centerYAnchor),
                toggle.widthAnchor.constraint(equalToConstant: Self.toggleSize.width),
                toggle.heightAnchor.constraint(equalToConstant: Self.toggleSize.height),
            ])
        }
        NSLayoutConstraint.activate([
            fuzzyToggle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            regexToggle.trailingAnchor.constraint(equalTo: fuzzyToggle.leadingAnchor, constant: -1),
        ])
        updateToggles()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var searchTextBounds: NSRect {
        var rect = super.searchTextBounds
        rect.size.width = max(0, rect.width - Self.togglesWidth)
        return rect
    }

    override var cancelButtonBounds: NSRect { super.cancelButtonBounds.offsetBy(dx: -Self.togglesWidth, dy: 0) }

    /// Return with ⌘ never gets to the text's commands.
    var onCommandReturn: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let onCommandReturn, currentEditor() != nil, event.keyCode == 36 || event.keyCode == 76,
           event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command {
            onCommandReturn()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc func toggleRegex() { choose(.regex) }
    @objc func toggleFuzzy() { choose(.fuzzy) }

    private func choose(_ new: SearchQuery.Mode) {
        mode = mode == new ? .words : new
        onModeChange?()
    }

    private func updateToggles() {
        regexToggle.state = mode == .regex ? .on : .off
        fuzzyToggle.state = mode == .fuzzy ? .on : .off
    }

    private final class Toggle: NSButton {
        init(_ title: String, label: String, help: String, target: AnyObject, action: Selector) {
            super.init(frame: .zero)
            self.title = title
            self.target = target
            self.action = action
            setButtonType(.pushOnPushOff)
            isBordered = false
            toolTip = help
            setAccessibilityLabel(label)
            // The keyboard stays in the field.
            refusesFirstResponder = true
        }

        required init?(coder: NSCoder) { fatalError() }

        override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

        // Kept, not made for each drawing: measuring new ones over and over
        // now and then crashed in Core Text.
        private lazy var onText = text(.white)
        private lazy var offText = text(Theme.mutedText)
        private func text(_ color: NSColor) -> NSAttributedString {
            NSAttributedString(string: title, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold), .foregroundColor: color])
        }

        override func draw(_ dirtyRect: NSRect) {
            if state == .on || isHighlighted {
                (state == .on ? NSColor.controlAccentColor : Theme.selection).setFill()
                NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
            }
            let text = state == .on ? onText : offText
            let size = text.size()
            text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
        }
    }
}

extension SearchPattern.Problem {
    var message: String {
        switch self {
        case .invalid: "Not a valid regular expression yet"
        case .tooSlow: "This expression takes too long to match"
        }
    }
}

extension SearchQuery {
    static func name(ofNote path: String) -> String {
        let url = URL(fileURLWithPath: path)
        return NoteKind(url: url) == .markdown ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
    }
}
