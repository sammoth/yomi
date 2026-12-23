import AppKit
import CryptoKit
import WebKit
import YomiCore

/// Files at two moments, picked in the history.
struct Comparison: Equatable {
    struct File: Equatable {
        /// From the notes folder, before and after.
        let oldPath, path: String
        /// Commits. `old` may not have the file, or may not be there itself;
        /// nil for `new` means as it is now.
        let old, new: String?
        /// The file to put back a version of: it may have been renamed since.
        let target: String
    }

    let repository: GitRepository
    let title: String
    let detail: String
    let files: [File]

    static func == (a: Comparison, b: Comparison) -> Bool {
        a.repository.notesRoot == b.repository.notesRoot && a.title == b.title && a.detail == b.detail && a.files == b.files
    }

    /// A rich text note is a package, with its text in one of the files.
    static func shownPath(_ path: String) -> String {
        path.hasSuffix(".rtfd/TXT.rtf") ? String(path.dropLast("/TXT.rtf".count)) : path
    }
}

/// How files differ between two versions, one after another: notes the way
/// they look or as written, images side by side.
@MainActor
final class DiffController: NSViewController, NoteContentController, WKNavigationDelegate {
    var fileURL: URL? { nil }
    /// Put back a version.
    var onRestore: ((Comparison.File, GitRepository) -> Void)?

    private(set) var comparison: Comparison?
    /// The notes folder.
    var folder: URL { comparison?.repository.notesRoot ?? URL(fileURLWithPath: "/") }
    var tabTitle: String {
        guard let comparison else { return "History" }
        guard comparison.files.count == 1 else { return comparison.title }
        return (Comparison.shownPath(comparison.files[0].path) as NSString).lastPathComponent
    }

    private let workspace: Workspace
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let sourceControl = NSSegmentedControl(labels: ["Note", "Source"], trackingMode: .selectOne, target: nil, action: nil)
    private var webView: WKWebView!
    private let queue = DispatchQueue(label: "yomi.diff", qos: .userInitiated)
    private var generation = 0
    private var sections: [Section] = []
    private var shellLoaded = false
    private var pending: (body: String, top: Bool)?
    private var lastBody: String?
    private var readyCallbacks: [@MainActor () -> Void] = []
    private var isRendering = false

    /// Markdown as it's written.
    var showsSource = false {
        didSet {
            sourceControl.selectedSegment = showsSource ? 1 : 0
            render(top: false)
        }
    }

    init(workspace: Workspace) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(workspaceDidChange), name: Workspace.didChange, object: workspace)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: Settings.didChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        webView.loadHTMLString(Self.shell, baseURL: nil)

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        for label in [titleLabel, detailLabel] {
            label.lineBreakMode = .byTruncatingMiddle
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        sourceControl.selectedSegment = 0
        sourceControl.target = self
        sourceControl.action = #selector(sourceChosen)
        let labels = NSStackView(views: [titleLabel, detailLabel])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 1
        labels.setHuggingPriority(.defaultLow, for: .horizontal)
        let bar = NSStackView()
        bar.addView(labels, in: .leading)
        bar.addView(sourceControl, in: .trailing)
        let root = NSView()
        for view in [bar, webView!] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            bar.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
            webView.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 8),
            webView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
    }

    @objc private func sourceChosen() { showsSource = sourceControl.selectedSegment == 1 }

    func flush() {}
    func fileMayHaveChanged() {}
    func close() { generation += 1 }
    func focusEditor() { view.window?.makeFirstResponder(webView) }

    // MARK: Comparing

    func compare(_ new: Comparison) {
        _ = view
        comparison = new
        titleLabel.stringValue = new.title
        detailLabel.stringValue = new.detail
        detailLabel.isHidden = new.detail.isEmpty
        load(top: true)
    }

    @objc private func workspaceDidChange() {
        // One side is the file as it is now.
        if comparison?.files.contains(where: { $0.new == nil }) == true { load(top: false) } else { checkCurrent() }
    }

    @objc private func settingsChanged() { render(top: false) }

    /// What there is to show of a file.
    private struct Section: Sendable {
        enum Content: Sendable {
            case text(TextDiff, isMarkdown: Bool, isProse: Bool)
            case images(old: Data?, new: Data?)
            case other(old: Int?, new: Int?)
            case failed(String)
        }
        let content: Content
        let isAdded, isDeleted: Bool
        /// What putting it back would write.
        var version: Version?
        /// The file is like that already.
        var isCurrent = false
    }

    /// The contents of a file, or of the files in a package by their paths in
    /// it, to compare with what's there now.
    private struct Version: Sendable {
        let files: [String: (size: Int, digest: SHA256.Digest)]
        let isPackage: Bool

        init?(_ file: Comparison.File, _ repository: GitRepository) {
            guard let commit = file.new else { return nil }
            // Before a commit that deleted it, as `Workspace.restore` does.
            var source = (path: file.path, commit: commit)
            var data = repository.contents(of: source.path, at: source.commit)
            if data == nil, let old = file.old {
                source = (file.oldPath, old)
                data = repository.contents(of: source.path, at: source.commit)
            }
            guard let data else { return nil }
            let package = Comparison.shownPath(source.path)
            isPackage = package != source.path
            var files = ["": data]
            if isPackage {
                guard let paths = try? repository.files(in: package, at: source.commit) else { return nil }
                files = [:]
                for path in paths {
                    guard let data = repository.contents(of: path, at: source.commit) else { return nil }
                    files[String(path.dropFirst(package.count + 1))] = data
                }
            }
            self.files = files.mapValues { ($0.count, SHA256.hash(data: $0)) }
        }

        func isAt(_ url: URL) -> Bool {
            if isPackage {
                let there = (FileManager.default.enumerator(atPath: url.path)?.allObjects as? [String] ?? []).filter { path in
                    var isFolder: ObjCBool = false
                    return !(path as NSString).lastPathComponent.hasPrefix(".")
                        && FileManager.default.fileExists(atPath: url.path + "/" + path, isDirectory: &isFolder) && !isFolder.boolValue
                }
                guard Set(there) == Set(files.keys.filter { !($0 as NSString).lastPathComponent.hasPrefix(".") }) else { return false }
            }
            return files.allSatisfy { path, file in
                let path = path.isEmpty ? url.path : url.path + "/" + path
                guard (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) == file.size,
                      let data = FileManager.default.contents(atPath: path) else { return false }
                return SHA256.hash(data: data) == file.digest
            }
        }
    }

    nonisolated private static func isCurrent(_ version: Version?, _ file: Comparison.File, _ repository: GitRepository) -> Bool {
        version?.isAt(repository.notesRoot.appendingPathComponent(Comparison.shownPath(file.target))) ?? false
    }

    /// The files may have changed: whether putting them back would do anything.
    private func checkCurrent() {
        guard let comparison, !sections.isEmpty else { return }
        let (generation, repository) = (generation, comparison.repository)
        let versions = Array(zip(comparison.files, sections.map(\.version)))
        queue.async { [weak self] in
            let current = versions.map { Self.isCurrent($1, $0, repository) }
            DispatchQueue.main.async {
                guard let self, self.generation == generation, self.sections.count == current.count, self.sections.map(\.isCurrent) != current else { return }
                for i in current.indices { self.sections[i].isCurrent = current[i] }
                guard self.shellLoaded, self.pending == nil else { return self.render(top: false) }
                // Only the buttons, so that what's unfolded stays so.
                self.lastBody = self.body
                let buttons = current.indices.map { "document.getElementById('restore\($0)').innerHTML = \(SearchResultsController.json(self.restoreButton($0)));" }
                self.webView.evaluateJavaScript(buttons.joined() + "null")
            }
        }
    }

    /// Nothing if it would change nothing.
    private func restoreButton(_ index: Int) -> String {
        let section = sections[index]
        // What isn't committed is how it is now.
        guard comparison?.files[index].new != nil else { return "" }
        if section.isCurrent { return section.isDeleted ? "" : "<span class=\"current\">Current version</span>" }
        return "<a class=\"button\" href=\"yomi-diff:restore:\(index)\">\(section.isDeleted ? "Restore File" : "Restore This Version")</a>"
    }

    private static let maxFiles = 50

    private func load(top: Bool) {
        guard let comparison else { return }
        generation += 1
        isRendering = true
        let generation = generation
        let (repository, files) = (comparison.repository, Array(comparison.files.prefix(Self.maxFiles)))
        queue.async { [weak self] in
            let sections = files.map { file in
                var section = Self.section(file, repository)
                section.version = Version(file, repository)
                section.isCurrent = Self.isCurrent(section.version, file, repository)
                return section
            }
            DispatchQueue.main.async {
                guard let self, self.generation == generation else { return }
                self.sections = sections
                self.sourceControl.isHidden = !sections.contains { if case .text(_, isMarkdown: true, _) = $0.content { true } else { false } }
                self.render(top: top)
            }
        }
    }

    nonisolated private static func contents(_ file: Comparison.File, isNew: Bool, _ repository: GitRepository) -> Data? {
        guard let commit = isNew ? file.new : file.old else {
            return isNew ? try? Data(contentsOf: repository.notesRoot.appendingPathComponent(file.path)) : nil
        }
        return repository.contents(of: isNew ? file.path : file.oldPath, at: commit)
    }

    nonisolated private static func section(_ file: Comparison.File, _ repository: GitRepository) -> Section {
        let old = contents(file, isNew: false, repository), new = contents(file, isNew: true, repository)
        func section(_ content: Section.Content) -> Section { .init(content: content, isAdded: old == nil, isDeleted: new == nil) }
        func compare(isMarkdown: Bool = false, isProse: Bool = false, _ text: (Data) -> String?) -> Section {
            switch (old.map(text), new.map(text)) {
            case (nil, let new??): return section(.text(TextDiff(new, kind: .added), isMarkdown: isMarkdown, isProse: isProse))
            case (let old??, nil): return section(.text(TextDiff(old, kind: .removed), isMarkdown: isMarkdown, isProse: isProse))
            case (let old??, let new??):
                do { return section(.text(try TextDiff(from: old, to: new), isMarkdown: isMarkdown, isProse: isProse)) } catch { return section(.failed("\(error)")) }
            case (nil, nil): return section(.failed("Neither version could be read from git."))
            default: return section(.other(old: old?.count, new: new?.count))
            }
        }
        func plain(_ data: Data) -> String? { String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) }
        switch NoteKind(url: URL(fileURLWithPath: Comparison.shownPath(file.path))) {
        case .markdown: return compare(isMarkdown: true, isProse: true, plain)
        case .plainText, .html: return compare(plain)
        case .richText: return compare(isProse: true) { NSAttributedString(rtf: $0, documentAttributes: nil)?.string }
        case .image: return section(.images(old: old, new: new))
        case .pdf, .other: return section(.other(old: old?.count, new: new?.count))
        }
    }

    /// For tests.
    var summary: String {
        sections.map { section in
            switch section.content {
            case .text(let diff, _, _): "+\(diff.lines.filter { $0.kind == .added }.count) -\(diff.lines.filter { $0.kind == .removed }.count) of \(diff.lines.count)"
            case .images(let old, let new): "image \(old?.count ?? 0) → \(new?.count ?? 0)"
            case .other(let old, let new): "file \(old ?? 0) → \(new ?? 0)"
            case .failed(let message): message
            }
        }.joined(separator: ", ") + " buttons=\(sections.indices.map { restoreButton($0).replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression) })"
    }

    // MARK: The page

    private func render(top: Bool) {
        guard comparison != nil else { return }
        let body = body
        guard top || body != lastBody else { finished(); return }
        lastBody = body
        isRendering = true
        pending = (body, top || pending?.top == true)
        renderPending()
    }

    private var body: String {
        guard let comparison else { return "" }
        var body = zip(comparison.files, sections).enumerated().map { html($0, $1.0, $1.1) }.joined()
        if comparison.files.count > sections.count { body += "<p class=\"more\">Showing the first \(sections.count) of \(comparison.files.count) files.</p>" }
        return body
    }

    private func renderPending() {
        guard shellLoaded, let (body, top) = pending else { return }
        pending = nil
        let script = "render(\(SearchResultsController.json(SearchResultsHTML.variables)), \(SearchResultsController.json(body)), \(top))"
        webView.evaluateJavaScript(script) { [weak self] _, error in
            MainActor.assumeIsolated {
                if let error { NSLog("Yomi: rendering a difference failed: \(error)") }
                self?.finished()
            }
        }
    }

    private func finished() {
        guard pending == nil else { return }
        isRendering = false
        let callbacks = readyCallbacks
        readyCallbacks = []
        callbacks.forEach { $0() }
    }

    /// Ready once it's on the page; after a second at most.
    func whenReady(_ ready: @escaping @MainActor () -> Void) {
        guard isRendering else { ready(); return }
        readyCallbacks.append(ready)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let callbacks = self.readyCallbacks
                self.readyCallbacks = []
                callbacks.forEach { $0() }
            }
        }
    }

    private func html(_ index: Int, _ file: Comparison.File, _ section: Section) -> String {
        let escape = SearchResultsHTML.escape
        var name = escape(Comparison.shownPath(file.path))
        if file.oldPath != file.path { name = "\(escape(Comparison.shownPath(file.oldPath))) → \(name)" }
        let state = section.isAdded ? "Added" : section.isDeleted ? "Deleted" : ""
        var buttons = ""
        if case .other(.some, _) = section.content { buttons += "<a class=\"button\" href=\"yomi-diff:old:\(index)\">Open Old Version</a>" }
        buttons += "<span id=\"restore\(index)\" class=\"restore\">\(restoreButton(index))</span>"
        let body: String
        switch section.content {
        case .text(let diff, let isMarkdown, let isProse):
            body = html(diff, isMarkdown: isMarkdown && !showsSource, isProse: isProse && !(isMarkdown && showsSource))
        case .images(let old, let new):
            func image(_ data: Data?, _ label: String) -> String {
                guard let data else { return "" }
                let type = NSImage(data: data) == nil ? nil : data.starts(with: [0x89, 0x50]) ? "png" : data.starts(with: [0xFF, 0xD8]) ? "jpeg" : data.starts(with: Data("GIF".utf8)) ? "gif" : "svg+xml"
                var shown = "<p class=\"note\">This picture can\u{2019}t be shown.</p>"
                if let type, type != "svg+xml" || data.range(of: Data("<svg".utf8)) != nil {
                    shown = "<img src=\"data:image/\(type);base64,\(data.base64EncodedString())\">"
                } else if let png = NSImage(data: data)?.tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }) {
                    shown = "<img src=\"data:image/png;base64,\(png.base64EncodedString())\">"
                }
                return "<figure><figcaption>\(label)  ·  \(Self.size(data.count))</figcaption>\(shown)</figure>"
            }
            body = "<div class=\"images\">\(image(old, "Before"))\(image(new, "After"))</div>"
        case .other(let old, let new):
            let sizes = [old.map { "Before: \(Self.size($0))" }, new.map { "After: \(Self.size($0))" }].compactMap { $0 }.joined(separator: "  ·  ")
            body = "<p class=\"note\">\(sizes)</p>"
        case .failed(let message): body = "<p class=\"note\">\(escape(message))</p>"
        }
        return "<section><div class=\"hdr\"><span class=\"title\">\(name)</span><span class=\"path\">\(state)</span><span class=\"count\">\(buttons)</span></div>\(body)</section>"
    }

    private static func size(_ bytes: Int) -> String { Int64(bytes).formatted(.byteCount(style: .file)) }

    /// Unchanged lines around a change that are shown.
    private static let context = 3
    private static let maxLines = 5000

    private func html(_ diff: TextDiff, isMarkdown: Bool, isProse: Bool) -> String {
        if diff.isEmpty { return "<p class=\"note\">No differences in the text.</p>" }
        // What a line is depends on those before it in its version.
        let old = isMarkdown ? SearchExcerpt.classify(diff.lines.filter { $0.kind == .removed || $0.kind == .same }.map(\.text)) : []
        let new = isMarkdown ? SearchExcerpt.classify(diff.lines.filter { $0.kind != .removed }.map(\.text)) : []
        func row(_ line: TextDiff.Line) -> String {
            let kind = !isMarkdown ? nil : line.kind == .removed ? old[line.number] : new[line.number]
            let (classes, text) = SearchResultsHTML.line(line.text, kind: kind, marks: line.changed)
            let change = switch line.kind { case .same: "same"; case .removed: "del"; case .added: "add" }
            return "<div class=\"row \(change) \(classes)\"><span class=\"ln\">\(line.number + 1)</span><div class=\"t\">\(text.isEmpty ? "&nbsp;" : text)</div></div>"
        }
        var out = "<div class=\"body \(isProse ? "prose" : "plain")\">"
        var i = 0
        let lines = diff.lines.prefix(Self.maxLines)
        while i < lines.count {
            guard lines[i].kind == .same else { out += row(lines[i]); i += 1; continue }
            var end = i
            while end < lines.count, lines[end].kind == .same { end += 1 }
            // Long unchanged parts fold.
            let (first, last) = (i == 0 ? i : min(i + Self.context, end), end == lines.count ? end : max(end - Self.context, i))
            if last - first > 2 {
                out += lines[i..<first].map(row).joined()
                out += "<details><summary>\(last - first) unchanged lines</summary>\(lines[first..<last].map(row).joined())</details>"
                out += lines[last..<end].map(row).joined()
            } else { out += lines[i..<end].map(row).joined() }
            i = end
        }
        if diff.lines.count > lines.count { out += "<p class=\"more\">Showing the first \(lines.count) lines only.</p>" }
        return out + "</div>"
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        shellLoaded = true
        renderPending()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url, url.scheme == "yomi-diff" else {
            decisionHandler(navigationAction.navigationType == .other ? .allow : .cancel)
            return
        }
        decisionHandler(.cancel)
        let parts = url.absoluteString.split(separator: ":")
        guard parts.count == 3, let index = Int(parts[2]) else { return }
        if parts[1] == "restore" { restore(index) } else { openOld(index) }
    }

    func restore(_ index: Int) {
        guard let comparison, comparison.files.indices.contains(index) else { return }
        onRestore?(comparison.files[index], comparison.repository)
    }

    /// In the app for that kind of file, from a copy.
    private func openOld(_ index: Int) {
        guard let comparison, comparison.files.indices.contains(index),
              let data = Self.contents(comparison.files[index], isNew: false, comparison.repository) else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("yomi-old-\(UUID().uuidString)")
        let copy = folder.appendingPathComponent((comparison.files[index].oldPath as NSString).lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: copy)
            NSWorkspace.shared.open(copy)
        } catch { NSAlert(error: error).runModal() }
    }

    private static let shell = """
    <!doctype html><html><head><meta charset="utf-8"><style>
    \(SearchResultsHTML.baseCSS)
    section { border-top: 1px solid var(--sep); padding-bottom: 18px; }
    .hdr { padding: 9px 24px; background: rgba(255,255,255,.05); position: sticky; top: 0; backdrop-filter: blur(20px); z-index: 1; }
    .title { font-size: 13px; }
    .count { display: flex; gap: 6px; }
    .button { font-size: 11px; line-height: 20px; color: var(--text); background: rgba(255,255,255,.12); border-radius: 5px; padding: 0 8px; }
    .restore { display: contents; } .current { line-height: 20px; }
    .button:hover { background: rgba(255,255,255,.2); }
    .body { padding-top: 8px; }
    .prose .t { font-size: 15px; line-height: 24px; }
    .t { padding: 0 24px 0 10px; overflow-wrap: anywhere; border-left: 3px solid transparent; }
    #root .box .t, #root .table .t, #root .plain .t { font: 12.5px/21px var(--mono); white-space: pre-wrap; }
    #root .box .t { border-radius: 0; padding: 0 24px 0 10px; }
    .same .t { color: var(--muted); }
    #root .del .t { background: rgba(255,90,90,.13); border-left-color: #ff6b64; color: var(--text); }
    #root .add .t { background: rgba(80,210,120,.13); border-left-color: #4fd07a; color: var(--text); }
    mark { color: inherit; border-radius: 3px; }
    .del mark { background: rgba(255,90,90,.42); } .add mark { background: rgba(80,210,120,.38); }
    summary { cursor: pointer; margin: 6px 0; padding: 3px 0 3px 67px; font-size: 11px; color: var(--faint); background: rgba(255,255,255,.03); list-style: none; }
    summary::before { content: "⋯  "; } summary:hover { color: var(--text); }
    .note { margin: 0; padding: 14px 24px 0; color: var(--muted); }
    .images { display: flex; gap: 20px; padding: 14px 24px 0; }
    figure { margin: 0; flex: 1 1 0; min-width: 0; } figcaption { color: var(--muted); font-size: 12px; margin-bottom: 8px; }
    img { max-width: 100%; border: 1px solid var(--sep); }
    </style></head><body><div id="root"></div><script>
    function render(vars, html, top) {
      for (const k in vars) document.documentElement.style.setProperty(k, vars[k]);
      const y = window.scrollY;
      document.getElementById('root').innerHTML = html;
      window.scrollTo(0, top ? 0 : y);
    }
    </script></body></html>
    """
}
