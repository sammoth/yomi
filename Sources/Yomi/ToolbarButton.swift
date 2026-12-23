import AppKit

/// A flat toolbar button: no glass or border, a faint capsule under the
/// pointer, and a capsule in the accent colour while what it shows is on.
/// Takes no keyboard focus.
final class ToolbarButton: NSButton {
    var isOn = false {
        didSet {
            setAccessibilityValue(isOn ? 1 : 0)
            updateHighlight()
        }
    }
    private var isHovering = false { didSet { updateHighlight() } }
    private var isPressing = false { didSet { updateHighlight() } }
    private var hoverArea: NSTrackingArea?

    init(symbol: String, label: String, size: NSSize = NSSize(width: 34, height: 30), target: AnyObject?, action: Selector?) {
        super.init(frame: NSRect(origin: .zero, size: size))
        self.target = target
        self.action = action
        isBordered = false
        imagePosition = .imageOnly
        symbolConfiguration = .init(pointSize: 14, weight: .regular)
        refusesFirstResponder = true
        focusRingType = .none
        wantsLayer = true
        layer?.cornerRadius = size.height / 2
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size.width),
            heightAnchor.constraint(equalToConstant: size.height),
        ])
        set(symbol: symbol, label: label)
        updateHighlight()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The system's differ from symbol to symbol, and so would the capsules.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    func set(symbol: String, label: String) {
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        setAccessibilityLabel(label)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func mouseDown(with event: NSEvent) {
        isPressing = true
        // Returns when the mouse goes up.
        super.mouseDown(with: event)
        isPressing = false
        isHovering = bounds.contains(convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateHighlight()
    }

    private func updateHighlight() {
        contentTintColor = isOn ? .white : .labelColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let color: NSColor = isOn
                ? .controlAccentColor.withAlphaComponent(isPressing ? 0.6 : isHovering ? 0.85 : 1)
                : .labelColor.withAlphaComponent(isPressing ? 0.2 : isHovering ? 0.1 : 0)
            layer?.backgroundColor = color.cgColor
        }
    }
}

/// Holds a toolbar item's control at its own size: the toolbar stretches an
/// item's view to its full height.
final class ToolbarItemView: NSView {
    let control: NSView

    init(_ control: NSView, trailing: CGFloat = 0) {
        self.control = control
        super.init(frame: .zero)
        control.translatesAutoresizingMaskIntoConstraints = false
        addSubview(control)
        NSLayoutConstraint.activate([
            control.leadingAnchor.constraint(equalTo: leadingAnchor),
            control.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -trailing),
            control.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(greaterThanOrEqualTo: control.heightAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// A flat switch between a few symbols, the chosen one in the accent colour.
/// In a toolbar the system draws a segmented control as glass.
final class ToolbarSwitch: NSView {
    var onChange: ((Int) -> Void)?
    var selected = 0 { didSet { updateSelection() } }
    private var buttons: [ToolbarButton] = []

    init(_ segments: [(symbol: String, label: String, toolTip: String)]) {
        super.init(frame: .zero)
        let size = NSSize(width: 36, height: 26)
        buttons = segments.enumerated().map { index, segment in
            let button = ToolbarButton(symbol: segment.symbol, label: segment.label, size: size, target: self, action: #selector(choose(_:)))
            button.symbolConfiguration = .init(pointSize: 13, weight: .regular)
            button.toolTip = segment.toolTip
            button.tag = index
            button.setAccessibilityRole(.radioButton)
            return button
        }
        let stack = NSStackView(views: buttons)
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        wantsLayer = true
        layer?.cornerRadius = size.height / 2
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        updateSelection()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Theme.selectionInactive.cgColor }

    private func updateSelection() {
        for button in buttons { button.isOn = button.tag == selected }
    }

    @objc private func choose(_ sender: ToolbarButton) {
        guard sender.tag != selected else { return }
        selected = sender.tag
        onChange?(selected)
    }
}
