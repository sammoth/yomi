import AppKit
import MarkdownEngine
import YomiCore

/// Clicks on `[text](path)` in the markdown editor. The engine takes every
/// path for a web address (`https://Other%20note.md`), so before it sees a
/// click on one, the link is changed to one it hands to Yomi.
@MainActor
enum PathLinks {
    /// Starts a link that's a path, or anything else without `://`, as written.
    private static let prefix = "yomi-path:"
    private static var monitor: Any?
    /// Where the mouse last went down in a note.
    private static var pressed: (textView: Weak, index: Int)?
    private struct Weak { weak var view: NSTextView? }

    static func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            MainActor.assumeIsolated {
                menuEvent = event
                if event.type == .leftMouseDown { prepare(for: event) }
            }
            return event
        }
    }

    /// What's written in the parentheses, if a link the engine reports is one
    /// of these.
    static func destination(of link: String) -> String? { link.hasPrefix(prefix) ? String(link.dropFirst(prefix.count)) : nil }

    /// The line of the link that was just clicked in a note, counted from 0.
    static func takeClickedLine(in textView: NSTextView?) -> Int? {
        defer { pressed = nil }
        guard let textView, let pressed, pressed.textView.view === textView else { return nil }
        return line(of: pressed.index, in: textView)
    }

    private static func line(of index: Int, in textView: NSTextView) -> Int {
        let text = textView.string as NSString
        return text.substring(to: min(index, text.length)).utf16.reduce(0) { $1 == 10 ? $0 + 1 : $0 }
    }

    private static func textView(at event: NSEvent) -> NSTextView? {
        guard let content = event.window?.contentView, let frame = content.superview else { return nil }
        return frame.hitTest(frame.convert(event.locationInWindow, from: nil)) as? NSTextView
    }

    /// The path a link the engine took for a web address was written as.
    private static func path(of link: Any, _ range: NSRange, in storage: NSTextStorage) -> String? {
        guard let url = link as? URL, url.scheme == "https", let destination = MarkdownLink.destination(after: NSMaxRange(range), in: storage.string as NSString),
              !destination.contains("://") else { return nil }
        return destination
    }

    private static func prepare(for event: NSEvent) {
        pressed = nil
        guard let textView = textView(at: event), textView.delegate is NativeTextViewCoordinator, let storage = textView.textStorage else { return }
        let index = textView.characterIndexForInsertion(at: textView.convert(event.locationInWindow, from: nil))
        pressed = (Weak(view: textView), index)
        // It's the one after, for a click on a character's right half.
        for index in [index, index - 1] where storage.length > index && index >= 0 {
            var range = NSRange()
            guard let link = storage.attribute(.link, at: index, longestEffectiveRange: &range, in: NSRange(location: 0, length: storage.length)),
                  let path = path(of: link, range, in: storage) else { continue }
            storage.addAttribute(.link, value: prefix + path, range: range)
        }
    }

    // MARK: Opening elsewhere

    /// The link under the mouse, as the engine would report it.
    static func openTarget(at event: NSEvent, in textView: NSTextView) -> OpenTarget? {
        guard let (link, range) = link(at: event, in: textView), let model = model(of: textView) else { return nil }
        let line = line(of: range.location, in: textView)
        var target = OpenTarget(id: [ObjectIdentifier(textView), range] as [AnyHashable], open: { model.onOpenLink?(link, $0, line) })
        if model.opensLink?(link) == true { target.preview = { model.onPreviewLink?(link, $0) } }
        return target
    }

    /// The last click for a menu. The engine doesn't say where its menu is for.
    static var menuEvent: NSEvent?

    static func addItems(to menu: NSMenu) {
        guard let event = menuEvent else { return }
        menuEvent = nil
        guard let textView = textView(at: event), let (link, _) = link(at: event, in: textView), model(of: textView)?.opensLink?(link) == true,
              let target = openTarget(at: event, in: textView) else { return }
        // macOS's own would open a path in the browser.
        if let own = menu.items.firstIndex(where: { $0.action == Selector(("_openLinkFromMenu:")) }) {
            menu.removeItem(at: own)
            if own < menu.numberOfItems, menu.items[own].hasSubmenu { menu.removeItem(at: own) }
            if own < menu.numberOfItems, menu.items[own].isSeparatorItem { menu.removeItem(at: own) }
        }
        menu.insertItem(.separator(), at: 0)
        menu.addOpenItems(at: 0, target.open)
        menu.insertItem(ActionMenuItem("Open Link") { MainActor.assumeIsolated { target.open(.currentTab) } }, at: 0)
    }

    private static func model(of textView: NSTextView) -> MarkdownEditorModel? {
        sequence(first: textView as NSResponder, next: \.nextResponder).lazy.compactMap { ($0 as? MarkdownEditorController)?.model }.first
    }

    private static func link(at event: NSEvent, in textView: NSTextView) -> (link: String, range: NSRange)? {
        guard textView.delegate is NativeTextViewCoordinator, let storage = textView.textStorage,
              let index = character(at: textView.convert(event.locationInWindow, from: nil), in: textView), index < storage.length else { return nil }
        var range = NSRange()
        guard let value = storage.attribute(.link, at: index, longestEffectiveRange: &range, in: NSRange(location: 0, length: storage.length)) else { return nil }
        if let path = path(of: value, range, in: storage) { return (prefix + path, range) }
        let link = WikiLinkService.resolveIdentifier(link: value, textView: textView, at: index) ?? (value as? URL)?.absoluteString
        return link.map { ($0, range) }
    }

    /// The character under a point, not just the nearest to it.
    private static func character(at point: NSPoint, in textView: NSTextView) -> Int? {
        let origin = textView.textContainerOrigin
        let point = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
        guard let layout = textView.textLayoutManager, let content = layout.textContentManager, let fragment = layout.textLayoutFragment(for: point) else { return nil }
        let inFragment = NSPoint(x: point.x - fragment.layoutFragmentFrame.minX, y: point.y - fragment.layoutFragmentFrame.minY)
        guard let line = fragment.textLineFragments.first(where: { $0.typographicBounds.contains(inFragment) }) else { return nil }
        let index = line.characterIndex(for: NSPoint(x: inFragment.x - line.typographicBounds.minX, y: inFragment.y - line.typographicBounds.minY))
        guard index >= 0 else { return nil }
        return content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location) + index
    }
}
