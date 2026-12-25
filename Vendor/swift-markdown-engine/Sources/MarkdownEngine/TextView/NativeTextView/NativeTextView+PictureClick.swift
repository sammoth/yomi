//
//  NativeTextView+PictureClick.swift
//  MarkdownEngine
//
//  Added by Yomi: tells the embedder when a picture is double-clicked.
//

import AppKit

extension NativeTextView {
    /// Whether the click is dealt with. The first click of two shows the
    /// picture's source, as any click does; the second puts the selection back
    /// where it was, and so the picture.
    func openPictureIfDoubleClicked(event: NSEvent) -> Bool {
        guard let coordinator = delegate as? NativeTextViewCoordinator else { return false }
        if event.clickCount == 2, let clicked = coordinator.clickedPicture {
            coordinator.clickedPicture = nil
            guard coordinator.onDoubleClickPicture?(clicked.location, event) == true else { return false }
            let length = (string as NSString).length
            let start = min(clicked.selection.location, length)
            setSelectedRange(NSRange(location: start, length: min(clicked.selection.length, length - start)))
            return true
        }
        coordinator.clickedPicture = event.clickCount == 1
            ? picture(at: convert(event.locationInWindow, from: nil)).map { ($0, selectedRange()) }
            : nil
        return false
    }

    /// The character that a picture at a point in the view stands for.
    func picture(at point: NSPoint) -> Int? {
        guard let layout = textLayoutManager, let content = textContentStorage, let storage = textStorage else { return nil }
        let point = CGPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        guard let fragment = layout.textLayoutFragment(for: point), let range = fragment.textElement?.elementRange else { return nil }
        let start = content.offset(from: content.documentRange.location, to: range.location)
        let length = min(content.offset(from: range.location, to: range.endLocation), storage.length - start)
        guard start != NSNotFound, length > 0 else { return nil }
        var found: Int?
        storage.enumerateAttribute(.latexIsBlock, in: NSRange(location: start, length: length)) { value, range, stop in
            guard value as? Bool == true, let bounds = storage.attribute(.latexBounds, at: range.location, effectiveRange: nil) as? NSValue else { return }
            let x = point.x - fragment.layoutFragmentFrame.minX
            let left = min(0, bounds.rectValue.minX)
            if x >= left, x <= left + bounds.rectValue.width { found = range.location }
            stop.pointee = true
        }
        return found
    }
}
