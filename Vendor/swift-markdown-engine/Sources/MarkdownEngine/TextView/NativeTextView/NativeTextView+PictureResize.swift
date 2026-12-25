//
//  NativeTextView+PictureResize.swift
//  MarkdownEngine
//
//  Added by Yomi: how wide embedded images can be, and dragging their edge.
//

import AppKit

extension NativeTextView {
    /// The most an image can take up, where the text is `column` wide.
    func widestPicture(inColumn column: CGFloat) -> CGFloat {
        guard configuration.imageEmbed.extendsPastReadingColumn, configuration.readingWidth != nil,
              let clip = enclosingScrollView?.contentView else { return column }
        return max(column, (clip.bounds.width - 2 * configuration.textInsets.horizontal).rounded(.down))
    }

    /// The image whose right edge is at a point in the view.
    func pictureEdge(at point: NSPoint) -> (index: Int, frame: NSRect, naturalWidth: CGFloat)? {
        guard isEditable, (delegate as? NativeTextViewCoordinator)?.onResizePicture != nil,
              let layout = textLayoutManager, let content = textContentStorage, let storage = textStorage else { return nil }
        let origin = textContainerOrigin
        guard let fragment = layout.textLayoutFragment(for: CGPoint(x: point.x - origin.x, y: point.y - origin.y)) as? MarkdownTextLayoutFragment,
              let range = fragment.textElement?.elementRange else { return nil }
        let start = content.offset(from: content.documentRange.location, to: range.location)
        let length = min(content.offset(from: range.location, to: range.endLocation), storage.length - start)
        guard start != NSNotFound, length > 0,
              let frame = fragment.blockImageRects(at: fragment.layoutFragmentFrame.origin).first?.offsetBy(dx: origin.x, dy: origin.y),
              abs(point.x - frame.maxX) <= 10, point.y >= frame.minY, point.y <= frame.maxY else { return nil }
        var found: (Int, NSRect, CGFloat)?
        storage.enumerateAttribute(.imageNaturalWidth, in: NSRange(location: start, length: length)) { value, range, stop in
            guard let width = value as? CGFloat else { return }
            found = (range.location, frame, width)
            stop.pointee = true
        }
        return found
    }

    /// Follows the mouse from the edge of an image until it's let go. False if
    /// it isn't on one.
    func resizePictureIfOnEdge(event: NSEvent) -> Bool {
        guard event.clickCount == 1, let window, let container = textContainer, let host = superview,
              let (index, frame, naturalWidth) = pictureEdge(at: convert(event.locationInWindow, from: nil)) else { return false }
        let left = textContainerOrigin.x + container.lineFragmentPadding
        let column = container.size.width - 2 * container.lineFragmentPadding
        let limit = widestPicture(inColumn: column), smallest = min(configuration.imageEmbed.minimumWidth, limit)
        // Where on the edge the mouse has it.
        let grip = convert(event.locationInWindow, from: nil).x - frame.maxX
        var width = frame.width
        var outline: PictureOutline?
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { break }
            NSCursor.resizeLeftRight.set()
            let reach = convert(next.locationInWindow, from: nil).x - grip - left
            // Past the text it grows to both sides.
            width = min(max(reach <= column ? reach : 2 * reach - column, smallest), limit).rounded()
            let shown = NSRect(x: left + min(0, (column - width) / 2), y: frame.minY, width: width, height: frame.height * width / frame.width)
            let outline = outline ?? { let view = PictureOutline(); host.addSubview(view); outline = view; return view }()
            outline.frame = convert(shown, to: host)
            outline.text = "\(Int(width)) pt \u{00B7} \(Int((width / naturalWidth * 100).rounded()))%"
        }
        outline?.removeFromSuperview()
        if outline == nil {
            // Only a click, as anywhere else on it.
            window.makeFirstResponder(self)
            setSelectedRange(NSRange(location: index, length: 0))
        } else if abs(width - frame.width) >= 1 {
            (delegate as? NativeTextViewCoordinator)?.onResizePicture?(index, width)
        }
        return true
    }
}

/// How large an image will be when the mouse is let go.
private final class PictureOutline: NSView {
    var text = "" { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.withAlphaComponent(0.15).setFill()
        bounds.fill()
        NSColor.controlAccentColor.setStroke()
        let edge = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
        edge.lineWidth = 2
        edge.stroke()
        let label = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white])
        let size = label.size()
        let box = NSRect(x: max(4, bounds.maxX - size.width - 20), y: 8, width: size.width + 12, height: size.height + 6)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
        label.draw(at: NSPoint(x: box.minX + 6, y: box.minY + 3))
    }
}

/// The text of an editor as the note has it, with the ends of links that it hides.
public enum StoredText {
    @MainActor
    public static func of(_ range: NSRange, in textView: NSTextView) -> String? {
        (textView as? NativeTextView)?.storageMarkdown(in: range)
    }

    /// As one step to undo.
    @MainActor
    public static func replace(_ range: NSRange, in textView: NSTextView, with text: String, actionName: String) {
        (textView as? NativeTextView)?.insertStorageMarkdown(text, replacing: range, actionName: actionName)
    }
}
