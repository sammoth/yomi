import AppKit
import YomiCore

/// What a link goes to, shown over the panes while the mouse is held down on
/// it. Only for looking at: it's gone when the button is let go.
@MainActor
final class LinkPreview: NSView {
    private static let size = NSSize(width: 480, height: 340)
    private static let headerHeight: CGFloat = 28
    /// To the edges of the panes, and to the mouse.
    private static let margin: CGFloat = 12

    private let content: ContentViewController
    /// The content's `host` is weak.
    private let host = PreviewHost()

    /// `point` is where the mouse is, in `panes`.
    init(_ url: URL, line: Int?, at place: NotePlace?, workspace: Workspace, in panes: NSView, near point: NSPoint) {
        content = ContentViewController(workspace: workspace, host: host)
        content.isPreview = true
        super.init(frame: Self.frame(near: point, in: panes))
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.09, alpha: 1).cgColor
        layer?.borderColor = NSColor(white: 1, alpha: 0.25).cgColor
        layer?.borderWidth = 1

        let title = NSTextField(labelWithString: workspace.entry(for: url)?.title ?? url.lastPathComponent)
        title.font = .systemFont(ofSize: 11, weight: .semibold)
        title.textColor = .secondaryLabelColor
        title.lineBreakMode = .byTruncatingTail
        title.translatesAutoresizingMaskIntoConstraints = false
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        content.view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(title)
        addSubview(content.view)
        NSLayoutConstraint.activate([
            title.centerYAnchor.constraint(equalTo: topAnchor, constant: Self.headerHeight / 2),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            content.view.topAnchor.constraint(equalTo: topAnchor, constant: Self.headerHeight),
            content.view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            content.view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1),
            content.view.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
        ])

        // Seen once the note has loaded and is at the place.
        alphaValue = 0
        let start = Date()
        panes.addSubview(self)
        layoutSubtreeIfNeeded()
        content.open(url, line: line, at: place)
        content.current?.whenReady { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self?.alphaValue = 1
                if ProcessInfo.processInfo.environment["YOMI_DEBUG"] != nil { NSLog("Yomi: preview after \(Int(Date().timeIntervalSince(start) * 1000)) ms") }
            } }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func close() {
        content.close()
        removeFromSuperview()
    }

    /// Under the mouse, or over it where there's more room. For a link beside
    /// the panes, at the edge next to it.
    private static func frame(near point: NSPoint, in panes: NSView) -> NSRect {
        let bounds = panes.bounds.insetBy(dx: margin, dy: margin)
        var frame = NSRect(origin: .zero, size: NSSize(width: min(size.width, bounds.width), height: min(size.height, bounds.height)))
        frame.origin.x = max(bounds.minX, min(point.x - frame.width / 2, bounds.maxX - frame.width))
        guard panes.bounds.contains(point) else {
            frame.origin.y = max(bounds.minY, min(point.y - frame.height / 2, bounds.maxY - frame.height))
            return frame
        }
        // Clear of the line the link is on.
        let gap = margin + 6
        let below = point.y - gap - bounds.minY, above = bounds.maxY - point.y - gap
        let isBelow = panes.isFlipped ? above >= below : below >= above
        frame.size.height = min(frame.height, max(below, above))
        frame.origin.y = isBelow != panes.isFlipped ? point.y - gap - frame.height : point.y + gap
        return frame
    }
}

/// A preview is in no window's tabs, so nobody needs to hear of what it does.
@MainActor
private final class PreviewHost: ContentHost {
    let searchPattern = SearchPattern.none
    let neovims = NeovimPool()
    func isActive(_ content: ContentViewController) -> Bool { false }
    func contentChanged(_ content: ContentViewController) {}
    func contentLeftNote(_ content: ContentViewController) {}
    func contentFileVanished(_ content: ContentViewController) {}
    func content(_ content: ContentViewController, openResult url: URL, line: Int, in destination: PanesController.Destination) {}
    func contentSearchChanged(_ content: ContentViewController) {}
    func content(_ content: ContentViewController, restore file: Comparison.File, in repository: GitRepository) {}
    func content(_ content: ContentViewController, open url: URL, at place: NotePlace?, from line: Int?, in destination: PanesController.Destination) {}
    func content(_ content: ContentViewController, editDiagram index: Int, in note: URL) {}
    func content(_ content: ContentViewController, preview url: URL, at place: NotePlace?, near point: NSPoint) -> LinkPreview? { nil }
}
