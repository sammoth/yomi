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
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            MainActor.assumeIsolated { prepare(for: event) }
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
        let text = textView.string as NSString
        return text.substring(to: min(pressed.index, text.length)).utf16.reduce(0) { $1 == 10 ? $0 + 1 : $0 }
    }

    private static func prepare(for event: NSEvent) {
        pressed = nil
        guard let content = event.window?.contentView, let frame = content.superview,
              let textView = frame.hitTest(frame.convert(event.locationInWindow, from: nil)) as? NSTextView,
              textView.delegate is NativeTextViewCoordinator, let storage = textView.textStorage else { return }
        let index = textView.characterIndexForInsertion(at: textView.convert(event.locationInWindow, from: nil))
        pressed = (Weak(view: textView), index)
        // It's the one after, for a click on a character's right half.
        for index in [index, index - 1] where storage.length > index && index >= 0 {
            var range = NSRange()
            guard let url = storage.attribute(.link, at: index, longestEffectiveRange: &range, in: NSRange(location: 0, length: storage.length)) as? URL,
                  url.scheme == "https", let destination = MarkdownLink.destination(after: NSMaxRange(range), in: storage.string as NSString),
                  !destination.contains("://") else { continue }
            storage.addAttribute(.link, value: prefix + destination, range: range)
        }
    }
}
