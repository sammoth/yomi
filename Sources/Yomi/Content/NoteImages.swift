import AppKit
import MarkdownEngine
import YomiCore

/// The images in a note: looking at them, their size, and pasting them.
extension MarkdownEditorController {
    private var textView: NSTextView? { isViewLoaded ? SearchHighlight.findTextView(in: view) : nil }

    /// The images in the note that are files here, as numbered in it.
    private func images(in textView: NSTextView) -> [(number: Int, image: NoteImage, file: URL)] {
        NoteImage.all(in: textView.string).enumerated().compactMap { number, image in
            guard let file = model.imageFile(for: image.target), NoteKind(url: file) == .image else { return nil }
            return (number, image, file)
        }
    }

    /// The one at a character, or else the only one on its line.
    private func image(at index: Int, in textView: NSTextView) -> (number: Int, image: NoteImage, file: URL)? {
        let text = textView.string as NSString
        guard index <= text.length else { return nil }
        let line = text.lineRange(for: NSRange(location: index, length: 0))
        // Most lines have none.
        guard text.range(of: "![", range: line).location != NSNotFound else { return nil }
        let onLine = images(in: textView).filter { NSIntersectionRange($0.image.range, line).length > 0 }
        return onLine.first { NSLocationInRange(index, $0.image.range) } ?? (onLine.count == 1 ? onLine[0] : nil)
    }

    // MARK: Looking at them

    /// False if there's none there.
    func viewImage(at index: Int, inNewTab: Bool) -> Bool {
        guard let textView, let found = image(at: index, in: textView) else { return false }
        if inNewTab {
            model.onOpenFile?(found.file)
        } else {
            let all = images(in: textView).filter { ImageController.canShow($0.file) }
            guard let at = all.firstIndex(where: { $0.number == found.number }) else { return false }
            model.onViewImages?(all.map(\.file), at)
        }
        return true
    }

    /// Whether the caret is on an image.
    var isAtImage: Bool { textView.map { image(at: $0.selectedRange().location, in: $0) != nil } ?? false }

    func viewImageAtCaret() {
        guard let textView, viewImage(at: textView.selectedRange().location, inNewTab: false) else { return NSSound.beep() }
    }

    func addImageItems(to menu: NSMenu, for event: NSEvent?) {
        guard let textView, let event, event.window === textView.window else { return }
        let index = textView.characterIndexForInsertion(at: textView.convert(event.locationInWindow, from: nil))
        guard let found = image(at: index, in: textView) else { return }
        var items: [NSMenuItem] = [
            ActionMenuItem("View Image") { [weak self] in MainActor.assumeIsolated { _ = self?.viewImage(at: index, inNewTab: false) } },
            ActionMenuItem("Open in New Tab") { [weak self] in MainActor.assumeIsolated { _ = self?.viewImage(at: index, inNewTab: true) } },
            ActionMenuItem("Copy Image") { MainActor.assumeIsolated { copyImage(found.file) } },
            ActionMenuItem("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([found.file]) },
        ]
        if textView.isEditable, let sizes = sizeMenu(for: found, in: textView) {
            let item = NSMenuItem(title: "Image Size", action: nil, keyEquivalent: "")
            item.submenu = sizes
            items.append(item)
        }
        items.append(.separator())
        for (i, item) in items.enumerated() { menu.insertItem(item, at: i) }
    }

    // MARK: Size

    private func naturalWidth(of file: URL) -> Double? {
        guard let image = NSImage(contentsOf: file) else { return nil }
        let width = PictureSize.natural(of: image, scale: PictureSize.screenScale).width
        return width > 0 ? width : nil
    }

    /// As the note has it: the editor hides that of `![[name|600]]`.
    private func width(of image: NoteImage, in textView: NSTextView) -> Double? {
        StoredText.of(image.range, in: textView).flatMap { NoteImage.all(in: $0).first?.width }
    }

    private func sizeMenu(for found: (number: Int, image: NoteImage, file: URL), in textView: NSTextView) -> NSMenu? {
        guard let natural = naturalWidth(of: found.file) else { return nil }
        let set = width(of: found.image, in: textView)
        let column = Double(textView.textContainer?.size.width ?? 0)
        let menu = NSMenu()
        func add(_ title: String, _ width: Double?) {
            let isOn = width == set || (width ?? natural).rounded() == (set ?? natural).rounded()
            menu.addItem(ActionMenuItem(title, isOn: isOn) { [weak self] in
                MainActor.assumeIsolated { self?.setWidths([found.number: width], actionName: "Image Size") }
            })
        }
        add("Actual Size", nil)
        add("75%", natural * 0.75)
        add("50%", natural * 0.5)
        if column > 0, natural > column { add("Fit Column", column) }
        if images(in: textView).count > 1 {
            menu.addItem(.separator())
            let scale = min(set ?? natural, Double(widestImage)) / natural
            menu.addItem(ActionMenuItem("Use This Scale for All Images in Note (\(Int((scale * 100).rounded()))%)") { [weak self] in
                MainActor.assumeIsolated { self?.useScale(scale) }
            })
        }
        return menu
    }

    /// So text in all the screenshots is equally large.
    private func useScale(_ scale: Double) {
        guard let textView else { return }
        var widths: [Int: Double?] = [:]
        for (number, _, file) in images(in: textView) {
            guard let natural = naturalWidth(of: file) else { continue }
            widths[number] = .some(abs(scale - 1) < 0.005 ? nil : natural * scale)
        }
        setWidths(widths, actionName: "Image Sizes")
    }

    /// The edge of an image was dragged.
    func resizeImage(at index: Int, to width: CGFloat) {
        guard let textView, let found = image(at: index, in: textView) else { return }
        setWidths([found.number: Double(width)], actionName: "Image Size")
    }

    /// By the images' number in the note. One step to undo.
    private func setWidths(_ widths: [Int: Double?], actionName: String) {
        guard let textView, textView.isEditable else { return }
        let changed = NoteImage.all(in: textView.string).enumerated().filter { widths.keys.contains($0.offset) }
        guard let first = changed.first, let last = changed.last else { return }
        let range = NSRange(location: first.element.range.location, length: last.element.range.upperBound - first.element.range.location)
        guard let old = StoredText.of(range, in: textView) else { return }
        let inRange = Dictionary(uniqueKeysWithValues: changed.map { ($0.offset - first.offset, widths[$0.offset]!) })
        replace(range, old, with: NoteImage.setting(inRange, in: old), in: textView, actionName: actionName)
    }

    private func replace(_ range: NSRange, _ old: String, with new: String, in textView: NSTextView, actionName: String) {
        guard new != old else { return }
        let shown = MarkdownDisplay.shared.rawSource ? new : WikiLinkService.makeDisplayState(from: new).display
        let before = textView.string
        if (before as NSString).substring(with: range) == shown {
            return setHiddenEnds(range, to: new, insteadOf: old, in: textView, actionName: actionName)
        }
        let selection = textView.selectedRange()
        keepingTop(of: textView) {
            StoredText.replace(range, in: textView, with: new, actionName: actionName)
            textView.setSelectedRange(TextChange.between(before, textView.string)?.map(selection) ?? selection)
        }
    }

    /// The width of `![[name|600]]` isn't in the editor's text, whose own undo
    /// would find nothing changed.
    private func setHiddenEnds(_ range: NSRange, to new: String, insteadOf old: String, in textView: NSTextView, actionName: String) {
        guard let storage = textView.textStorage, NSMaxRange(range) <= storage.length else { return }
        let url = model.url
        let ends = NoteImage.all(in: storage.attributedSubstring(from: range).string)
        for (shown, stored) in zip(ends, NoteImage.all(in: new)) where shown.isEmbed {
            let end = (new as NSString).substring(with: stored.range).dropFirst(3).dropLast(2).split(separator: "|", maxSplits: 1).dropFirst().first
            let name = NSRange(location: range.location + shown.range.location + 3, length: shown.range.length - 5)
            if let end { storage.addAttribute(.wikiLinkID, value: String(end), range: name) } else { storage.removeAttribute(.wikiLinkID, range: name) }
        }
        let undoManager = textView.undoManager
        undoManager?.registerUndo(withTarget: self) { [weak textView] controller in
            guard let textView, controller.model.url == url else { return }
            controller.setHiddenEnds(range, to: old, insteadOf: new, in: textView, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        // Before the editor is told: what an undo leaves is looked up in there.
        if let text = StoredText.of(NSRange(location: 0, length: storage.length), in: textView) {
            model.linkEnds.remember(text)
            model.text = text
        }
        styleAgain()
    }

    // MARK: Pasting

    /// The markdown for an image on the clipboard, put beside the note. Nil if
    /// there's something else.
    func markdownForPastedImage() -> String? {
        guard let url = model.url else { return nil }
        switch ClipboardNote.picture() {
        case .image(let data, let type):
            return model.attaching { workspace in
                let folder = url.deletingLastPathComponent()
                return MarkdownLink.image(try workspace.attach(data, named: "\(ClipboardNote.name()).\(type)", in: folder), from: folder)
            }.map { $0 + "\n" }
        case .files(let files) where files.allSatisfy({ NoteKind(url: $0) == .image }):
            return model.markdown(for: files).map { $0 + "\n" }
        default: return nil
        }
    }
}
