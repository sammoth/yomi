//  From swift-markdown-engine 0.16.0 (HTMLToMarkdownConverter.swift, by Luca
//  Chen), where it isn't public. Apache License 2.0:
//  https://www.apache.org/licenses/LICENSE-2.0
//
//  Changed here: bold and italic by CSS, as Google Docs has them; spaces kept
//  outside `**`; no bold in headings; empty links dropped; fewer escapes; more
//  entities; `isFormatted`; line breaks in code, backticks around backticks,
//  paragraphs and tables in cells, `dt` and `dd`, whatever is in a script,
//  bold in italics, and a task under an item that isn't one.

import Foundation

/// Copied HTML as markdown: headings, bold and italic text, links, lists,
/// quotes, tables and code. It needn't be well formed, and everything else is
/// left out or becomes plain text.
public enum HTMLMarkdown {

    /// Whether there's something in it that plain text doesn't have. Not
    /// paragraphs or colours, or code on its own.
    public static func isFormatted(_ html: String) -> Bool {
        var sawTag = false
        func isFormatted(_ node: Node) -> Bool {
            switch node.name {
            case "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "li", "table", "blockquote": true
            case "a": node.attrs["href"]?.isEmpty == false && hasText(node)
            case "pre", "head", "style", "script", "title": false
            case "": false
            default: (isBold(node) || isItalic(node)) && hasText(node) || node.children.contains(where: isFormatted)
            }
        }
        return isFormatted(parse(html, sawTag: &sawTag))
    }

    private static func hasText(_ node: Node) -> Bool { rawText(node).contains { !$0.isWhitespace } }

    /// CSS wins over the tag: Google Docs has everything in a `<b>` that isn't.
    private static func isBold(_ node: Node) -> Bool {
        guard let weight = style(node, "font-weight") else { return node.name == "b" || node.name == "strong" }
        return weight.hasPrefix("bold") || (Int(weight).map { $0 >= 600 } ?? false)
    }

    private static func isItalic(_ node: Node) -> Bool {
        guard let style = style(node, "font-style") else { return node.name == "i" || node.name == "em" }
        return style.hasPrefix("italic")
    }

    private static func style(_ node: Node, _ property: String) -> String? {
        node.attrs["style"]?.split(separator: ";").lazy
            .map { $0.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces).lowercased() } }
            .last { $0.count == 2 && $0[0] == property }?[1]
    }

    /// `**` and such only work right against the text.
    private static func marked(_ inner: String, _ marker: String) -> String {
        let text = inner.htmlTrimmed
        guard !text.isEmpty, !text.contains("\n\n"), !isMarked(text, marker) else { return inner }
        let start = inner.prefix { $0.isWhitespace }, end = String(inner.reversed().prefix { $0.isWhitespace }.reversed())
        return start + marker + text + marker + end
    }

    private static func isMarked(_ text: String, _ marker: String) -> Bool {
        guard marker.first == "*" else { return text.hasPrefix(marker) && text.hasSuffix(marker) }
        // One is italic, two are bold, and three both.
        let count = min(text.prefix { $0 == "*" }.count, text.reversed().prefix { $0 == "*" }.count)
        return marker == "*" ? count % 2 == 1 : count >= 2
    }

    public static func markdown(from html: String) -> String? {
        var sawTag = false
        let root = parse(html, sawTag: &sawTag)
        guard sawTag else { return nil }
        let rendered = renderBlocks(root.children).htmlTrimmed
        return rendered.isEmpty ? nil : rendered
    }

    // MARK: - DOM

    private final class Node {
        let name: String            // "" for a text node, "#root" for the root
        var attrs: [String: String]
        var children: [Node] = []
        var text: String

        init(name: String, attrs: [String: String] = [:], text: String = "") {
            self.name = name
            self.attrs = attrs
            self.text = text
        }

        var isText: Bool { name.isEmpty }
    }

    private static let voidElements: Set<String> = [
        "br", "hr", "img", "input", "meta", "link", "source",
        "col", "area", "base", "wbr", "embed", "param", "track"
    ]

    // MARK: - Lenient parse

    private static func parse(_ html: String, sawTag: inout Bool) -> Node {
        let root = Node(name: "#root")
        var stack = [root]
        let chars = Array(html)
        let n = chars.count
        var i = 0

        func top() -> Node { stack[stack.count - 1] }
        func appendText(_ s: String) {
            if !s.isEmpty { top().children.append(Node(name: "", text: s)) }
        }

        while i < n {
            if chars[i] == "<" {
                // HTML comment: skip through "-->"
                if hasPrefix(chars, at: i, "<!--") {
                    var j = i + 4
                    while j + 2 < n, !(chars[j] == "-" && chars[j + 1] == "-" && chars[j + 2] == ">") {
                        j += 1
                    }
                    i = (j + 2 < n) ? j + 3 : n
                    continue
                }
                // Doctype / processing instruction: skip to ">"
                if i + 1 < n, chars[i + 1] == "!" || chars[i + 1] == "?" {
                    var j = i + 1
                    while j < n, chars[j] != ">" { j += 1 }
                    i = (j < n) ? j + 1 : n
                    continue
                }
                // Generic tag: read to the next ">"
                var j = i + 1
                while j < n, chars[j] != ">" { j += 1 }
                if j >= n {
                    // Unclosed "<": treat the remainder as literal text.
                    appendText(decodeHTMLEntities(String(chars[i..<n])))
                    break
                }
                let inner = String(chars[(i + 1)..<j])
                i = j + 1
                sawTag = true

                if inner.hasPrefix("/") {
                    let name = tagName(String(inner.dropFirst()))
                    if let idx = stack.lastIndex(where: { $0.name == name }), idx >= 1 {
                        stack.removeSubrange(idx...)
                    }
                } else {
                    let selfClose = inner.hasSuffix("/")
                    let body = selfClose ? String(inner.dropLast()) : inner
                    let name = tagName(body)
                    let node = Node(name: name, attrs: parseAttrs(body, name: name))
                    top().children.append(node)
                    if name == "script" || name == "style" {
                        // A `<` in it is no tag.
                        while i < n, !(chars[i] == "<" && isEnd(of: name, chars, at: i)) { i += 1 }
                    } else if !selfClose && !voidElements.contains(name) {
                        stack.append(node)
                    }
                }
            } else {
                var j = i
                while j < n, chars[j] != "<" { j += 1 }
                appendText(decodeHTMLEntities(String(chars[i..<j])))
                i = j
            }
        }
        return root
    }

    private static func isEnd(of name: String, _ chars: [Character], at i: Int) -> Bool {
        let end = i + 2 + name.count
        return end <= chars.count && chars[i + 1] == "/" && String(chars[(i + 2)..<end]).lowercased() == name
    }

    private static func hasPrefix(_ chars: [Character], at i: Int, _ prefix: String) -> Bool {
        let p = Array(prefix)
        guard i + p.count <= chars.count else { return false }
        for k in 0..<p.count where chars[i + k] != p[k] { return false }
        return true
    }

    /// Leading tag name (letters/digits until whitespace or "/"), lowercased.
    private static func tagName(_ body: String) -> String {
        var name = ""
        for ch in body {
            if ch.isWhitespace || ch == "/" { break }
            name.append(ch)
        }
        return name.lowercased()
    }

    private static let attrRegex = try! NSRegularExpression(
        pattern: #"([a-zA-Z_:][-a-zA-Z0-9_:.]*)\s*(?:=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?"#
    )

    private static func parseAttrs(_ body: String, name: String) -> [String: String] {
        let rest = String(body.dropFirst(name.count))
        guard !rest.isEmpty else { return [:] }
        let ns = rest as NSString
        var attrs: [String: String] = [:]
        for m in attrRegex.matches(in: rest, range: NSRange(location: 0, length: ns.length)) {
            let key = ns.substring(with: m.range(at: 1)).lowercased()
            var value = ""
            for group in 2...4 where m.range(at: group).location != NSNotFound {
                value = ns.substring(with: m.range(at: group))
                break
            }
            attrs[key] = decodeHTMLEntities(value)
        }
        return attrs
    }

    // MARK: - Block rendering

    private static func renderBlocks(_ children: [Node]) -> String {
        var blocks: [String] = []
        var inlineBuffer = ""
        // Consecutive bare <li> siblings (Chromium strips the ul/ol wrapper on
        // within-list copies) — collected into ONE tight list, not \n\n-spaced.
        var looseItems: [String] = []

        func flushInline() {
            let trimmed = inlineBuffer.htmlTrimmed
            if !trimmed.isEmpty { blocks.append(trimmed) }
            inlineBuffer = ""
        }
        func flushItems() {
            if !looseItems.isEmpty {
                blocks.append(looseItems.joined(separator: "\n"))
                looseItems = []
            }
        }

        for child in children {
            if child.isText {
                // Whitespace between bare <li> siblings must not split the run.
                if !looseItems.isEmpty,
                   child.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    continue
                }
                flushItems()
                inlineBuffer += renderInlineNode(child)
                continue
            }
            if child.name == "li" {
                flushInline()
                looseItems.append(renderListItem(child, ordered: false, number: 1, depth: 0))
                continue
            }
            flushItems()
            if let block = renderBlock(child) {
                flushInline()
                if !block.isEmpty { blocks.append(block) }
            } else {
                inlineBuffer += renderInlineNode(child)
            }
        }
        flushInline()
        flushItems()
        return blocks.joined(separator: "\n\n")
    }

    /// Renders a block-level element, or returns `nil` when `node` is not a
    /// block (so the caller folds it into the surrounding inline paragraph).
    private static func renderBlock(_ node: Node) -> String? {
        switch node.name {
        case "h1", "h2", "h3", "h4", "h5", "h6":
            let level = Int(node.name.dropFirst()) ?? 1
            return String(repeating: "#", count: level) + " "
                + renderInlineChildren(node.children).replacingOccurrences(of: "**", with: "").htmlTrimmed
        case "p":
            return renderInlineChildren(node.children).htmlTrimmed
        case "hr":
            return "---"
        case "ul":
            return renderList(node, ordered: false, depth: 0)
        case "ol":
            return renderList(node, ordered: true, depth: 0)
        case "blockquote":
            let inner = renderBlocks(node.children)
            let lines = inner.components(separatedBy: "\n").map { $0.isEmpty ? ">" : "> " + $0 }
            return lines.joined(separator: "\n")
        case "pre":
            return renderPre(node)
        case "table":
            return renderTable(node)
        case "div", "dt", "dd":
            return renderBlocks(node.children)
        case "html", "body":
            // Some sources (GPT, CF_HTML exporters) put a full document on the
            // clipboard; without these cases the wrapper fell into the inline
            // unwrap and glued every block's text into one run.
            return renderBlocks(node.children)
        case "head", "style", "script", "title":
            return ""   // metadata / code-for-the-browser — never content
        default:
            // Any other element — a web component such as Gemini's
            // <response-element>/<table-block>, a <section>, even a <span> —
            // is a transparent wrapper when it holds block content. Folding it
            // into the inline run unwrapped the table or list inside as well
            // and glued all of its text into one line.
            return containsBlock(node) ? renderBlocks(node.children) : nil
        }
    }

    /// Elements that open a Markdown block of their own.
    private static let blockElements: Set<String> = [
        "p", "ul", "ol", "li", "h1", "h2", "h3", "h4", "h5", "h6",
        "table", "blockquote", "pre", "hr", "dt", "dd"
    ]

    /// True when `node`'s subtree holds a block element, i.e. `node` wraps
    /// structure rather than a run of inline text.
    private static func containsBlock(_ node: Node) -> Bool {
        node.children.contains { blockElements.contains($0.name) || containsBlock($0) }
    }

    private static func renderList(_ node: Node, ordered: Bool, depth: Int) -> String {
        var items: [String] = []
        var number = 0
        if ordered, let start = node.attrs["start"], let seed = Int(start) {
            number = seed - 1
        }
        for child in node.children {
            switch child.name {
            case "li":
                number += 1
                items.append(renderListItem(child, ordered: ordered, number: number, depth: depth))
            case "ul", "ol":
                // WebKit indents a bullet by hanging the sublist BESIDE the
                // <li> instead of inside it — 6 of 6 nestings in a real Apple
                // Mail paste. Invalid per spec, drawn correctly by every
                // browser, so only a reader loses it: ignoring a non-<li>
                // child dropped every item the sublist held (#1098).
                let sub = renderList(child, ordered: child.name == "ol", depth: depth + 1)
                if !sub.isEmpty { items.append(sub) }
            default:
                continue
            }
        }
        return items.joined(separator: "\n")
    }

    private static func renderListItem(_ li: Node, ordered: Bool, number: Int, depth: Int) -> String {
        // One TAB per nesting level — the editor's native indent unit; two
        // spaces would parse as a level but render barely indented (~7pt).
        let indent = String(repeating: "\t", count: depth)

        var marker: String
        if let box = findCheckbox(li) {
            marker = isChecked(box) ? "- [x] " : "- [ ] "
        } else {
            marker = ordered ? "\(number). " : "- "
        }

        // Walk the item's children, keeping the leading inline run as the head
        // line, block children (paragraphs, etc.) as indented continuation
        // blocks, and lists as nested lists. A <div> is a transparent wrapper.
        var head = ""
        var headSet = false
        var blocks: [String] = []        // non-list continuation blocks
        var nestedLists: [String] = []   // already carry their depth+1 indent
        var inlineRun: [Node] = []

        func flushInline() {
            guard !inlineRun.isEmpty else { return }
            let rendered = renderInlineChildren(inlineRun).htmlTrimmed
            inlineRun.removeAll()
            guard !rendered.isEmpty else { return }
            if !headSet { head = rendered; headSet = true } else { blocks.append(rendered) }
        }

        func walk(_ children: [Node]) {
            for child in children {
                switch child.name {
                case "ul", "ol":
                    flushInline()
                    let sub = renderList(child, ordered: child.name == "ol", depth: depth + 1)
                    if !sub.isEmpty { nestedLists.append(sub) }
                case "div":
                    walk(child.children)
                case "p", "blockquote", "pre", "table", "hr", "dt", "dd",
                     "h1", "h2", "h3", "h4", "h5", "h6":
                    flushInline()
                    if let block = renderBlock(child), !block.isEmpty { blocks.append(block) }
                default:
                    // Same rule as `renderBlock`: an unknown wrapper around
                    // block content is transparent, like a <div>.
                    if containsBlock(child) { walk(child.children) } else { inlineRun.append(child) }
                }
            }
        }
        walk(li.children)
        flushInline()
        if !headSet, !blocks.isEmpty {
            head = blocks.removeFirst()
            headSet = true
        }

        // Chat UIs (Claude) render task lists as literal "[ ] text" in plain
        // <li>s; the text escaping turned that into "\[ \] ", which never
        // re-renders as a checkbox. Reclaim the escaped prefix as a real
        // task marker.
        if findCheckbox(li) == nil, !ordered {
            if head.hasPrefix("\\[ \\] ") {
                marker = "- [ ] "
                head = String(head.dropFirst(6))
            } else if head.hasPrefix("\\[x\\] ") || head.hasPrefix("\\[X\\] ") {
                marker = "- [x] "
                head = String(head.dropFirst(6))
            }
        }
        // Continuation lines align under the item's text (past the marker).
        let contIndent = indent + String(repeating: " ", count: marker.count)

        // First line: marker + head; re-indent any embedded (hard-break) newline
        // so the continuation stays inside the item.
        let headLines = head.components(separatedBy: "\n")
        var line = indent + marker + (headLines.first ?? "")
        for extra in headLines.dropFirst() {
            line += "\n" + (extra.isEmpty ? "" : contIndent + extra)
        }
        for block in blocks {
            line += "\n\n" + indentLines(block, by: contIndent)
        }
        for nested in nestedLists {
            line += "\n" + nested
        }
        return line
    }

    private static func indentLines(_ s: String, by prefix: String) -> String {
        s.components(separatedBy: "\n")
            .map { $0.isEmpty ? "" : prefix + $0 }
            .joined(separator: "\n")
    }

    private static func renderPre(_ node: Node) -> String {
        let source = firstDescendant(node, named: "code") ?? node
        var language = ""
        if let cls = source.attrs["class"] {
            for token in cls.split(separator: " ") where token.hasPrefix("language-") {
                language = String(token.dropFirst("language-".count))
                break
            }
        }
        var code = rawText(source)
        if code.hasPrefix("\n") { code.removeFirst() }
        if code.hasSuffix("\n") { code.removeLast() }
        let fence = CopiedText.backticks(around: code, atLeast: 3)
        return "\(fence)\(language)\n\(code)\n\(fence)"
    }

    private static func renderTable(_ node: Node) -> String {
        var rows: [[String]] = []
        for tr in Self.rows(of: node) {
            var cells: [String] = []
            for cell in tr.children where cell.name == "td" || cell.name == "th" {
                let text = renderCell(cell.children)
                    .replacingOccurrences(of: "|", with: #"\|"#)
                    .replacingOccurrences(of: "\n", with: " ")
                cells.append(text)
            }
            if !cells.isEmpty { rows.append(cells) }
        }
        guard !rows.isEmpty else { return "" }

        let columns = rows.map(\.count).max() ?? 0
        guard columns > 0 else { return "" }
        func pad(_ row: [String]) -> [String] {
            row + Array(repeating: "", count: max(0, columns - row.count))
        }

        var lines: [String] = []
        lines.append("| " + pad(rows[0]).joined(separator: " | ") + " |")
        lines.append("|" + Array(repeating: "---", count: columns).joined(separator: "|") + "|")
        for row in rows.dropFirst() {
            lines.append("| " + pad(row).joined(separator: " | ") + " |")
        }
        return lines.joined(separator: "\n")
    }

    /// Not those of a table in one of its cells.
    private static func rows(of node: Node) -> [Node] {
        node.children.flatMap { $0.name == "tr" ? [$0] : $0.name == "table" ? [] : rows(of: $0) }
    }

    /// All in one line, as a cell has to be, with spaces between what were
    /// lines of their own.
    private static func renderCell(_ children: [Node]) -> String {
        var parts: [String] = [], run: [Node] = []
        func flush() {
            parts.append(renderInlineChildren(run).htmlTrimmed)
            run = []
        }
        for child in children {
            if child.name == "pre" {
                flush()
                parts.append(inlineCode(rawText(child)))
            } else if ["div", "tr", "td", "th"].contains(child.name) || blockElements.contains(child.name) || containsBlock(child) {
                flush()
                parts.append(renderCell(child.children))
            } else {
                run.append(child)
            }
        }
        flush()
        return parts.filter { !$0.isEmpty }.joined(separator: " ")
    }

    // MARK: - Inline rendering

    private static func inlineCode(_ text: String) -> String {
        let code = text.replacingOccurrences(of: "\n", with: " ")
        guard !code.isEmpty else { return "" }
        let marks = CopiedText.backticks(around: code, atLeast: 1)
        let space = code.hasPrefix("`") || code.hasSuffix("`") ? " " : ""
        return marks + space + code + space + marks
    }

    private static func renderInlineChildren(_ children: [Node]) -> String {
        children.map(renderInlineNode).joined()
    }

    private static func renderInlineNode(_ node: Node) -> String {
        if node.isText { return escapeMarkdown(collapseWhitespace(node.text)) }
        switch node.name {
        case "del", "s", "strike":
            return marked(renderInlineChildren(node.children), "~~")
        case "mark":
            return marked(renderInlineChildren(node.children), "==")
        case "code":
            return inlineCode(rawText(node))
        case "br":
            return "  \n"   // CommonMark hard break
        case "a":
            let inner = renderInlineChildren(node.children)
            let href = node.attrs["href"] ?? ""
            if inner.htmlTrimmed.isEmpty { return "" }
            return href.isEmpty ? inner : "[\(inner)](\(formatLinkDestination(href)))"
        case "input":
            return ""   // checkboxes are handled at the list-item level
        case "head", "style", "script", "title":
            return ""   // metadata / code-for-the-browser — unwrapping would leak CSS/JS as text
        default:
            var inner = renderInlineChildren(node.children)
            if isItalic(node) { inner = marked(inner, "*") }
            if isBold(node) { inner = marked(inner, "**") }
            return inner
        }
    }

    /// Backslash-escapes markdown-significant characters in a TEXT node so pasted
    /// literal text does not re-parse as markdown. Conservative: only a leading
    /// block marker at the start of the run, plus inline emphasis/code/link
    /// delimiters, are escaped. Code spans/fences bypass this (they use rawText).
    private static func escapeMarkdown(_ s: String) -> String {
        guard !s.isEmpty else { return s }
        let chars = Array(s)
        var out = ""
        var i = 0

        // Leading block marker (treat the run's start as a potential line start).
        if chars[0] == "#" {
            var hashes = 0
            while hashes < chars.count, hashes < 6, chars[hashes] == "#" { hashes += 1 }
            if hashes < chars.count, chars[hashes] == " " {
                out.append("\\#")
                i = 1
            }
        } else if chars[0] == ">" {
            out.append("\\>")
            i = 1
        } else if chars[0] == "-" || chars[0] == "*" || chars[0] == "+" {
            if chars.count > 1, chars[1] == " " {
                out.append("\\")
                out.append(chars[0])
                i = 1
            }
        } else if chars[0].isNumber {
            var d = 0
            while d < chars.count, chars[d].isNumber { d += 1 }
            if d < chars.count, chars[d] == "." || chars[d] == ")",
               d + 1 == chars.count || chars[d + 1] == " " {
                for k in 0..<d { out.append(chars[k]) }
                out.append("\\")
                out.append(chars[d])
                i = d + 1
            }
        }

        // Inline delimiters, anywhere in the run.
        while i < chars.count {
            let c = chars[i]
            switch c {
            // In a word it's nothing special.
            case "_" where i > 0 && i + 1 < chars.count && (chars[i - 1].isLetter || chars[i - 1].isNumber) && (chars[i + 1].isLetter || chars[i + 1].isNumber):
                out.append(c)
            case "*", "_", "`", "[", "]":
                out.append("\\")
                out.append(c)
            default:
                out.append(c)
            }
            i += 1
        }
        return out
    }

    /// Formats a link/image destination. Angle-wraps it when it contains
    /// whitespace or unbalanced parentheses, which would otherwise break the
    /// `(dest)` syntax; leaves clean destinations bare.
    private static func formatLinkDestination(_ href: String) -> String {
        let hasWhitespace = href.contains { $0.isWhitespace }
        var depth = 0
        var balanced = true
        for c in href {
            if c == "(" {
                depth += 1
            } else if c == ")" {
                depth -= 1
                if depth < 0 { balanced = false; break }
            }
        }
        if depth != 0 { balanced = false }
        guard hasWhitespace || !balanced else { return href }
        let safe = href
            .replacingOccurrences(of: "<", with: "%3C")
            .replacingOccurrences(of: ">", with: "%3E")
        return "<\(safe)>"
    }

    // MARK: - Tree helpers

    /// Not one of an item under it.
    private static func findCheckbox(_ node: Node) -> Node? {
        for child in node.children where child.name != "ul" && child.name != "ol" {
            if child.name == "input", child.attrs["type"]?.lowercased() == "checkbox" {
                return child
            }
            if let found = findCheckbox(child) { return found }
        }
        return nil
    }

    private static func isChecked(_ input: Node) -> Bool {
        guard let value = input.attrs["checked"] else { return false }
        return value.isEmpty || value.lowercased() == "checked" || value.lowercased() == "true"
    }

    private static func firstDescendant(_ node: Node, named name: String) -> Node? {
        for child in node.children {
            if child.name == name { return child }
            if let found = firstDescendant(child, named: name) { return found }
        }
        return nil
    }

    /// Concatenates the raw (un-collapsed) text of a node's subtree — used for
    /// code spans and fenced blocks where whitespace is significant.
    private static func rawText(_ node: Node) -> String {
        if node.isText { return node.text }
        if node.name == "br" { return "\n" }
        return node.children.map(rawText).joined()
    }

    // MARK: - Whitespace & entities

    /// Collapses runs of insignificant whitespace to a single space, preserving
    /// a single leading/trailing space so inline runs stay separated.
    private static func collapseWhitespace(_ s: String) -> String {
        var out = ""
        var pendingSpace = false
        for ch in s {
            if ch.isWhitespace {
                pendingSpace = true
                continue
            }
            if pendingSpace {
                out.append(" ")
                pendingSpace = false
            }
            out.append(ch)
        }
        if pendingSpace { out.append(" ") }
        return out
    }

    private static let namedEntities: [String: String] = [
        "nbsp": " ", "lt": "<", "gt": ">", "quot": "\"",
        "apos": "'", "amp": "&",
        "ndash": "\u{2013}", "mdash": "\u{2014}", "hellip": "\u{2026}", "bull": "\u{2022}", "middot": "\u{B7}",
        "lsquo": "\u{2018}", "rsquo": "\u{2019}", "ldquo": "\u{201C}", "rdquo": "\u{201D}", "laquo": "\u{AB}", "raquo": "\u{BB}",
        "copy": "\u{A9}", "reg": "\u{AE}", "trade": "\u{2122}", "deg": "\u{B0}", "times": "\u{D7}", "euro": "\u{20AC}", "pound": "\u{A3}"
    ]

    /// Decodes named entities plus numeric (`&#NNN;`) and hex (`&#xHH;`/`&#XHH;`)
    /// character references. Malformed or unknown references are left verbatim.
    private static func decodeHTMLEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        let chars = Array(s)
        let n = chars.count
        var out = ""
        var i = 0
        while i < n {
            guard chars[i] == "&", let semi = findSemicolon(chars, from: i + 1, max: 32) else {
                out.append(chars[i])
                i += 1
                continue
            }
            let entity = String(chars[(i + 1)..<semi])
            if entity.hasPrefix("#") {
                let numPart = entity.dropFirst()
                let value: UInt32?
                if let first = numPart.first, first == "x" || first == "X" {
                    value = UInt32(numPart.dropFirst(), radix: 16)
                } else {
                    value = UInt32(numPart)
                }
                if let value, let scalar = Unicode.Scalar(value) {
                    out.append(Character(scalar))
                    i = semi + 1
                    continue
                }
            } else if let rep = namedEntities[entity] ?? namedEntities[entity.lowercased()] {
                out.append(rep)
                i = semi + 1
                continue
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }

    /// Index of the next `;` within `max` characters, or `nil` if a stray `&`/`<`
    /// (which cannot appear inside a well-formed reference) is hit first.
    private static func findSemicolon(_ chars: [Character], from: Int, max: Int) -> Int? {
        var j = from
        let limit = Swift.min(chars.count, from + max)
        while j < limit {
            if chars[j] == ";" { return j }
            if chars[j] == "&" || chars[j] == "<" { return nil }
            j += 1
        }
        return nil
    }
}

private extension String {
    var htmlTrimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
