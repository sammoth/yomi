import AppKit
import YomiCore

/// Highlights search terms in a text view without touching its text or
/// undo stack: TextKit 2 rendering attributes, or temporary attributes on
/// the older layout manager.
@MainActor
enum SearchHighlight {
    static let color = NSColor.findHighlightColor.withAlphaComponent(0.55)

    /// One for each term of a search, then the same again. The first is the
    /// usual one.
    static let colors = [color] + [(0.36, 0.86, 0.45), (1.0, 0.50, 0.74), (0.42, 0.68, 1.0), (1.0, 0.62, 0.25), (0.75, 0.58, 1.0)].map {
        NSColor(srgbRed: $0.0, green: $0.1, blue: $0.2, alpha: 0.55)
    }

    static func color(ofTerm term: Int) -> NSColor { colors[term % colors.count] }

    /// Highlights every match of `pattern` (none clears). With `scroll`,
    /// shows `line` (zero-based) or else the first match. Returns the number
    /// of matches. No find-indicator pulse: it covered the highlights until
    /// it faded.
    @discardableResult
    static func apply(_ pattern: SearchPattern, in textView: NSTextView, line: Int? = nil, scroll: Bool) -> Int {
        let string = textView.string
        let runs = pattern.runs(in: string, limit: 2000), ranges = runs.map(\.range)
        let full = NSRange(location: 0, length: (string as NSString).length)

        if let layout = textView.textLayoutManager, let content = layout.textContentManager {
            layout.removeRenderingAttribute(.backgroundColor, for: layout.documentRange)
            for (range, term) in runs {
                if let textRange = textRange(range, in: content) {
                    layout.addRenderingAttribute(.backgroundColor, value: color(ofTerm: term), for: textRange)
                }
            }
        } else if let layout = textView.layoutManager {
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: full)
            for (range, term) in runs {
                layout.addTemporaryAttribute(.backgroundColor, value: color(ofTerm: term), forCharacterRange: range)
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

    /// Marks a range as if it had been searched for.
    static func mark(_ range: NSRange, in textView: NSTextView, alpha: CGFloat = 1) {
        let color = color.withAlphaComponent(color.alphaComponent * alpha)
        if let layout = textView.textLayoutManager, let content = layout.textContentManager {
            if let range = textRange(range, in: content) { layout.addRenderingAttribute(.backgroundColor, value: color, for: range) }
        } else {
            textView.layoutManager?.addTemporaryAttribute(.backgroundColor, value: color, forCharacterRange: range)
        }
        redraw(textView)
    }

    /// Marks a range for a moment. `done` puts back what was highlighted before.
    static func flash(_ range: NSRange, in textView: NSTextView, then done: @escaping @MainActor () -> Void) {
        let length = (textView.string as NSString).length
        mark(range, in: textView)
        let hold = 1.5, steps = 6
        for step in 1...steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + hold + Double(step) * 0.05) { [weak textView] in
                MainActor.assumeIsolated {
                    guard let textView, step < steps else { done(); return }
                    // Not if its text changed.
                    if (textView.string as NSString).length == length { mark(range, in: textView, alpha: 1 - CGFloat(step) / CGFloat(steps)) }
                }
            }
        }
    }

    /// Scrolls so the range's line sits mid-window. TextKit 2 lays text out
    /// lazily, so lay out up to the range first to get its real position.
    private static func center(_ range: NSRange, in textView: NSTextView) -> Bool {
        scroll(range, in: textView, toFraction: 0.5)
    }

    /// Scrolls so the range's line sits at `fraction` of the visible height
    /// (0 top, 0.5 middle). False if it can't be laid out.
    @discardableResult
    static func scroll(_ range: NSRange, in textView: NSTextView, toFraction fraction: Double) -> Bool {
        guard let rect = lineRect(range, in: textView),
              let scrollView = textView.enclosingScrollView, let document = scrollView.documentView else { return false }
        // TextKit 2 grows a plain text view only as it lays text out, so
        // right after loading it's about a screen tall and the scroll would
        // be clamped to the top. (The markdown editor sizes its own document.)
        if document === textView, rect.maxY + scrollView.contentView.bounds.height > textView.frame.height {
            textView.sizeToFit()
        }
        let clip = scrollView.contentView
        measure(textView, toShow: textView.convert(rect, to: document).midY - clip.bounds.height * fraction)
        let inDocument = textView.convert(rect, to: document)
        let y = max(0, min(inDocument.midY - clip.bounds.height * fraction, document.frame.height - clip.bounds.height))
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
        scrollView.reflectScrolledClipView(clip)
        return true
    }

    /// How far down the visible part of the text the caret's line is (0 top,
    /// 1 bottom); nil if it's scrolled out of sight.
    static func visibleCaretFraction(in textView: NSTextView) -> Double? {
        guard let clip = textView.enclosingScrollView?.contentView, let document = clip.documentView,
              let rect = caretLineRect(in: textView) else { return nil }
        let y = textView.convert(rect, to: document).midY - clip.bounds.minY
        return y >= 0 && y <= clip.bounds.height ? y / clip.bounds.height : nil
    }

    private static func caretLineRect(in textView: NSTextView) -> NSRect? {
        let location = textView.selectedRange().location
        let text = textView.string as NSString
        if let rect = lineRect(NSRange(location: location, length: 0), in: textView) { return rect }
        // Nothing is laid out after the last character: the caret is on its
        // line, or below it after a line break.
        guard location == text.length, location > 0,
              let last = lineRect(NSRange(location: location - 1, length: 0), in: textView) else { return nil }
        return text.character(at: location - 1) == 0x0A ? last.offsetBy(dx: 0, dy: last.height) : last
    }

    /// The caret and its height in the view, or if it's out of sight the
    /// line at the top: where to go to see the same part of the note again.
    /// Nil at the start of the note, where it opens anyway.
    static func place(in textView: NSTextView) -> SavedLayout.Place? {
        if let fraction = visibleCaretFraction(in: textView) {
            let caret = TextCaret.of(textView)
            return .init(line: caret.line, column: caret.byteColumn, fraction: fraction)
        }
        guard textView.window != nil, let clip = textView.enclosingScrollView?.contentView, clip.bounds.height > 0,
              clip.bounds.minY > 1 else { return nil }
        let top = textView.convert(NSPoint(x: clip.bounds.midX, y: clip.bounds.minY + 4), from: clip)
        let text = textView.string as NSString
        let index = min(character(at: top, in: textView), text.length)
        var line = 0
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.lineRange(for: NSRange(location: index, length: 0)).location),
                                 options: [.byLines, .substringNotRequired]) { _, _, _, _ in line += 1 }
        return .init(line: line, column: 0, fraction: 0.02)
    }

    /// The character at a point in the text view, also while that's hidden:
    /// then AppKit says it's the last one, wherever the point is.
    static func character(at point: NSPoint, in textView: NSTextView) -> Int {
        guard textView.isHiddenOrHasHiddenAncestor, let layout = textView.textLayoutManager, let content = layout.textContentManager else {
            return textView.characterIndexForInsertion(at: point)
        }
        let origin = textView.textContainerOrigin
        let inText = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        guard let fragment = layout.textLayoutFragment(for: inText) else { return inText.y <= 0 ? 0 : (textView.string as NSString).length }
        let start = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        let y = inText.y - fragment.layoutFragmentFrame.minY
        let line = fragment.textLineFragments.last { $0.typographicBounds.minY <= y }
        return start + (line?.characterRange.location ?? 0)
    }

    /// Exactly how a note was left: what's selected, the character at the top
    /// of the view, and how far its line is from the edge.
    struct Spot {
        var selection: NSRange
        var top: Int
        var offset: CGFloat
    }

    static func spot(in textView: NSTextView) -> Spot? {
        guard let clip = textView.enclosingScrollView?.contentView, let document = clip.documentView, clip.bounds.height > 0 else { return nil }
        let y = textView.convert(clip.bounds.origin, from: document).y
        let top = character(at: NSPoint(x: textView.textContainerOrigin.x + 1, y: y + 1), in: textView)
        let line = lineRect(NSRange(location: top, length: 0), in: textView).map { textView.convert($0, to: document).minY } ?? clip.bounds.minY
        return Spot(selection: textView.selectedRange(), top: top, offset: line - clip.bounds.minY)
    }

    static func go(to spot: Spot, in textView: NSTextView) {
        let length = (textView.string as NSString).length
        let start = min(spot.selection.location, length)
        textView.setSelectedRange(NSRange(location: start, length: min(spot.selection.length, length - start)))
        // As in `place`.
        redraw(textView)
        guard let scrollView = textView.enclosingScrollView, let document = scrollView.documentView,
              let rect = lineRect(NSRange(location: min(spot.top, length), length: 0), in: textView) else { return }
        let clip = scrollView.contentView
        if document === textView, rect.maxY + clip.bounds.height > textView.frame.height { textView.sizeToFit() }
        let insets = scrollView.contentInsets
        measure(textView, toShow: textView.convert(rect, to: document).minY - spot.offset)
        let y = textView.convert(rect, to: document).minY - spot.offset
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(-insets.top, min(y, document.frame.height - clip.bounds.height))))
        scrollView.reflectScrolledClipView(clip)
    }

    /// The Markdown editor's document is as tall as TextKit guessed when it was
    /// last measured, which after the note is styled out of sight can be far
    /// too low. Measures it again if it's to be scrolled further than it goes.
    static func measure(_ textView: NSTextView, toShow y: CGFloat) {
        guard let clip = textView.enclosingScrollView?.contentView, let document = clip.documentView, document !== textView,
              y > document.frame.height - clip.bounds.height + 0.5 else { return }
        // The engine does when its viewport changes.
        NotificationCenter.default.post(name: NSView.frameDidChangeNotification, object: clip)
    }

    /// Where a range's first line is in the text view, once everything up to
    /// it is laid out. (In TextKit 2, the paragraph it's in; `roughly` leaves
    /// out what's before it, which is fast, and puts it where that's guessed
    /// to end.)
    static func lineRect(_ range: NSRange, in textView: NSTextView, roughly: Bool = false) -> NSRect? {
        let origin = textView.textContainerOrigin
        if let layout = textView.textLayoutManager, let content = layout.textContentManager {
            guard let textRange = textRange(range, in: content) else { return nil }
            layout.ensureLayout(for: roughly ? textRange : NSTextRange(location: layout.documentRange.location, end: textRange.endLocation) ?? textRange)
            return layout.textLayoutFragment(for: textRange.location)?.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
        }
        guard let layout = textView.layoutManager, let length = textView.textStorage?.length, range.upperBound <= length else { return nil }
        layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: range.upperBound))
        let glyph = layout.glyphIndexForCharacter(at: range.location)
        let rect = glyph < layout.numberOfGlyphs ? layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil) : layout.extraLineFragmentRect
        return rect.offsetBy(dx: origin.x, dy: origin.y)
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
        var count = 0
        guard let layout = textView.textLayoutManager else {
            guard let layout = textView.layoutManager, let length = textView.textStorage?.length else { return -1 }
            var location = 0
            while location < length {
                var run = NSRange()
                if layout.temporaryAttribute(.backgroundColor, atCharacterIndex: location, effectiveRange: &run) != nil { count += 1 }
                location = max(location + 1, run.upperBound)
            }
            return count
        }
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
