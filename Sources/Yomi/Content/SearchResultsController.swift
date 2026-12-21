import AppKit
import YomiCore

/// Every match of a search, in context, like Zed's project search: a header
/// per note, then each matching line with two lines either side. Clicking a
/// line opens the note there.
@MainActor
final class SearchResultsController: NSViewController, NoteContentController, NSTextViewDelegate {
    var fileURL: URL? { nil }
    /// Open a note at a zero-based line.
    var onOpen: ((URL, Int) -> Void)?

    private var textView: NSTextView!
    /// Click targets: link index → (file, line).
    private var targets: [(URL, Int)] = []

    static let context = 2
    static let maxFiles = 200
    static let maxLines = 3000

    override func loadView() {
        let scroll = NSTextView.scrollableTextView()
        textView = scroll.documentView as? NSTextView
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: 24, height: 20)
        textView.delegate = self
        // Lines are links for clicking, but shouldn't look like links.
        textView.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        view = scroll
    }

    func flush() {}
    func fileMayHaveChanged() {}

    func show(hits: [NoteSearch.Hit], terms: [String], snapshot: FolderSnapshot?) {
        _ = view
        targets = []
        let out = NSMutableAttributedString()
        let body = NSFont.systemFont(ofSize: 13)
        let gutterFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        let entries = Dictionary((snapshot?.entries ?? []).map { ($0.relativePath, $0) }, uniquingKeysWith: { a, _ in a })

        let matchTotal = hits.reduce(0) { $0 + $1.matchCount }
        let summary = hits.isEmpty
            ? "No matches for \(terms.map { "\u{201C}\($0)\u{201D}" }.joined(separator: " "))"
            : "\(matchTotal) \(matchTotal == 1 ? "match" : "matches") in \(hits.count) \(hits.count == 1 ? "note" : "notes")"
        out.append(NSAttributedString(string: summary + "\n\n", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor]))

        // Wrapped lines indent past the line numbers.
        let gutterWidth = ("00000   " as NSString).size(withAttributes: [.font: gutterFont]).width
        let rowStyle = NSMutableParagraphStyle()
        rowStyle.headIndent = gutterWidth
        rowStyle.lineSpacing = 2
        var linesShown = 0
        for hit in hits.prefix(Self.maxFiles) {
            guard let entry = entries[hit.relativePath], linesShown < Self.maxLines else { break }
            // Header: title, then path. Clicking it opens the note at its first match.
            let header = NSMutableAttributedString(string: entry.title, attributes: [
                .font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.labelColor])
            highlight(header, terms: terms)
            header.append(NSAttributedString(string: "   " + entry.relativePath, attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.tertiaryLabelColor]))
            header.addAttribute(.link, value: link(entry.url, hit.lines.first ?? 0), range: NSRange(location: 0, length: header.length))
            out.append(header)
            out.append(NSAttributedString(string: "\n", attributes: [.font: body]))

            let lines = (snapshot?.texts[hit.relativePath] ?? "").components(separatedBy: "\n")
            let matched = Set(hit.lines)
            var previousEnd = -1
            for group in Self.groups(hit.lines, lineCount: lines.count) {
                if previousEnd >= 0, group.lowerBound > previousEnd + 1 {
                    out.append(NSAttributedString(string: "       ⋯\n", attributes: [.font: gutterFont, .foregroundColor: NSColor.tertiaryLabelColor]))
                }
                for index in group {
                    let isMatch = matched.contains(index)
                    let gutter = String(index + 1).leftPadded(to: 5) + "   "
                    let lineText = String(lines[index].prefix(400))
                    let row = NSMutableAttributedString(string: gutter, attributes: [
                        .font: gutterFont, .foregroundColor: NSColor.tertiaryLabelColor])
                    let text = NSMutableAttributedString(string: lineText, attributes: [
                        .font: body, .foregroundColor: isMatch ? NSColor.labelColor : NSColor.secondaryLabelColor])
                    if isMatch { highlight(text, terms: terms) }
                    row.append(text)
                    row.addAttribute(.link, value: link(entry.url, index), range: NSRange(location: 0, length: row.length))
                    row.addAttribute(.paragraphStyle, value: rowStyle, range: NSRange(location: 0, length: row.length))
                    row.append(NSAttributedString(string: "\n", attributes: [.font: body]))
                    out.append(row)
                    linesShown += 1
                }
                previousEnd = group.upperBound
            }
            out.append(NSAttributedString(string: "\n", attributes: [.font: body]))
        }
        if hits.count > Self.maxFiles || linesShown >= Self.maxLines {
            out.append(NSAttributedString(string: "Showing the first results only.\n", attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]))
        }

        textView.textStorage?.setAttributedString(out)
        openAtTop.request(view as! NSScrollView)
    }

    private let openAtTop = PendingScrollToTop()

    func visibilityChanged(_ visible: Bool) {
        if visible { openAtTop.shown(view as! NSScrollView) }
    }

    /// Matching lines widened by the context, with overlapping windows merged.
    static func groups(_ lines: [Int], lineCount: Int) -> [ClosedRange<Int>] {
        var groups: [ClosedRange<Int>] = []
        for line in lines where line < lineCount {
            let window = max(0, line - context)...min(lineCount - 1, line + context)
            if let last = groups.last, window.lowerBound <= last.upperBound + 1 {
                groups[groups.count - 1] = last.lowerBound...max(last.upperBound, window.upperBound)
            } else {
                groups.append(window)
            }
        }
        return groups
    }

    private func highlight(_ text: NSMutableAttributedString, terms: [String]) {
        for range in NoteSearch.ranges(of: terms, in: text.string) {
            text.addAttributes([.backgroundColor: SearchHighlight.color, .foregroundColor: NSColor.black], range: range)
        }
    }

    private func link(_ url: URL, _ line: Int) -> String {
        targets.append((url, line))
        return "yomi-result:\(targets.count - 1)"
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        let string = (link as? String) ?? (link as? URL)?.absoluteString ?? ""
        guard string.hasPrefix("yomi-result:"), let index = Int(string.dropFirst("yomi-result:".count)),
              index < targets.count else { return false }
        onOpen?(targets[index].0, targets[index].1)
        return true
    }
}

private extension String {
    func leftPadded(to width: Int) -> String {
        count >= width ? self : String(repeating: " ", count: width - count) + self
    }
}
