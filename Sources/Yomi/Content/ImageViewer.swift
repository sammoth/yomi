import AppKit
import YomiCore

/// How large an image is of itself: a pixel of it for each of the screen's, so
/// a screenshot is as large as what it shows was, whatever its file says.
enum PictureSize {
    @MainActor static var screenScale: CGFloat { NSScreen.screens.map(\.backingScaleFactor).max() ?? 2 }

    static func natural(of image: NSImage, scale: CGFloat) -> NSSize {
        // A drawing (SVG) has no pixels, only a size.
        guard let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 else { return image.size }
        return NSSize(width: CGFloat(rep.pixelsWide) / scale, height: CGFloat(rep.pixelsHigh) / scale)
    }
}

/// Copies an image itself, not its file.
@MainActor
func copyImage(_ url: URL) {
    guard let image = NSImage(contentsOf: url) else { return NSSound.beep() }
    ClipboardNote.pasteboard.clearContents()
    if url.pathExtension.lowercased() == "png", let data = try? Data(contentsOf: url) {
        ClipboardNote.pasteboard.setData(data, forType: .png)
    } else {
        ClipboardNote.pasteboard.writeObjects([image])
    }
}

/// One image, in a tab or in an `ImageOverlay`. Fitted to the space there is
/// until you zoom: with a click (to 100% and back), a pinch, ⌘+/⌘−, or the bar
/// that shows while the mouse moves. Animated GIFs play.
@MainActor
final class ImageController: NSViewController, NoteContentController {
    /// What there is besides in an overlay.
    struct Overlay {
        let step: (Int) -> Void
        let openInTab: () -> Void
        let close: () -> Void
    }

    private(set) var fileURL: URL?
    private let workspace: Workspace
    private let overlay: Overlay?
    private let scrollView = ImageScrollView()
    private let imageView = ImageView()
    private let marks = PictureMarks()
    private lazy var bar = ImageBar(for: self, overlay: overlay)
    private var fitsWindow = true
    private var loadedDate: Date?

    init(workspace: Workspace, overlay: Overlay? = nil) {
        self.workspace = workspace
        self.overlay = overlay
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = ImageRootView()
        root.controller = self
        let clip = CenteringClipView()
        scrollView.contentView = clip
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.themeScrollers()
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.05
        scrollView.maxMagnification = 16
        scrollView.backgroundColor = Theme.background
        scrollView.drawsBackground = overlay == nil
        scrollView.onScreenChange = { [weak self] in self?.sizeToPixels() }
        imageView.controller = self
        imageView.takesFocus = overlay != nil
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.animates = true
        imageView.imageFrameStyle = .none
        scrollView.documentView = imageView
        marks.autoresizingMask = [.width, .height]
        imageView.addSubview(marks)
        NotificationCenter.default.addObserver(self, selector: #selector(userMagnified),
                                               name: NSScrollView.willStartLiveMagnifyNotification, object: scrollView)
        // Magnifying changes them too.
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification, object: clip)
        pin(scrollView, to: root)
        root.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            bar.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
        ])
        view = root
    }

    /// Whether AppKit can draw this file; Quick Look handles the rest.
    static func canShow(_ url: URL) -> Bool {
        NSImage(contentsOf: url)?.isValid ?? false
    }

    func load(_ url: URL) {
        _ = view
        fileURL = url
        loadedDate = modificationDate(url)
        imageView.image = NSImage(contentsOf: url) ?? NSImage()
        marks.marks = []
        fitsWindow = true
        sizeToPixels()
        // One that's looked at in place says how to go on; in a tab it's the image alone.
        if overlay != nil { bar.appear() }
    }

    /// At 100%, a pixel of the image is one of the screen it's on now.
    private func sizeToPixels() {
        guard let image = imageView.image else { return }
        let size = PictureSize.natural(of: image, scale: view.window?.backingScaleFactor ?? PictureSize.screenScale)
        if imageView.frame.size != size { imageView.frame = NSRect(origin: .zero, size: size) }
        if fitsWindow { fit() }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if fitsWindow { fit() }
    }

    // MARK: Zoom

    /// Fitted to the window without enlarging past actual size.
    private var fittingZoom: CGFloat? {
        let image = imageView.frame.size, space = scrollView.contentSize
        guard image.width > 0, image.height > 0, space.width > 0, space.height > 0 else { return nil }
        return min(1, space.width / image.width, space.height / image.height)
    }

    private func fit() {
        guard let zoom = fittingZoom else { return }
        // One that's very long needs less than the usual.
        scrollView.minMagnification = min(0.05, zoom)
        scrollView.magnification = zoom
    }

    var zoom: CGFloat { scrollView.magnification }

    private func setZoom(_ zoom: CGFloat) {
        fitsWindow = false
        scrollView.magnification = zoom
    }

    func zoomIn() { setZoom(zoom * 1.25) }
    func zoomOut() { setZoom(zoom / 1.25) }
    func zoomToFit() { fitsWindow = true; fit() }
    func zoomToActualSize() { setZoom(1) }

    /// What a click does: 100% where it fits the window in less, else back to fitting.
    var clickZoomsIn: Bool { fitsWindow && (fittingZoom ?? 1) < 0.995 }
    var clickZoomsOut: Bool { !fitsWindow }

    /// `point` is in the window; what's there stays there.
    fileprivate func clicked(at point: NSPoint) {
        guard clickZoomsIn else {
            if clickZoomsOut { zoomToFit() }
            return
        }
        let spot = imageView.convert(point, from: nil)
        zoomToActualSize()
        let now = imageView.convert(point, from: nil)
        scroll(by: NSPoint(x: spot.x - now.x, y: spot.y - now.y))
    }

    /// In points of the image.
    fileprivate func scroll(by change: NSPoint) {
        let clip = scrollView.contentView
        let moved = clip.bounds.offsetBy(dx: change.x, dy: change.y)
        clip.scroll(to: clip.constrainBoundsRect(moved).origin)
        scrollView.reflectScrolledClipView(clip)
    }

    fileprivate var canPan: Bool {
        let visible = scrollView.contentView.bounds.size
        return imageView.frame.width > visible.width + 0.5 || imageView.frame.height > visible.height + 0.5
    }

    @objc private func userMagnified() { fitsWindow = false }
    @objc private func boundsChanged() { bar.showZoom(zoom) }

    // MARK: Mouse and keyboard

    fileprivate func pointerMoved(_ event: NSEvent) {
        bar.appear()
        let root = view
        guard let hit = root.superview.flatMap({ root.hitTest($0.convert(event.locationInWindow, from: nil)) }) else { return }
        if hit !== imageView { NSCursor.arrow.set() }
        else if clickZoomsIn { NSCursor.zoomIn.set() }
        else if canPan { NSCursor.openHand.set() }
        else { (clickZoomsOut ? NSCursor.zoomOut : .arrow).set() }
    }

    fileprivate func mouseLeft() { bar.disappear() }

    /// A click beside the image.
    fileprivate func clickedBeside() { overlay?.close() }

    fileprivate func takes(_ key: NSEvent) -> Bool {
        guard let overlay, key.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
        switch key.keyCode {
        case 53: overlay.close()
        case 123: overlay.step(-1)
        case 124: overlay.step(1)
        default: return false
        }
        return true
    }

    func focusEditor() { if overlay != nil { view.window?.makeFirstResponder(imageView) } }

    fileprivate var imageMenu: NSMenu? {
        guard let fileURL else { return nil }
        let menu = NSMenu()
        if let overlay { menu.addItem(ActionMenuItem("Open in New Tab") { overlay.openInTab() }) }
        menu.addItem(ActionMenuItem("Copy Image") { MainActor.assumeIsolated { copyImage(fileURL) } })
        menu.addItem(ActionMenuItem("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([fileURL]) })
        return menu
    }

    fileprivate func copy() { fileURL.map(copyImage) }

    func showPosition(_ number: Int, of count: Int) { bar.showPosition(number, of: count) }

    // MARK: Search

    /// Marks the words that were recognised. `line` is one of the text
    /// that's searched.
    func reveal(line: Int?, pattern: SearchPattern, scroll: Bool) {
        let found = fileURL.flatMap { workspace.entry(for: $0) }.flatMap { workspace.snapshot?.fileTexts[$0.id] }
        guard let found, !pattern.isEmpty else { marks.marks = []; return }
        let runs = pattern.runs(in: found.text)
        marks.marks = runs.flatMap { run in found.boxes(for: run.range).map { ($0, run.term) } }
        guard scroll else { return }
        let lines = FileText.lines(of: found.text)
        let start = line.flatMap { lines.indices.contains($0) ? lines[$0].location : nil } ?? 0
        guard let box = runs.first(where: { $0.range.location >= start }).flatMap({ found.boxes(for: $0.range).first }) else { return }
        imageView.layoutSubtreeIfNeeded()
        marks.scrollToVisible(marks.rect(of: box).insetBy(dx: -40, dy: -40))
    }

    func flush() {}

    func fileMayHaveChanged() {
        guard let fileURL, modificationDate(fileURL) != loadedDate else { return }
        load(fileURL)
    }
}

private final class ImageScrollView: NSScrollView {
    var onScreenChange: (() -> Void)?
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        onScreenChange?()
    }
}

private final class ImageRootView: NSView {
    weak var controller: ImageController?
    private var area: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        self.area = area
    }

    override func mouseMoved(with event: NSEvent) { controller?.pointerMoved(event) }
    override func mouseEntered(with event: NSEvent) { controller?.pointerMoved(event) }
    override func mouseExited(with event: NSEvent) { controller?.mouseLeft() }
    /// The scroll view passes on what isn't on the image.
    override func mouseDown(with event: NSEvent) { controller?.clickedBeside() }
}

private final class ImageView: NSImageView {
    weak var controller: ImageController?
    var takesFocus = false
    /// Where the button went down, and whether the mouse has moved since.
    private var press: (last: NSPoint, isDrag: Bool)?

    override var acceptsFirstResponder: Bool { takesFocus }

    override func mouseDown(with event: NSEvent) {
        if takesFocus { window?.makeFirstResponder(self) }
        press = (event.locationInWindow, false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let controller, let press else { return }
        let point = event.locationInWindow
        if !press.isDrag, hypot(point.x - press.last.x, point.y - press.last.y) < 3 { return }
        self.press = (point, true)
        guard controller.canPan else { return }
        NSCursor.closedHand.set()
        let from = convert(press.last, from: nil), to = convert(point, from: nil)
        controller.scroll(by: NSPoint(x: from.x - to.x, y: from.y - to.y))
    }

    override func mouseUp(with event: NSEvent) {
        defer { press = nil }
        // Not again for the second click of two.
        if let press, !press.isDrag, event.clickCount <= 1 { controller?.clicked(at: event.locationInWindow) }
        controller?.pointerMoved(event)
    }

    override func menu(for event: NSEvent) -> NSMenu? { controller?.imageMenu }
    override func keyDown(with event: NSEvent) { if controller?.takes(event) != true { super.keyDown(with: event) } }
    @objc func copy(_ sender: Any?) { controller?.copy() }
}

/// The zoom, and what else can be done, over the bottom of an image. It goes
/// when the mouse has been still for a while.
private final class ImageBar: NSView {
    private weak var controller: ImageController?
    private let overlay: ImageController.Overlay?
    private let zoomLabel = ImageBar.label(width: 46)
    private let position = ImageBar.label(width: 60)
    private var positionViews: [NSView] = []
    private var hiding: Timer?

    init(for controller: ImageController, overlay: ImageController.Overlay?) {
        self.controller = controller
        self.overlay = overlay
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.12, alpha: 0.94).cgColor
        layer?.borderColor = NSColor(white: 1, alpha: 0.18).cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = 10
        alphaValue = 0

        var views: [NSView] = []
        if overlay != nil {
            positionViews = [symbol("chevron.left", "Previous Image", #selector(previous)), position, symbol("chevron.right", "Next Image", #selector(next)), Self.divider()]
            views += positionViews
        }
        views += [symbol("minus", "Zoom Out", #selector(zoomOut)), zoomLabel, symbol("plus", "Zoom In", #selector(zoomIn)), Self.divider(),
                  text("Fit", "Fit in Window", #selector(fit)), text("100%", "Actual Size", #selector(actualSize))]
        if overlay != nil {
            views += [Self.divider(), symbol("macwindow.badge.plus", "Open in New Tab", #selector(openInTab)), symbol("xmark", "Close", #selector(close))]
        }
        let stack = NSStackView(views: views)
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        pin(stack, to: self)
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func label(width: CGFloat) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        label.textColor = Theme.text
        label.alignment = .center
        label.widthAnchor.constraint(greaterThanOrEqualToConstant: width).isActive = true
        return label
    }

    private static func divider() -> NSView {
        let line = NSView()
        line.wantsLayer = true
        line.layer?.backgroundColor = Theme.separator.cgColor
        NSLayoutConstraint.activate([line.widthAnchor.constraint(equalToConstant: 1), line.heightAnchor.constraint(equalToConstant: 16)])
        return line
    }

    private func symbol(_ name: String, _ label: String, _ action: Selector) -> NSView {
        let button = ToolbarButton(symbol: name, label: label, size: NSSize(width: 28, height: 24), radius: 6, target: self, action: action)
        button.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        button.toolTip = label
        return button
    }

    private func text(_ title: String, _ label: String, _ action: Selector) -> NSView {
        let button = NSButton(title: title, target: self, action: action)
        button.isBordered = false
        button.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: Theme.text])
        button.refusesFirstResponder = true
        button.toolTip = label
        button.widthAnchor.constraint(equalToConstant: title.count > 3 ? 44 : 32).isActive = true
        return button
    }

    func showZoom(_ zoom: CGFloat) { zoomLabel.stringValue = "\(Int((zoom * 100).rounded()))%" }

    func showPosition(_ number: Int, of count: Int) {
        position.stringValue = "\(number) of \(count)"
        positionViews.forEach { $0.isHidden = count < 2 }
    }

    func appear() {
        if alphaValue < 1 { fade(to: 1, in: 0.12) }
        hiding?.invalidate()
        let timer = Timer(timeInterval: 1.6, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.disappearIfIdle() } }
        RunLoop.main.add(timer, forMode: .common)
        hiding = timer
    }

    private func disappearIfIdle() {
        guard let window else { return }
        // Not from under the mouse.
        if bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) { appear() } else { disappear() }
    }

    func disappear() {
        hiding?.invalidate()
        fade(to: 0, in: 0.3)
    }

    private func fade(to alpha: CGFloat, in duration: TimeInterval) {
        NSAnimationContext.runAnimationGroup { $0.duration = duration; animator().alphaValue = alpha }
    }

    /// Clicks go to the image while it can't be seen.
    override func hitTest(_ point: NSPoint) -> NSView? { alphaValue < 0.1 ? nil : super.hitTest(point) }
    /// Those between its buttons do nothing.
    override func mouseDown(with event: NSEvent) {}

    @objc private func previous() { overlay?.step(-1) }
    @objc private func next() { overlay?.step(1) }
    @objc private func zoomIn() { controller?.zoomIn() }
    @objc private func zoomOut() { controller?.zoomOut() }
    @objc private func fit() { controller?.zoomToFit() }
    @objc private func actualSize() { controller?.zoomToActualSize() }
    @objc private func openInTab() { overlay?.openInTab() }
    @objc private func close() { overlay?.close() }
}

/// A note's images one at a time, over the note, which stays as it was.
@MainActor
final class ImageOverlay: NSViewController {
    private let files: [URL]
    private var index: Int
    private(set) var image: ImageController!

    init(_ files: [URL], at index: Int, workspace: Workspace, openInTab: @escaping (URL) -> Void, close: @escaping () -> Void) {
        self.files = files
        self.index = index
        super.init(nibName: nil, bundle: nil)
        image = ImageController(workspace: workspace, overlay: .init(
            step: { [weak self] in self?.step($0) },
            openInTab: { [weak self] in if let self { openInTab(self.files[self.index]) } },
            close: close))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = Backdrop()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor(white: 0, alpha: 0.86).cgColor
        addChild(image)
        image.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(image.view)
        // Room to click beside one that fills the pane.
        NSLayoutConstraint.activate([
            image.view.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            image.view.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            image.view.topAnchor.constraint(equalTo: view.topAnchor, constant: 24),
            image.view.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -24),
        ])
        (view as? Backdrop)?.onClick = { [weak self] in self?.image.clickedBeside() }
        show()
    }

    private func show() {
        image.load(files[index])
        image.showPosition(index + 1, of: files.count)
    }

    private func step(_ by: Int) {
        guard files.indices.contains(index + by) else { return NSSound.beep() }
        index += by
        show()
    }

    private final class Backdrop: NSView {
        var onClick: (() -> Void)?
        override func mouseDown(with event: NSEvent) { onClick?() }
        override func rightMouseDown(with event: NSEvent) {}
        // The note under it stays where it is.
        override func scrollWheel(with event: NSEvent) {}
    }
}
