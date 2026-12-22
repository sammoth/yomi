import AppKit

/// User settings, stored in UserDefaults. Posting `didChange` after a change
/// lets views apply it live.
@MainActor
enum Settings {
    static let didChange = Notification.Name("YomiSettingsDidChange")

    /// How the markdown editor lays out its text column.
    enum ColumnLayout: String, CaseIterable {
        case centered, left, full

        var title: String {
            switch self {
            case .centered: "Centred column"
            case .left: "Left-aligned column"
            case .full: "Full width"
            }
        }
    }

    static var columnLayout: ColumnLayout {
        get {
            // YOMI_COLUMN overrides (snapshot tests, without saving).
            if let forced = ProcessInfo.processInfo.environment["YOMI_COLUMN"].flatMap(ColumnLayout.init) { return forced }
            return UserDefaults.standard.string(forKey: "editor.columnLayout").flatMap(ColumnLayout.init) ?? .centered
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "editor.columnLayout"); changed() }
    }

    static let columnWidthRange: ClosedRange<Double> = 360...1600

    /// Text column width in points; defaults to Edmund's 12 cm.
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

    private static func changed() {
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

/// Yomi > Settings…: the editor's column layout and text width.
@MainActor
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    private let layout = NSPopUpButton(frame: .zero, pullsDown: false)
    private let width = NSSlider()
    private let widthLabel = NSTextField(labelWithString: "")

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 130),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Settings"
        super.init(window: window)

        for option in Settings.ColumnLayout.allCases {
            layout.addItem(withTitle: option.title)
            layout.lastItem?.representedObject = option.rawValue
        }
        layout.target = self
        layout.action = #selector(layoutChosen)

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
            [NSTextField(labelWithString: "Markdown text:"), layout],
            [NSTextField(labelWithString: "Text width:"), widthRow],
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
        layout.selectItem(at: Settings.ColumnLayout.allCases.firstIndex(of: Settings.columnLayout) ?? 0)
        width.doubleValue = Double(Settings.columnWidth)
        widthLabel.stringValue = "\(Int(Settings.columnWidth)) pt"
        width.isEnabled = Settings.columnLayout != .full
    }

    @objc private func layoutChosen() {
        guard let raw = layout.selectedItem?.representedObject as? String,
              let choice = Settings.ColumnLayout(rawValue: raw) else { return }
        Settings.columnLayout = choice
        refresh()
    }

    @objc private func widthChanged() {
        // Whole multiples of 10, so the label and stored value stay tidy.
        Settings.columnWidth = (width.doubleValue / 10).rounded() * 10
        refresh()
    }
}
