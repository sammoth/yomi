import AppKit
import YomiCore

/// Text dragged from one note into another, a markdown one: asks whether it's
/// to be a link to the passage, a quote with a link, or just the text.
///
/// The engine's text view takes drags itself, and can't be subclassed, so its
/// methods are wrapped. All other drags go on to them.
@MainActor
enum PassageDrop {
    enum Kind: String, CaseIterable {
        case link, quote, text
        var title: String {
            switch self {
            case .link: "Link"
            case .quote: "Quote with Link"
            case .text: "Text Only"
            }
        }
    }

    private static var wrapped: Set<ObjectIdentifier> = []

    static func start(for textView: NSTextView) {
        let type: AnyClass = Swift.type(of: textView)
        guard wrapped.insert(ObjectIdentifier(type)).inserted else { return }
        for selector in [#selector(NSTextView.draggingEntered(_:)), #selector(NSTextView.draggingUpdated(_:))] {
            wrap(type, selector) { original in
                typealias Original = @convention(c) (NSTextView, Selector, NSDraggingInfo) -> UInt
                let original = unsafeBitCast(original, to: Original.self)
                let block: @convention(block) (NSTextView, NSDraggingInfo) -> UInt = { textView, drag in
                    // This also shows where it would go.
                    let operation = original(textView, selector, drag)
                    return MainActor.assumeIsolated {
                        guard operation != 0, source(of: drag, over: textView) != nil else { return operation }
                        // Never a move: that would take it out of the other note.
                        return drag.draggingSourceOperationMask.intersection(.copy).rawValue
                    }
                }
                return block
            }
        }
        let selector = #selector(NSTextView.performDragOperation(_:))
        wrap(type, selector) { original in
            typealias Original = @convention(c) (NSTextView, Selector, NSDraggingInfo) -> Bool
            let original = unsafeBitCast(original, to: Original.self)
            let block: @convention(block) (NSTextView, NSDraggingInfo) -> Bool = { textView, drag in
                let isTaken = MainActor.assumeIsolated { drop(drag, on: textView) }
                return isTaken || original(textView, selector, drag)
            }
            return block
        }
    }

    private static func wrap(_ type: AnyClass, _ selector: Selector, _ block: (IMP) -> Any) {
        guard let method = class_getInstanceMethod(type, selector) else { return }
        let new = imp_implementationWithBlock(block(method_getImplementation(method)))
        // Only this class's, if it's inherited.
        if !class_addMethod(type, selector, new, method_getTypeEncoding(method)) { method_setImplementation(method, new) }
    }

    /// The tab the text comes from, if that's another note.
    private static func source(of drag: NSDraggingInfo, over textView: NSTextView) -> ContentViewController? {
        guard let from = drag.draggingSource as? NSTextView, from !== textView, textView.isEditable,
              let source = ContentViewController.holding(from), source.hasPassage,
              let target = ContentViewController.holding(textView)?.fileURL, source.fileURL != target else { return nil }
        return source
    }

    private static func drop(_ drag: NSDraggingInfo, on textView: NSTextView) -> Bool {
        guard let passage = source(of: drag, over: textView)?.passage, let target = ContentViewController.holding(textView)?.fileURL else { return false }
        textView.draggingExited(drag)
        let point = textView.convert(drag.draggingLocation, from: nil)
        let index = textView.characterIndexForInsertion(at: point)
        // A copy: the view's own changes along with it.
        var text = textView.string
        text.makeContiguousUTF8()
        // After the drag, or the menu would hold it up.
        DispatchQueue.main.async { [weak textView, text] in
            guard let textView, textView.string == text else { return }
            NSApp.activate()
            textView.window?.makeKeyAndOrderFront(nil)
            textView.window?.makeFirstResponder(textView)
            let selection = textView.selectedRange()
            // Shows where it goes.
            textView.setSelectedRange(NSRange(location: index, length: 0))
            choose(Kind.allCases, textView, point) { [weak textView] kind in
                guard let textView, textView.string == text else { return }
                insert(passage, as: kind, at: index, in: textView, of: target, keeping: selection)
            }
        }
        return true
    }

    /// Asks which it's to be; `done` isn't called if it's none. The first is
    /// right under the pointer. (Replaced in tests.)
    static var choose: (_ kinds: [Kind], _ textView: NSTextView, _ point: NSPoint, _ done: @escaping (Kind) -> Void) -> Void = { kinds, textView, point, done in
        let menu = NSMenu()
        for kind in kinds { menu.addItem(ActionMenuItem(kind.title) { done(kind) }) }
        menu.popUp(positioning: menu.items.first, at: point, in: textView)
    }

    private static func insert(_ passage: Passage, as kind: Kind, at index: Int, in textView: NSTextView, of target: URL, keeping selection: NSRange) {
        let path = MarkdownLink.relativePath(of: passage.url, from: target.deletingLastPathComponent())
        let text = textView.string as NSString
        let (index, new) = switch kind {
        case .link: MarkdownLink.inline(passage.link(path: path), at: index, in: text)
        case .quote: MarkdownLink.block(passage.quote(path: path), at: index, in: text)
        case .text: (index: index, text: passage.text)
        }
        let range = NSRange(location: index, length: 0)
        let change = TextChange(range: range, replacement: new)
        textView.breakUndoCoalescing()
        guard textView.shouldChangeText(in: range, replacementString: new) else { return }
        textView.textStorage?.replaceCharacters(in: range, with: new)
        textView.didChangeText()
        textView.undoManager?.setActionName("Drop")
        textView.breakUndoCoalescing()
        // Beside a link the caret would show its path.
        textView.setSelectedRange(change.map(selection))
    }
}
