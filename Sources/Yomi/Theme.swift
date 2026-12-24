import AppKit

/// The app's look: black window, monochrome accents (white at low opacity),
/// flat rectangular rows. Dark appearance is forced app-wide.
enum Theme {
    static let background = NSColor.black
    /// Dividers between panes and between list rows.
    static let separator = NSColor(white: 1, alpha: 0.12)
    /// Selected rows: a flat fill, not the system's rounded highlight.
    static let selection = NSColor(white: 1, alpha: 0.14)
    /// Selected rows while the list doesn't have keyboard focus.
    static let selectionInactive = NSColor(white: 1, alpha: 0.08)
    /// Over whatever something clickable looks like, selected or not: while
    /// the pointer is on it, and while the mouse button is down. The pages
    /// for search results and differences have the same (`baseCSS`).
    static let hover = NSColor(white: 1, alpha: 0.06)
    static let press = NSColor(white: 1, alpha: 0.13)

    /// The knob of a scroll bar: as light on black as Rumi's (its Spectrum
    /// theme on Carbon) is on its own background, without the blue.
    static let scrollKnob = NSColor(srgbRed: 132 / 255, green: 132 / 255, blue: 132 / 255, alpha: 0.45)
    /// The same for pages, whose own background shows behind it.
    static let scrollCSS = "scrollbar-color: rgba(132,132,132,.45) transparent;"

    /// Around the pane with keyboard focus, when there are several.
    static let focusBorder = NSColor(white: 1, alpha: 0.45)

    /// Markdown editor text: a little brighter than the system's dark-mode
    /// label colours (85%, 55% and 25% white).
    static let text = NSColor(white: 1, alpha: 0.93)
    static let mutedText = NSColor(white: 1, alpha: 0.62)
    static let faintText = NSColor(white: 1, alpha: 0.32)
    static let markerText = NSColor(white: 1, alpha: 0.60)
}

/// A table or outline row: full-width rectangular selection, and an
/// optional hairline along the bottom to divide stacked rows.
final class FlatRowView: NSTableRowView {
    var drawsSeparator = false
    /// In faint blue, besides what's selected.
    var isMarked = false { didSet { if isMarked != oldValue { needsDisplay = true } } }

    /// Under the pointer, and with the mouse button down (see `RowPointer`).
    var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }
    var isPressed = false { didSet { if isPressed != oldValue { needsDisplay = true } } }

    /// Left out of the highlight: at the top, a gap to the row before.
    var topGap: CGFloat = 0

    private var highlight: NSRect {
        var rect = bounds
        rect.origin.y += topGap
        rect.size.height -= topGap + (drawsSeparator ? 1 : 0)
        return rect
    }

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        super.viewWillMove(toSuperview: newSuperview)
        for table in [superview, newSuperview] { (table as? OpensRows)?.rowPointer.rowsChanged() }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        Theme.background.setFill()
        bounds.fill()
        if isMarked {
            NSColor.controlAccentColor.withAlphaComponent(0.28).setFill()
            highlight.fill(using: .sourceOver)
        }
        if drawsSeparator {
            Theme.separator.setFill()
            NSRect(x: bounds.minX, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
        }
        if isPressed || isHovered {
            (isPressed ? Theme.press : Theme.hover).setFill()
            highlight.fill(using: .sourceOver)
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        (isEmphasized ? Theme.selection : Theme.selectionInactive).setFill()
        highlight.fill(using: .sourceOver)
    }

    /// Cells keep their normal colours on the flat selection.
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

/// A view that fills itself with the theme background.
class ThemedBackgroundView: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Theme.background.cgColor
    }
}

/// A line around its edges, over whatever is there. Clicks go through it.
final class FocusBorderView: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.borderColor = Theme.focusBorder.cgColor
        layer?.borderWidth = 1
        // Over views added after it.
        layer?.zPosition = 1000
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A split view with a hairline divider in the theme's separator colour.
final class ThemedSplitView: NSSplitView {
    override var dividerColor: NSColor { Theme.separator }
    override var dividerThickness: CGFloat { 1 }
}
