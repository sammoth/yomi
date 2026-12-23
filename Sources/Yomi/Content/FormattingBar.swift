import AppKit

/// A formatting bar for the rich text editor, part of its own view.
///
/// AppKit's text formatting bar (`usesInspectorBar`) is a title-bar
/// accessory: it's added to the window, so everything below it shifts down
/// while it's shown and back up when it goes. This one sits inside the
/// rich text view and appears and disappears with it.
///
/// Changes apply to the selection (with undo), or to the typing attributes
/// when nothing is selected. The controls show the text at the selection.
@MainActor
final class FormattingBar: NSView, NSStackViewDelegate {
    weak var textView: NSTextView?

    private let family = NSPopUpButton(frame: .zero, pullsDown: false)
    private let size = NSTextField(labelWithString: "")
    private let bold = FormattingBar.toggle("bold", "Bold")
    private let italic = FormattingBar.toggle("italic", "Italic")
    private let underline = FormattingBar.toggle("underline", "Underline")
    private let color = NSColorWell(style: .minimal)
    private let alignment = NSSegmentedControl()
    /// Has every command as a menu, while some controls don't fit.
    private let more = FormattingBar.button("ellipsis.circle", "More", #selector(showMore))

    static let height: CGFloat = 34

    init() {
        super.init(frame: .zero)

        family.controlSize = .small
        family.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        family.addItems(withTitles: NSFontManager.shared.availableFontFamilies)
        family.target = self
        family.action = #selector(familyChosen)
        family.widthAnchor.constraint(equalToConstant: 150).isActive = true

        size.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        size.alignment = .center
        size.widthAnchor.constraint(equalToConstant: 26).isActive = true
        let smaller = Self.button("textformat.size.smaller", "Smaller", #selector(makeSmaller))
        let larger = Self.button("textformat.size.larger", "Bigger", #selector(makeLarger))

        for (button, action) in [(bold, #selector(toggleBold)), (italic, #selector(toggleItalic)), (underline, #selector(toggleUnderline))] {
            button.target = self
            button.action = action
        }

        color.target = self
        color.action = #selector(colorChosen)
        color.toolTip = "Text Colour"
        color.widthAnchor.constraint(equalToConstant: 32).isActive = true

        alignment.segmentCount = 4
        alignment.trackingMode = .selectOne
        alignment.controlSize = .small
        for (i, (symbol, name)) in [("text.alignleft", "Align Left"), ("text.aligncenter", "Centre"),
                                    ("text.alignright", "Align Right"), ("text.justify", "Justify")].enumerated() {
            alignment.setImage(NSImage(systemSymbolName: symbol, accessibilityDescription: name), forSegment: i)
            alignment.setToolTip(name, forSegment: i)
        }
        alignment.target = self
        alignment.action = #selector(alignmentChosen)

        let lists = Self.button("list.bullet", "Lists…", #selector(showLists))
        let fonts = Self.button("textformat", "Show Fonts", #selector(showFonts))
        for button in [smaller, larger, lists, fonts, more] { button.target = self }

        let groups: [[NSView]] = [
            [family], [smaller, size, larger], [Self.gap(), bold, italic, underline], [color], [Self.gap(), alignment], [Self.gap(), lists, fonts],
        ]
        let stack = NSStackView(views: groups.flatMap { $0 })
        // The bar mustn't hold its pane open: in a narrow one, controls go
        // from the end, a group at a time, and the More button stands in.
        for (i, group) in groups.enumerated() {
            for view in group { stack.setVisibilityPriority(.init(rawValue: Float(900 - i * 50)), for: view) }
        }
        stack.setClippingResistancePriority(.defaultLow, for: .horizontal)
        stack.addArrangedSubview(more)
        more.isHidden = true
        stack.delegate = self
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        let rule = NSBox()
        rule.boxType = .separator
        rule.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rule)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            rule.leadingAnchor.constraint(equalTo: leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func button(_ symbol: String, _ name: String, _ action: Selector) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: name)!, target: nil, action: action)
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.toolTip = name
        return button
    }

    private static func toggle(_ symbol: String, _ name: String) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: name)!, target: nil, action: nil)
        button.setButtonType(.pushOnPushOff)
        button.bezelStyle = .accessoryBarAction
        button.toolTip = name
        return button
    }

    private static func gap() -> NSView {
        let view = NSView()
        view.widthAnchor.constraint(equalToConstant: 8).isActive = true
        return view
    }

    // MARK: Controls that don't fit

    func stackView(_ stackView: NSStackView, willDetach views: [NSView]) { updateMore(stackView) }
    func stackView(_ stackView: NSStackView, didReattach views: [NSView]) { updateMore(stackView) }

    /// Later, because this is called in the middle of layout.
    private func updateMore(_ stack: NSStackView) {
        DispatchQueue.main.async { [weak self, weak stack] in
            MainActor.assumeIsolated {
                guard let self, let stack else { return }
                let allFit = stack.detachedViews.allSatisfy { $0 === self.more }
                if self.more.isHidden != allFit { self.more.isHidden = allFit }
            }
        }
    }

    @objc private func showMore() {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, on: Bool = false, tag: Int = 0) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = on ? .on : .off
            item.tag = tag
        }
        add("Bigger", #selector(makeLarger))
        add("Smaller", #selector(makeSmaller))
        menu.addItem(.separator())
        add("Bold", #selector(toggleBold), on: bold.state == .on)
        add("Italic", #selector(toggleItalic), on: italic.state == .on)
        add("Underline", #selector(toggleUnderline), on: underline.state == .on)
        add("Text Colour…", #selector(showColors))
        menu.addItem(.separator())
        for (i, name) in ["Align Left", "Centre", "Align Right", "Justify"].enumerated() {
            add(name, #selector(alignFromMenu), on: alignment.selectedSegment == i, tag: i)
        }
        menu.addItem(.separator())
        add("Lists…", #selector(showLists))
        add("Show Fonts", #selector(showFonts))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: more.isFlipped ? more.bounds.maxY + 4 : -4), in: more)
    }

    @objc private func alignFromMenu(_ item: NSMenuItem) {
        alignment.selectedSegment = item.tag
        alignmentChosen()
    }

    @objc private func showColors() {
        guard let textView else { return }
        textView.window?.makeFirstResponder(textView)
        NSApp.orderFrontColorPanel(nil)
    }

    // MARK: Showing the selection's formatting

    /// The font and attributes at the start of the selection (or what
    /// typing would use).
    private var currentAttributes: [NSAttributedString.Key: Any] {
        guard let textView, let storage = textView.textStorage else { return [:] }
        let range = textView.selectedRange()
        if range.length > 0, range.location < storage.length {
            return storage.attributes(at: range.location, effectiveRange: nil)
        }
        return textView.typingAttributes
    }

    private var currentFont: NSFont {
        currentAttributes[.font] as? NSFont ?? textView?.font ?? .systemFont(ofSize: NSFont.systemFontSize)
    }

    /// Updates the controls for the current selection.
    func refresh() {
        let font = currentFont
        let traits = NSFontManager.shared.traits(of: font)
        if let name = font.familyName { family.selectItem(withTitle: name) }
        size.stringValue = String(Int(font.pointSize.rounded()))
        bold.state = traits.contains(.boldFontMask) ? .on : .off
        italic.state = traits.contains(.italicFontMask) ? .on : .off
        let underlined = (currentAttributes[.underlineStyle] as? Int ?? 0) != 0
        underline.state = underlined ? .on : .off
        color.color = currentAttributes[.foregroundColor] as? NSColor ?? .textColor
        let paragraph = currentAttributes[.paragraphStyle] as? NSParagraphStyle
        switch paragraph?.alignment ?? .natural {
        case .center: alignment.selectedSegment = 1
        case .right: alignment.selectedSegment = 2
        case .justified: alignment.selectedSegment = 3
        default: alignment.selectedSegment = 0
        }
    }

    // MARK: Applying changes

    /// Applies `value` for `key` (computed from each run's current value)
    /// to the selection with undo, or to the typing attributes.
    private func apply(_ key: NSAttributedString.Key, _ transform: (Any?) -> Any?) {
        guard let textView, textView.isEditable, let storage = textView.textStorage else { return }
        let ranges = textView.selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
        if ranges.isEmpty {
            textView.typingAttributes[key] = transform(textView.typingAttributes[key])
        } else if textView.shouldChangeText(inRanges: ranges as [NSValue], replacementStrings: nil) {
            storage.beginEditing()
            for range in ranges {
                storage.enumerateAttribute(key, in: range) { value, run, _ in
                    if let new = transform(value) {
                        storage.addAttribute(key, value: new, range: run)
                    } else {
                        storage.removeAttribute(key, range: run)
                    }
                }
            }
            storage.endEditing()
            textView.didChangeText()
        }
        textView.window?.makeFirstResponder(textView)
        refresh()
    }

    private func applyFont(_ transform: @escaping (NSFont) -> NSFont) {
        let fallback = textView?.font ?? .systemFont(ofSize: NSFont.systemFontSize)
        apply(.font) { transform(($0 as? NSFont) ?? fallback) }
    }

    /// Bold and italic follow the selection's start: on everywhere, or off.
    private func toggleTrait(_ trait: NSFontTraitMask) {
        let turningOn = !NSFontManager.shared.traits(of: currentFont).contains(trait)
        let manager = NSFontManager.shared
        applyFont { turningOn ? manager.convert($0, toHaveTrait: trait) : manager.convert($0, toNotHaveTrait: trait) }
    }

    @objc private func toggleBold() { toggleTrait(.boldFontMask) }
    @objc private func toggleItalic() { toggleTrait(.italicFontMask) }

    @objc private func toggleUnderline() {
        let turningOn = (currentAttributes[.underlineStyle] as? Int ?? 0) == 0
        apply(.underlineStyle) { _ in turningOn ? NSUnderlineStyle.single.rawValue : nil }
    }

    @objc private func familyChosen() {
        guard let name = family.titleOfSelectedItem else { return }
        applyFont { NSFontManager.shared.convert($0, toFamily: name) }
    }

    @objc private func makeSmaller() { applyFont { NSFontManager.shared.convert($0, toSize: max(6, $0.pointSize - 1)) } }
    @objc private func makeLarger() { applyFont { NSFontManager.shared.convert($0, toSize: $0.pointSize + 1) } }

    @objc private func colorChosen() {
        let chosen = color.color
        apply(.foregroundColor) { _ in chosen }
    }

    @objc private func alignmentChosen() {
        guard let textView else { return }
        switch alignment.selectedSegment {
        case 1: textView.alignCenter(nil)
        case 2: textView.alignRight(nil)
        case 3: textView.alignJustified(nil)
        default: textView.alignLeft(nil)
        }
        textView.window?.makeFirstResponder(textView)
        refresh()
    }

    @objc private func showLists() {
        guard let textView else { return }
        textView.window?.makeFirstResponder(textView)
        textView.orderFrontListPanel(nil)
    }

    @objc private func showFonts() {
        guard let textView else { return }
        textView.window?.makeFirstResponder(textView)
        NSFontManager.shared.orderFrontFontPanel(nil)
    }
}
