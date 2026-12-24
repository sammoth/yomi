import AppKit
import YomiCore

/// The search results page: one section per note, a header that opens it,
/// then its matching lines drawn the way the note looks (headings, code,
/// lists, front matter) under the heading they belong to. Both layouts
/// (`Settings.ResultsStyle`) share the markup; CSS tells them apart.
@MainActor
struct SearchResultsHTML {
    let query: SearchQuery
    let pattern: SearchPattern
    /// Click targets: `yomi-result:<index>` → (file, zero-based line).
    private(set) var targets: [(URL, Int)] = []

    /// The folder a note is in, as shown.
    private var place: (NoteEntry) -> String = \.folderPath
    private var color: (NoteEntry) -> FolderColor? = { _ in nil }

    static let maxFiles = 200
    static let maxLines = 3000

    init(query: SearchQuery, pattern: SearchPattern) {
        self.query = query
        self.pattern = pattern
    }

    /// The page body for `hits`.
    mutating func body(hits: [NoteSearch.Hit], uses: [String: [Backlinks.Use]] = [:], snapshot: LibrarySnapshot?) -> String {
        let entries = Dictionary((snapshot?.entries ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if let problem = pattern.problem { return "<h1 class=\"summary\">\(problem.message)</h1>" }
        // Said once if it goes for every term.
        let isAllFuzzy = pattern.terms.allSatisfy { $0.kind == .fuzzy }
        var quoted = pattern.terms.enumerated().map { i, term in
            // Several are told apart by their colours.
            let text = pattern.terms.count > 1 ? "\(Self.markTag(i))\(Self.escape(term.text))</mark>" : Self.escape(term.text)
            if term.kind == .regex { return "<code>\(text)</code>" }
            return (pattern.terms.count > 1 ? text : "\u{201C}\(text)\u{201D}") + (term.kind == .fuzzy && !isAllFuzzy ? " (allowing typos)" : "")
        }.joined(separator: " ")
        if isAllFuzzy { quoted += ", allowing typos" }
        let note = query.note.map { SearchQuery.name(ofNote: $0) }
        let folder = query.folder.flatMap { path in snapshot?.folders.first { $0.content.root.path == path }?.name }
        let scope = (note ?? folder).map { " in \(Self.escape($0))" } ?? ""
        let notes = note == nil ? " in \(hits.count) \(hits.allSatisfy { entries[$0.id]?.kind.isNote != false } ? "note" : "file")\(hits.count == 1 ? "" : "s")" : ""
        let total = hits.reduce(0) { $0 + $1.matchCount }
        var out = hits.isEmpty
            ? "<h1 class=\"summary\">No matches\(scope) for \(quoted)</h1>"
            : "<h1 class=\"summary\">\(total) \(total == 1 ? "match" : "matches")\(notes)\(scope) for \(quoted)</h1>"

        if let snapshot { (place, color) = (snapshot.place(of:), snapshot.color(of:)) }
        var linesShown = 0
        for hit in hits.prefix(Self.maxFiles) {
            guard let entry = entries[hit.id], linesShown < Self.maxLines else { break }
            let text = snapshot?.searchableText(of: hit.id) ?? ""
            let markdown = entry.kind == .markdown
            let numbered = entry.kind == .markdown || entry.kind == .plainText
            let excerpt = SearchExcerpt.make(text: text, matchLines: hit.lines, pattern: pattern, markdown: markdown)
            let fileText = snapshot?.fileTexts[hit.id]
            out += section(entry: entry, hit: hit, excerpt: excerpt, uses: uses[hit.id] ?? []) { numbered ? String($0 + 1) : fileText?.page(ofLine: $0).map { "p. \($0)" } }
            linesShown += excerpt.groups.reduce(0) { $0 + $1.lines.count }
        }
        if hits.count > Self.maxFiles || linesShown >= Self.maxLines {
            out += "<p class=\"more\">Showing the first results only.</p>"
        }
        return out
    }

    private mutating func section(entry: NoteEntry, hit: NoteSearch.Hit, excerpt: SearchExcerpt, uses: [Backlinks.Use],
                                  number: (Int) -> String?) -> String {
        let first = hit.lines.first ?? 0
        var count = "\(hit.matchCount) \(hit.matchCount == 1 ? "match" : "matches")"
        // Where they are: lines of a note, or pages of a PDF.
        var places: [(line: Int, number: String)] = []
        for line in hit.lines { if let number = number(line), number != places.last?.number { places.append((line, number)) } }
        if entry.kind.isNote, !places.isEmpty {
            count += " · \(places.count == 1 ? "line" : "lines") \(places.prefix(6).map(\.number).joined(separator: ", "))\(places.count > 6 ? "…" : "")"
        }
        var chips = ""
        for place in places.prefix(8) {
            chips += "<a class=\"chip\" data-l=\"\(place.line)\" href=\"\(link(entry.url, place.line))\">\(place.number)</a>"
        }
        if places.count > 8 { chips += "<span class=\"chip more\">+\(places.count - 8)</span>" }
        let folder = place(entry)
        let path = folder.isEmpty ? entry.url.lastPathComponent : folder + "/" + entry.url.lastPathComponent
        var out = """
        <section class="note\(hit.lines.isEmpty ? " bare" : "")" data-p="\(Self.escape(entry.id))">
        <div class="hdr"><a class="open" href="\(link(entry.url, first))">\(Self.icon(entry.kind))\
        <span class="title">\(highlighted(entry.title))</span>\
        <span class="path">\(color(entry).map { "<span class=\"dot\" style=\"background: \($0.hex)\"></span>" } ?? "")<span class="full">\(Self.escape(path))</span><span class="folder">\(Self.escape(folder))</span></span>\
        <span class="count">\(count)</span></a>\
        <span class="badge">\(Self.escape(entry.url.pathExtension.uppercased()))</span><span class="chips">\(chips)</span></div>
        <div class="body \(entry.kind == .plainText ? "plain" : "prose")\(entry.kind == .image ? " picture" : "")">
        """
        if entry.kind == .image {
            out += "<a class=\"thumb\" href=\"\(link(entry.url, first))\"><img src=\"\(Self.escape(Thumbnails.address(of: entry)))\" alt=\"\" loading=\"lazy\"></a><div>"
        }
        for group in excerpt.groups {
            out += "<div class=\"group\">"
            // The note's title heading repeats the header: skip it.
            if let section = group.section, Self.stripMarkers(section.text, kind: section.kind) != entry.title {
                out += "<a class=\"row sec\" href=\"\(link(entry.url, section.index))\"><span class=\"ln\">\(number(section.index) ?? "")</span>"
                out += "<div class=\"t\">\(inline(Self.stripMarkers(section.text, kind: section.kind), markdown: true, highlight: false))</div></a>"
            }
            for (i, line) in group.lines.enumerated() {
                out += row(line, url: entry.url, number: number(line.index), markdown: entry.kind == .markdown,
                           previous: i > 0 ? group.lines[i - 1].kind : nil,
                           next: i + 1 < group.lines.count ? group.lines[i + 1].kind : nil)
            }
            out += "</div>"
        }
        out += line(for: uses)
        if entry.kind == .image { out += "</div>" }
        out += "</div></section>"
        return out
    }

    /// The notes a picture or PDF is in, each opening at it.
    private mutating func line(for uses: [Backlinks.Use]) -> String {
        guard !uses.isEmpty else { return "" }
        let shown = uses.count == 4 ? 4 : 3
        var names: [String] = []
        for use in uses.prefix(shown) { names.append("<a class=\"wl\" href=\"\(link(use.entry.url, use.line))\">\(Self.escape(use.entry.title))</a>") }
        if uses.count > shown { names.append("\(uses.count - shown) more") }
        let list = names.count == 1 ? names[0] : names.dropLast().joined(separator: ", ") + " and " + names.last!
        return "<div class=\"use\">In \(list)</div>"
    }

    private mutating func row(_ line: SearchExcerpt.Line, url: URL, number: String?, markdown: Bool,
                              previous: SearchExcerpt.Kind?, next: SearchExcerpt.Kind?) -> String {
        var classes = ["row", line.isMatch ? "m" : "c"]
        var body: String
        switch line.kind {
        case .heading(let level):
            classes.append("h h\(min(level, 3))")
            body = inline(Self.stripMarkers(line.text, kind: line.kind), markdown: true)
        case .code, .frontMatter:
            // Consecutive lines of one block draw as one box.
            classes.append(line.kind == .frontMatter ? "box fm" : "box code")
            if !Self.sameBox(previous, line.kind) { classes.append("first") }
            if !Self.sameBox(next, line.kind) { classes.append("last") }
            body = highlighted(line.text)
        case .tableRow:
            classes.append("table")
            body = highlighted(line.text)
        case .quote:
            classes.append("quote")
            body = inline(Self.stripMarkers(line.text, kind: line.kind), markdown: true)
        case .listItem:
            classes.append("li")
            body = inline(Self.listMarker(line.text), markdown: true)
        case .text:
            body = inline(line.text, markdown: markdown)
        }
        // The match is in the markers the note's look leaves out.
        if line.isMatch, pattern.hasRegex, !body.contains("<mark") { body = highlighted(line.text) }
        if line.trimmedStart { body = "… " + body }
        if line.trimmedEnd { body += " …" }
        return "<a class=\"\(classes.joined(separator: " "))\" data-l=\"\(line.index)\" href=\"\(link(url, line.index))\">"
            + "<span class=\"ln\">\(number ?? "")</span><div class=\"t\">\(body)</div></a>"
    }

    private static func sameBox(_ other: SearchExcerpt.Kind?, _ kind: SearchExcerpt.Kind) -> Bool {
        guard let other else { return false }
        switch (other, kind) {
        case (.code, .code), (.frontMatter, .frontMatter): return true
        default: return false
        }
    }

    // MARK: Text

    private mutating func link(_ url: URL, _ line: Int) -> String {
        targets.append((url, line))
        return "yomi-result:\(targets.count - 1)"
    }

    /// Private-use characters mark matches through escaping and markdown.
    /// There's a start for each colour.
    nonisolated private static let markStarts = (0..<colorCount).map { String(UnicodeScalar(0xE010 + $0)!) }, markEnd = "\u{E001}"
    nonisolated private static let colorCount = 6

    /// The first colour is the usual one.
    nonisolated private static func markTag(_ term: Int) -> String {
        let color = term % colorCount
        return color == 0 ? "<mark>" : "<mark class=\"t\(color)\">"
    }

    private func marked(_ text: String) -> String { Self.marked(text, pattern.runs(in: text)) }

    nonisolated private static func marked(_ text: String, _ runs: [(range: NSRange, term: Int)]) -> String {
        let ns = NSMutableString(string: text)
        for (range, term) in runs.reversed() {
            ns.insert(markEnd, at: range.upperBound)
            ns.insert(markStarts[term % colorCount], at: range.location)
        }
        return ns as String
    }

    private func highlighted(_ text: String) -> String {
        Self.unmark(Self.escape(marked(text)))
    }

    /// Escaped text with matches highlighted and, for markdown, inline
    /// formatting: code, bold, italics, strikethrough and links.
    private func inline(_ text: String, markdown: Bool, highlight: Bool = true) -> String {
        let html = Self.escape(highlight ? marked(text) : text)
        return Self.unmark(markdown ? Self.formatted(html) : html)
    }

    nonisolated private static func formatted(_ escaped: String) -> String {
        inlineRules.reduce(escaped) { html, rule in
            rule.0.stringByReplacingMatches(in: html, range: NSRange(location: 0, length: (html as NSString).length), withTemplate: rule.1)
        }
    }

    /// The classes and contents of a line of markdown, drawn as in the note,
    /// with `marks` marked. As it's written without a `kind`.
    nonisolated static func line(_ text: String, kind: SearchExcerpt.Kind?, marks: [NSRange]) -> (classes: String, html: String) {
        let marked = marked(text, marks.map { ($0, 0) })
        func drawn(_ text: String) -> String { unmark(formatted(escape(text))) }
        switch kind {
        case nil: return ("", unmark(escape(marked)))
        case .heading(let level)?: return ("h h\(min(level, 3))", drawn(stripMarkers(marked, kind: .heading(level: level))))
        case .code?: return ("box code", unmark(escape(marked)))
        case .frontMatter?: return ("box fm", unmark(escape(marked)))
        case .tableRow?: return ("table", unmark(escape(marked)))
        case .quote?: return ("quote", drawn(stripMarkers(marked, kind: .quote)))
        case .listItem?: return ("li", drawn(listMarker(marked)))
        case .text?: return ("", drawn(marked))
        }
    }

    nonisolated private static let inlineRules: [(NSRegularExpression, String)] = [
        ("`([^`]+)`", "<code>$1</code>"),
        ("!\\[\\[([^\\]|]+)(?:\\|[^\\]]*)?\\]\\]", "<span class=\"wl\">$1</span>"),
        ("\\[\\[[^\\]|]+\\|([^\\]]+)\\]\\]", "<span class=\"wl\">$1</span>"),
        ("\\[\\[([^\\]]+)\\]\\]", "<span class=\"wl\">$1</span>"),
        ("!\\[([^\\]]*)\\]\\([^)]*\\)", "<span class=\"wl\">$1</span>"),
        ("\\[([^\\]]+)\\]\\([^)]*\\)", "<span class=\"wl\">$1</span>"),
        ("\\*\\*(.+?)\\*\\*", "<b>$1</b>"),
        ("__(.+?)__", "<b>$1</b>"),
        ("(?<![*\\w])\\*(?![\\s*])(.+?)(?<![\\s*])\\*(?![*\\w])", "<i>$1</i>"),
        ("~~(.+?)~~", "<s>$1</s>"),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    nonisolated static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    nonisolated private static func unmark(_ s: String) -> String {
        markStarts.enumerated().reduce(s) { $0.replacingOccurrences(of: $1.element, with: markTag($1.offset)) }
            .replacingOccurrences(of: markEnd, with: "</mark>")
    }

    /// Headings and quotes without their `#` / `>` markers.
    nonisolated private static func stripMarkers(_ text: String, kind: SearchExcerpt.Kind) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        switch kind {
        case .heading:
            return String(trimmed.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces)
        case .quote:
            return String(trimmed.drop(while: { $0 == ">" })).trimmingCharacters(in: .whitespaces)
        default:
            return text
        }
    }

    /// `- item` → `• item`; numbered items keep their number.
    nonisolated private static func listMarker(_ text: String) -> String {
        let indent = text.prefix(while: { $0 == " " || $0 == "\t" })
        let rest = text.dropFirst(indent.count)
        for marker in ["- [ ] ", "- [x] ", "- ", "* ", "+ "] where rest.hasPrefix(marker) {
            let bullet = marker == "- [ ] " ? "☐ " : marker == "- [x] " ? "☑ " : "• "
            return String(repeating: "\u{2003}", count: min(indent.count / 2, 4)) + bullet + rest.dropFirst(marker.count)
        }
        return String(rest)
    }

    // MARK: Icons and styles

    private static func icon(_ kind: NoteKind) -> String {
        let path: String
        switch kind {
        case .html:
            return "<svg class=\"icon\" width=\"16\" height=\"16\" viewBox=\"0 0 16 16\" aria-hidden=\"true\"><circle cx=\"8\" cy=\"8\" r=\"6.5\"/><path d=\"M1.5 8h13M8 1.5c2 2 2 11 0 13M8 1.5c-2 2-2 11 0 13\"/></svg>"
        case .plainText: path = "<path d=\"M4.5 5h5M4.5 8h5M4.5 11h3\"/>"
        case .image: path = "<circle cx=\"5\" cy=\"6.5\" r=\"1\"/><path d=\"M3 12.5l3-3.5 2 2 1.5-1.5 1.5 3\"/>"
        case .diagram: path = "<path d=\"M4 5h3v2.5h-3zM7 10h3v2.5h-3zM5.5 7.5v3.7h1.5\"/>"
        case .richText: path = "<path d=\"M4.5 6h5M4.5 9h5M4.5 12h3\" stroke-width=\"1.8\"/>"
        default: path = "<path d=\"M4.5 7h5M4.5 10h5\"/>"
        }
        return "<svg class=\"icon\" width=\"14\" height=\"16\" viewBox=\"0 0 14 16\" aria-hidden=\"true\"><path d=\"M2 1h7l3 3v11H2z\"/>\(path)</svg>"
    }

    /// CSS variables that follow settings: the note font and the highlight.
    static var variables: [String: String] {
        let font = switch Settings.fontStyle {
        case .serif: ["--prose": "'Iowan Old Style', Palatino, Georgia, serif", "--prose-weight": "400"]
        case .sans: ["--prose": "'Helvetica Neue', Helvetica, sans-serif", "--prose-weight": "300"]
        }
        return font.merging(highlights) { $1 }
    }

    /// The highlight as the text views show it on the black background,
    /// opaque: they blend the translucent colour in linear light, WebKit in
    /// sRGB (much darker).
    private static let highlights = Dictionary(uniqueKeysWithValues: (0..<colorCount).map { ($0 == 0 ? "--hl" : "--hl\($0)", css(SearchHighlight.color(ofTerm: $0))) })

    private static func css(_ color: NSColor) -> String {
        guard let color = color.usingColorSpace(.sRGB) else { return "rgb(212,210,83)" }
        let alpha = color.alphaComponent
        func channel(_ c: CGFloat) -> Int {
            let linear = c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            let blended = linear * alpha
            let srgb = blended <= 0.0031308 ? blended * 12.92 : 1.055 * pow(blended, 1 / 2.4) - 0.055
            return Int((srgb * 255).rounded())
        }
        return "rgb(\(channel(color.redComponent)),\(channel(color.greenComponent)),\(channel(color.blueComponent)))"
    }

    private static func white(_ color: NSColor) -> String { "rgba(255,255,255,\(color.alphaComponent))" }

    /// How notes look in a page, for the history's differences too.
    static let baseCSS = """
    :root { --text: rgba(255,255,255,.93); --muted: rgba(255,255,255,.62); --faint: rgba(255,255,255,.45);
      --sep: rgba(255,255,255,.12); --sel: \(white(Theme.selection)); --hover: \(white(Theme.hover)); --press: \(white(Theme.press)); --mono: ui-monospace, "SF Mono", Menlo, monospace; color-scheme: dark; \(Theme.scrollCSS) }
    html, body { margin: 0; background: #000; color: var(--text); font: 13px -apple-system, system-ui, sans-serif; -webkit-font-smoothing: antialiased; }
    a { color: inherit; text-decoration: none; cursor: pointer; }
    mark { background: var(--hl); color: #000; border-radius: 2px; padding: 0 1px; }
    \((1..<colorCount).map { "mark.t\($0) { background: var(--hl\($0)); }" }.joined(separator: " "))
    .summary mark { padding: 1px 4px; }
    .summary { margin: 0; padding: 18px 24px 14px; font-size: 13px; font-weight: 600; color: var(--muted); }
    .more { padding: 16px 24px; color: var(--muted); }
    .hdr { display: flex; align-items: center; gap: 10px; }
    .open { display: flex; align-items: center; gap: 10px; flex: 1 1 auto; min-width: 0; }
    .icon { flex: none; fill: none; stroke: var(--muted); stroke-width: 1.2; }
    .title { font-size: 14px; font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
    .path { font-size: 12px; color: var(--faint); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; min-width: 0; }
    .dot { display: inline-block; width: 7px; height: 7px; border-radius: 50%; margin-right: 6px; vertical-align: 1px; }
    .count { margin-left: auto; font-size: 12px; color: rgba(255,255,255,.55); white-space: nowrap; }
    .badge { font-size: 10px; font-weight: 600; line-height: 18px; letter-spacing: .04em; color: var(--muted); background: rgba(255,255,255,.08); border-radius: 4px; padding: 0 6px; }
    /* In a narrow pane the chips give way, not the title: those that don't fit wrap out of sight. */
    .chips { display: flex; flex-wrap: wrap; justify-content: flex-end; gap: 4px; flex: 0 1000 auto; min-width: 0; height: 22px; overflow: hidden; }
    .chip { font: 11px/20px var(--mono); color: rgba(255,255,255,.7); border: 1px solid rgba(255,255,255,.18); border-radius: 10px; padding: 0 8px; }
    .row { display: grid; grid-template-columns: 54px minmax(0, 1fr); }
    /* What can be clicked, over its own background: as rows are in the app's lists. */
    :is(a.row, a.chip, a.button, summary):hover, .hdr:has(> .open:hover) { background-image: linear-gradient(var(--hover), var(--hover)); }
    :is(a.row, a.chip, a.button, summary):active, .hdr:has(> .open:active) { background-image: linear-gradient(var(--press), var(--press)); }
    .ln { font: 11px var(--mono); color: var(--faint); text-align: right; padding-right: 14px; padding-top: 5px; }
    .prose .t { font-family: var(--prose); font-weight: var(--prose-weight); }
    .plain .t, .box .t, .table .t { font: 12.5px/21px var(--mono); white-space: pre-wrap; }
    .plain .ln, .box .ln, .table .ln { padding-top: 4px; }
    .c .t { color: var(--muted); }
    .h .t { font-family: -apple-system, system-ui, sans-serif; font-weight: 700; }
    .h1 .t { font-size: 20px; line-height: 30px; } .h2 .t { font-size: 18px; line-height: 28px; } .h3 .t { font-size: 16px; line-height: 26px; }
    .h .ln { padding-top: 8px; }
    .box .t { background: rgba(255,255,255,.05); padding: 0 12px; }
    .box.first .t { border-radius: 6px 6px 0 0; padding-top: 6px; } .box.last .t { border-radius: 0 0 6px 6px; padding-bottom: 6px; }
    .box.first.last .t { border-radius: 6px; }
    .box.first .ln { padding-top: 10px; }
    .code.m .t { color: #9fd18f; } .code.c .t { color: rgba(159,209,143,.7); }
    .fm .t { color: var(--muted); } .fm.m .t { color: var(--text); }
    .quote .t { font-style: italic; border-left: 2px solid rgba(255,255,255,.25); padding-left: 12px; }
    code { font: .86em var(--mono); background: rgba(255,255,255,.08); border-radius: 3px; padding: 1px 4px; }
    .wl { color: #6fa8ff; }
    .sec .t { color: var(--muted); }
    """

    /// The page the results are rendered into.
    static let shell = """
    <!doctype html><html><head><meta charset="utf-8"><style>
    \(baseCSS)
    /* Ruled sections */
    .ruled .summary { border-bottom: 1px solid var(--sep); }
    .ruled .note { border-bottom: 1px solid var(--sep); }
    .ruled .hdr { padding: 10px 24px; background: rgba(255,255,255,.05); }
    .ruled .path .folder, .ruled .badge, .ruled .chips { display: none; }
    .ruled .body { padding: 10px 0 14px; }
    /* Highlights go to the edge, as in the lists. */
    .ruled .body:not(.picture) :is(.t, .use) { margin-right: 24px; }
    .ruled .body.picture { padding-right: 24px; }
    .ruled .prose .t { font-size: 15px; line-height: 24px; }
    .ruled .group + .group::before { content: ""; display: block; margin: 8px 24px 8px 54px; border-top: 1px dashed rgba(255,255,255,.16); }
    .ruled .sec .t { font-family: -apple-system, system-ui, sans-serif; font-size: 14px; font-weight: 700; line-height: 24px; }

    /* Cards */
    .cards .summary { padding: 18px 24px 4px; }
    .cards #root { padding-bottom: 24px; }
    .cards .note { margin: 14px 24px 0; border: 1px solid var(--sep); border-radius: 10px; background: #0b0b0b; overflow: hidden; }
    .cards .hdr { padding: 11px 16px; border-bottom: 1px solid rgba(255,255,255,.08); }
    .cards .icon, .cards .count, .cards .path .full { display: none; }
    .cards .title { font-size: 15px; }
    .cards .body { padding: 12px 20px 14px; }
    .cards .row { display: block; border-radius: 4px; }
    .cards .ln { display: none; }
    .cards .prose .t { font-size: 16px; line-height: 26px; }
    .cards .group + .group { border-top: 1px solid rgba(255,255,255,.08); margin: 12px -20px 0; padding: 12px 20px 0; }
    .cards .sec .t { font: 600 11px/18px -apple-system, system-ui, sans-serif; letter-spacing: .06em; text-transform: uppercase; color: var(--faint); }

    /* The picture beside what's in it. */
    .body.picture { display: flex; align-items: flex-start; gap: 16px; }
    .picture > div { flex: 1 1 auto; min-width: 0; }
    .thumb { flex: none; line-height: 0; }
    .thumb img { max-width: 180px; max-height: 120px; min-height: 24px; border-radius: 4px; border: 1px solid var(--sep); background: #fff; }
    .ruled .body.picture { padding-left: 54px; }
    .ruled .bare .body.picture { padding-bottom: 14px; }
    .use { margin-top: 8px; font-size: 12px; line-height: 18px; color: var(--muted); }
    .use a:hover { text-decoration: underline; }
    .ruled .prose:not(.picture) .use { margin-left: 54px; }
    .picture .use:first-child { margin-top: 0; }
    .picture .row { display: block; }
    .picture .ln { display: none; }
    .ruled .picture .group + .group::before { margin-left: 0; margin-right: 0; }

    /* All of a header opens its note, but for what else is in it. */
    .hdr { position: relative; }
    .open::after { content: ""; position: absolute; inset: 0; }
    .hdr a.chip { position: relative; z-index: 1; }

    /* The match Return opens. */
    #root .row.sel, #root .bare .hdr.sel { background-color: var(--sel); }
    .row, .hdr { scroll-margin: 48px 0 24px; }
    .cards .bare .hdr { border-bottom: 0; }

    /* Boxes and tables stay monospaced at their own size in both layouts. */
    #root .box .t, #root .table .t, #root .plain .t { font: 12.5px/21px var(--mono); }
    </style></head><body class="ruled"><div id="root"></div><script>
    // What the arrow keys go through: matching lines, and the headers of
    // notes that match by name only.
    let sel = null;
    const items = () => [...document.querySelectorAll('a.row.m, .bare .hdr')];
    const key = e => e && e.closest('.note').dataset.p + ':' + (e.dataset.l ?? '');
    function select(e) {
      sel?.classList.remove('sel');
      sel = e ?? null;
      sel?.classList.add('sel');
    }
    function move(by) {
      const all = items(), at = all.indexOf(sel);
      if (!all.length) return;
      const to = at < 0 ? 0 : Math.min(Math.max(at + by, 0), all.length - 1);
      select(all[to]);
      if (to == 0) window.scrollTo(0, 0); else sel.scrollIntoView({ block: 'nearest' });
    }
    function selected() {
      const link = sel && (sel.matches('a') ? sel : sel.querySelector('a.open'));
      return link ? +link.getAttribute('href').split(':')[1] : -1;
    }
    document.addEventListener('click', event => {
      const link = event.target.closest('a'), note = link?.closest('.note');
      if (!note) return;
      const l = link.dataset.l;
      select(link.matches('.m') ? link : (l && note.querySelector(`a.m[data-l="${l}"]`)) || note.querySelector('a.m') || note.querySelector('.hdr'));
    }, true);
    function render(style, vars, html, top) {
      const was = top ? null : key(sel), at = top ? 0 : items().indexOf(sel);
      document.body.className = style;
      for (const k in vars) document.documentElement.style.setProperty(k, vars[k]);
      document.getElementById('root').innerHTML = html;
      const all = items();
      select(all.find(e => key(e) == was) ?? all[Math.min(Math.max(at, 0), all.length - 1)]);
      if (top) window.scrollTo(0, 0);
    }
    </script></body></html>
    """
}
