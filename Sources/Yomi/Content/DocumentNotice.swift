import AppKit
import YomiCore

/// At the bottom of a note that can't be read or saved, or that changed on
/// disk, or was deleted, while it was edited.
@MainActor
final class DocumentNotice: NSStackView {
    let document: any OpenDocument
    let problem: DocumentProblem

    init(_ document: any OpenDocument, problem: DocumentProblem, in view: NSView) {
        self.document = document
        self.problem = problem
        super.init(frame: .zero)
        let red = NSColor(srgbRed: 0.95, green: 0.35, blue: 0.36, alpha: 1)
        let sign = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Warning") ?? NSImage())
        sign.symbolConfiguration = .init(pointSize: 15, weight: .semibold)
        sign.contentTintColor = red
        let label = NSTextField(wrappingLabelWithString: Self.text(for: problem))
        label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        label.isSelectable = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setViews([sign, label] + buttons, in: .leading)
        spacing = 12
        edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.17, alpha: 1).cgColor
        layer?.cornerRadius = 8
        layer?.borderColor = red.cgColor
        layer?.borderWidth = 1.5
        translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(self)
        NSLayoutConstraint.activate([
            centerXAnchor.constraint(equalTo: view.centerXAnchor),
            bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20),
            widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -40),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func text(for problem: DocumentProblem) -> String {
        switch problem {
        case .unreadable: "This note couldn\u{2019}t be read, so it can\u{2019}t be edited."
        case .unknownEncoding: "This note isn\u{2019}t in UTF-8, so some of it may look wrong. Editing it will make it UTF-8 as it looks here."
        case .unsaved(let reason): "This note couldn\u{2019}t be saved. \(reason)"
        case .changedOnDisk: "This note was also changed on disk. Which version do you want to keep?"
        case .deletedOnDisk: "This note was deleted or moved by something else, and has changes that aren\u{2019}t saved."
        }
    }

    private var buttons: [NSView] {
        switch problem {
        case .unreadable, .unsaved: [button("Try Again", #selector(tryAgain))]
        case .unknownEncoding: [button("Edit Anyway", #selector(editAnyway))]
        case .changedOnDisk: [button("The One Here", #selector(keepEdits)), button("The One on Disk", #selector(takeDisk))]
        case .deletedOnDisk: [button("Save It Again", #selector(keepEdits)), button("Discard Edits", #selector(takeDisk))]
        }
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.controlSize = .small
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    @objc private func tryAgain() { document.tryAgain() }
    @objc private func editAnyway() { document.editAnyway() }
    @objc private func keepEdits() { document.keepEdits() }
    @objc private func takeDisk() { document.takeDisk() }
}
