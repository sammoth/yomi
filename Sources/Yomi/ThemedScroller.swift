import AppKit
import PDFKit

/// A scroll bar in the theme's colours: a grey, half see-through knob on the
/// view's background. It shows, hides and widens as the system's does; pages
/// have the same colours (`Theme.scrollCSS`, and the diagram editor's styles).
final class ThemedScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }

    /// Behind an overlay knob.
    var track = Theme.background

    /// Over the content (`.overlay`), AppKit asks for this only while the
    /// pointer has widened the scroll bar. Beside it, a scroll view without a
    /// background has whatever is behind it show here too.
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        if scrollerStyle == .overlay {
            track.withAlphaComponent(0.9).setFill()
        } else if let scroll = enclosingScrollView, scroll.drawsBackground {
            scroll.backgroundColor.setFill()
        } else {
            return
        }
        slotRect.fill(using: .sourceOver)
    }

    /// An overlay knob goes into a layer of AppKit's that's already inset and
    /// widened, so it fills its rect. One beside the content is shaped here.
    override func drawKnob() {
        var knob = rect(for: .knob)
        guard !knob.isEmpty else { return }
        if scrollerStyle == .legacy {
            let isVertical = bounds.height >= bounds.width
            let across = max(0, ((isVertical ? knob.width : knob.height) - 8) / 2)
            knob = knob.insetBy(dx: isVertical ? across : 2, dy: isVertical ? 2 : across)
        }
        guard knob.width > 0, knob.height > 0 else { return }
        let radius = min(knob.width, knob.height) / 2
        Theme.scrollKnob.setFill()
        NSBezierPath(roundedRect: knob, xRadius: radius, yRadius: radius).fill()
    }
}

extension NSScrollView {
    /// Gives the scroll bars it has the theme's colours. Call it after
    /// setting which it has.
    func themeScrollers(track: NSColor = Theme.background) {
        let style = scrollerStyle
        if hasVerticalScroller, !(verticalScroller is ThemedScroller) { verticalScroller = ThemedScroller() }
        if hasHorizontalScroller, !(horizontalScroller is ThemedScroller) { horizontalScroller = ThemedScroller() }
        for case let scroller as ThemedScroller in [verticalScroller, horizontalScroller] { scroller.track = track }
        if scrollerStyle != style { scrollerStyle = style }
        // It shows around a scroll bar that's beside the content.
        if drawsBackground { backgroundColor = Theme.background }
    }
}

extension PDFView {
    /// PDFKit makes its scroll view itself, so call this once a document is in it.
    func themeScrollers() {
        documentView?.enclosingScrollView?.themeScrollers()
    }
}
