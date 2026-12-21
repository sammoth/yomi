import AppKit
import YomiCore

/// Highlights search terms in a text view without touching its text or
/// undo stack: TextKit 2 rendering attributes, or temporary attributes on
/// the older layout manager.
@MainActor
enum SearchHighlight {
    static let color = NSColor.findHighlightColor.withAlphaComponent(0.55)

    /// Highlights every occurrence of `terms` (none clears). With `scroll`,
    /// shows `line` (zero-based) or else the first match. Returns the number
    /// of matches. No find-indicator pulse: it covered the highlights until
    /// it faded.
    @discardableResult
    static func apply(_ terms: [String], in textView: NSTextView, line: Int? = nil, scroll: Bool) -> Int {
        let string = textView.string
        let ranges = terms.isEmpty ? [] : NoteSearch.ranges(of: terms, in: string, limit: 2000)
        let full = NSRange(location: 0, length: (string as NSString).length)

        if let layout = textView.textLayoutManager, let content = layout.textContentManager {
            layout.removeRenderingAttribute(.backgroundColor, for: layout.documentRange)
            for range in ranges {
                if let textRange = textRange(range, in: content) {
                    layout.addRenderingAttribute(.backgroundColor, value: color, for: textRange)
                }
            }
        } else if let layout = textView.layoutManager {
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: full)
            for range in ranges {
                layout.addTemporaryAttribute(.backgroundColor, value: color, forCharacterRange: range)
            }
        }
        redraw(textView)

        guard scroll else { return ranges.count }
        var target: NSRange?
        if let line {
            let start = lineStart(line, in: string as NSString)
            target = ranges.first { $0.location >= start } ?? NSRange(location: start, length: 0)
            // A match on a later line than asked for: show the line itself.
            if let t = target, t.location > lineStart(line + 1, in: string as NSString) {
                target = NSRange(location: start, length: 0)
            }
        } else {
            target = ranges.first
        }
        if ProcessInfo.processInfo.environment["YOMI_DEBUG"] != nil {
            NSLog("Yomi: reveal \(type(of: textView)) len=\(full.length) matches=\(ranges.count) target=\(String(describing: target)) frame=\(textView.frame) scroll=\(String(describing: textView.enclosingScrollView.map { type(of: $0) })) visible=\(textView.visibleRect)")
        }
        if let target, target.upperBound <= full.length {
            if !center(target, in: textView) { textView.scrollRangeToVisible(target) }
        }
        return ranges.count
    }

    /// Scrolls so the range's line sits mid-window. TextKit 2 lays text out
    /// lazily, so lay out up to the range first to get its real position.
    private static func center(_ range: NSRange, in textView: NSTextView) -> Bool {
        scroll(range, in: textView, toFraction: 0.5)
    }

    /// Scrolls so the range's line sits at `fraction` of the visible height
    /// (0 top, 0.5 middle). False if the text view isn't TextKit 2.
    @discardableResult
    static func scroll(_ range: NSRange, in textView: NSTextView, toFraction fraction: Double) -> Bool {
        guard let layout = textView.textLayoutManager, let content = layout.textContentManager,
              let textRange = textRange(range, in: content),
              let scrollView = textView.enclosingScrollView, let document = scrollView.documentView else { return false }
        layout.ensureLayout(for: NSTextRange(location: layout.documentRange.location, end: textRange.endLocation) ?? textRange)
        guard let fragment = layout.textLayoutFragment(for: textRange.location) else { return false }
        let origin = textView.textContainerOrigin
        let rect = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
        // TextKit 2 grows a plain text view only as it lays text out, so
        // right after loading it's about a screen tall and the scroll would
        // be clamped to the top. (The markdown editor sizes its own document.)
        if document === textView, rect.maxY + scrollView.contentView.bounds.height > textView.frame.height {
            textView.sizeToFit()
        }
        let inDocument = textView.convert(rect, to: document)
        let clip = scrollView.contentView
        let y = max(0, min(inDocument.midY - clip.bounds.height * fraction, document.frame.height - clip.bounds.height))
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
        scrollView.reflectScrolledClipView(clip)
        return true
    }

    /// Puts the caret at `caret` (line plus UTF-8 byte column, as Neovim
    /// counts) and scrolls its line to `fraction` of the visible height.
    static func place(_ caret: TextCaret, in textView: NSTextView, atFraction fraction: Double) {
        let text = textView.string as NSString
        let location = caret.location(in: text)
        textView.setSelectedRange(NSRange(location: location, length: 0))
        // Redraw first: laying out the viewport afterwards would scroll back.
        redraw(textView)
        let scrolled = scroll(NSRange(location: location, length: 0), in: textView, toFraction: fraction)
        if !scrolled {
            textView.scrollRangeToVisible(NSRange(location: location, length: 0))
        }
        if ProcessInfo.processInfo.environment["YOMI_DEBUG"] != nil {
            NSLog("Yomi: placed caret at \(location) fraction=\(fraction) scrolled=\(scrolled) origin.y=\(textView.enclosingScrollView?.contentView.bounds.origin.y ?? -1) hidden=\(textView.isHiddenOrHasHiddenAncestor) clipHeight=\(textView.enclosingScrollView?.contentView.bounds.height ?? -1)")
        }
    }

    /// How many highlight runs the text view is currently drawing (debugging).
    static func countHighlights(in textView: NSTextView) -> Int {
        guard let layout = textView.textLayoutManager else { return -1 }
        var count = 0
        layout.enumerateRenderingAttributes(from: layout.documentRange.location, reverse: false) { _, attributes, _ in
            if attributes[.backgroundColor] != nil { count += 1 }
            return true
        }
        return count
    }

    /// Rendering attributes don't always redraw the text by themselves:
    /// applied while the view was hidden, they showed only when something
    /// else (the spell checker, a second later) redrew it. Mark the text
    /// view and its TextKit 2 fragment views for display.
    static func redraw(_ textView: NSTextView) {
        textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        func mark(_ view: NSView) {
            view.needsDisplay = true
            view.subviews.forEach(mark)
        }
        mark(textView)
    }

    nonisolated static func lineStart(_ line: Int, in string: NSString) -> Int {
        var location = 0
        var current = 0
        while current < line, location < string.length {
            let lineRange = string.lineRange(for: NSRange(location: location, length: 0))
            location = lineRange.upperBound
            current += 1
        }
        return min(location, string.length)
    }

    static func textRange(_ range: NSRange, in content: NSTextContentManager) -> NSTextRange? {
        guard let start = content.location(content.documentRange.location, offsetBy: range.location),
              let end = content.location(start, offsetBy: range.length) else { return nil }
        return NSTextRange(location: start, end: end)
    }

    /// The first text view inside a view tree (the engine's editor sits
    /// inside a SwiftUI hosting view).
    static func findTextView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView { return textView }
        for sub in view.subviews {
            if let found = findTextView(in: sub) { return found }
        }
        return nil
    }
}
