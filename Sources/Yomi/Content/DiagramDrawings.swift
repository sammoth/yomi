import AppKit
import MarkdownEngine
import WebKit
import YomiCore

/// Pictures of the diagrams in Markdown notes. One page, out of sight, draws
/// them all, as the canvas and its exports do. It's there only while there's
/// something to draw, and the pictures are only in memory.
@MainActor
final class DiagramDrawings {
    static let shared = DiagramDrawings()
    /// Its object is a set of the diagrams' code.
    static let didDraw = Notification.Name("YomiDiagramsDidDraw")

    /// They're all to be asked for again.
    static let willDrawAgain = Notification.Name("YomiDiagramsWillDrawAgain")

    typealias Drawing = CodeBlockRendering

    /// `retry` is when to draw one again that failed for another reason than
    /// what's in it.
    private var drawings: [String: (drawing: Drawing, used: Date, retry: Date?)] = [:]
    private var waiting: [String] = []
    private var isDrawing = false
    private var finished: Set<String> = []
    private var lastNews = Date.distantPast
    private var page: WKWebView?
    private var printer: DiagramPicture.Printer?
    private var idle: DispatchWorkItem?
    /// Shown for code that's still being drawn: what it was before an edit.
    private var earlier: [String: String] = [:]
    /// In the theme before this one, shown in the meantime.
    private var outdated: [String: Drawing] = [:]
    private var theme = DiagramController.noteTheme

    /// Nil while it's being drawn; `didDraw` says when it's there.
    func drawing(of code: String) -> Drawing? {
        let code = Self.key(code)
        if let known = drawings[code], let retry = known.retry, retry < Date() {
            // Until then it says what it did.
            outdated[code] = known.drawing
            drawings[code] = nil
        }
        if let known = drawings[code] {
            drawings[code]?.used = Date()
            return known.drawing
        }
        if !waiting.contains(code) {
            waiting.append(code)
            drawNext()
        }
        return outdated[code] ?? earlier[code].flatMap { drawings[$0]?.drawing }
    }

    /// The theme has changed.
    func drawAgain() {
        theme = DiagramController.noteTheme
        outdated = drawings.mapValues(\.drawing)
        drawings = [:]
        NotificationCenter.default.post(name: Self.willDrawAgain, object: nil)
    }

    /// Whether `drawing(of:)` has more to give than it did.
    func isWaiting(for code: String) -> Bool { drawings[Self.key(code)] == nil }

    /// With or without its last line break, it's the same drawing.
    static func key(_ code: String) -> String { code.trimmingCharacters(in: .newlines) }

    /// An edit on the canvas: until the new drawing is there, the old one is
    /// shown, not the code.
    func changed(_ old: String, to new: String) {
        let old = Self.key(old), new = Self.key(new)
        guard old != new, drawings[new] == nil else { return }
        if earlier.count > 100 { earlier = [:] }
        earlier[new] = drawings[old] != nil ? old : earlier[old]
    }

    private func drawNext() {
        guard !isDrawing, let code = waiting.first else { return }
        isDrawing = true
        idle?.cancel()
        Task {
            let theme = theme
            let (drawing, retry) = await draw(code)
            isDrawing = false
            guard theme == self.theme else { return drawNext() }
            outdated[code] = nil
            waiting.removeAll { $0 == code }
            earlier[code] = nil
            drawings[code] = (drawing, Date(), retry)
            forgetOldest()
            finished.insert(code)
            tell()
            if waiting.isEmpty { rest() } else { drawNext() }
        }
    }

    /// Notes are styled again for each piece of news, so not for every one of
    /// many diagrams.
    private func tell() {
        guard !finished.isEmpty, waiting.isEmpty || Date().timeIntervalSince(lastNews) > 0.3 else { return }
        lastNews = Date()
        let codes = finished
        finished = []
        NotificationCenter.default.post(name: Self.didDraw, object: codes)
    }

    /// Never what a note may still be showing: it would be drawn again, and
    /// push out the next.
    private func forgetOldest() {
        guard drawings.count > 200 else { return }
        for (code, entry) in drawings.sorted(by: { $0.value.used < $1.value.used }).prefix(50) where entry.used.timeIntervalSinceNow < -60 {
            drawings[code] = nil
        }
    }

    private func rest() {
        let work = DispatchWorkItem { [weak self] in
            self?.page = nil
            self?.printer = nil
        }
        idle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: work)
    }

    /// For a test: ends the page's process, as macOS may.
    func endPageProcess() { page?.endProcess() }

    // MARK: Drawing

    /// With when to try again, if it may be drawn then.
    private func draw(_ code: String, isSecondTry: Bool = false) async -> (Drawing, retry: Date?) {
        do {
            let page = try await readyPage()
            let result = try await Self.call(page, code: code, theme: theme)
            if let problem = result["problem"] as? String { return (.problem(problem), nil) }
            guard let svg = result["svg"] as? String, let width = result["width"] as? Double, let height = result["height"] as? Double,
                  width >= 1, height >= 1 else { throw DiagramPicture.Failed() }
            let printer = self.printer ?? DiagramPicture.Printer()
            self.printer = printer
            let size = CGSize(width: width, height: height)
            guard let image = NSImage(data: try await printer.data(of: svg, size: size)) else { throw DiagramPicture.Failed() }
            image.size = size
            return (.picture(image), nil)
        } catch {
            page = nil
            printer = nil
            if error is TookTooLong { return (.problem("This diagram takes too long to draw"), Date(timeIntervalSinceNow: 300)) }
            // Such as when macOS ended the page's process: a new page may do it.
            if !isSecondTry { return await draw(code, isSecondTry: true) }
            NSLog("Yomi: drawing a diagram failed: \(error)")
            return (.problem("This diagram couldn’t be drawn"), Date(timeIntervalSinceNow: 30))
        }
    }

    private func readyPage() async throws -> WKWebView {
        if let page { return page }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(DiagramPageFiles(), forURLScheme: DiagramPageFiles.scheme)
        // It's in no window, where WebKit would put it to sleep.
        config.preferences.inactiveSchedulingPolicy = .none
        let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 1200, height: 900), configuration: config)
        let loading = PageLoading(allowed: DiagramPageFiles.drawing)
        try await loading.load({ page.load(URLRequest(url: DiagramPageFiles.drawing)) }, in: page)
        self.page = page
        return page
    }

    private struct TookTooLong: Error {}

    private static func call(_ page: WKWebView, code: String, theme: String) async throws -> [String: Any] {
        var continuation: CheckedContinuation<[String: Any], Error>?
        func end(_ result: Result<[String: Any], Error>) {
            continuation?.resume(with: result)
            continuation = nil
        }
        return try await withCheckedThrowingContinuation {
            continuation = $0
            page.callAsyncJavaScript("await window.drawing; return await window.drawDiagram(code, theme)", arguments: ["code": code, "theme": theme], in: nil, in: .page) { result in
                end(result.flatMap { ($0 as? [String: Any]).map(Result.success) ?? .failure(DiagramPicture.Failed()) })
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { MainActor.assumeIsolated { end(.failure(TookTooLong())) } }
        }
    }
}

/// Waits for a web view to load one thing, and lets it load nothing else.
@MainActor
final class PageLoading: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?
    private let allowed: URL?

    init(allowed: URL?) { self.allowed = allowed }

    func load(_ start: () -> Void, in webView: WKWebView) async throws {
        webView.navigationDelegate = self
        try await withCheckedThrowingContinuation {
            continuation = $0
            start()
        }
    }

    private func end(_ result: Result<Void, Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        allowed == nil || action.request.url == allowed ? .allow : .cancel
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { end(.success(())) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { end(.failure(error)) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { end(.failure(error)) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { end(.failure(DiagramPicture.Failed())) }
}

/// One note's diagrams, for the engine.
struct NoteDiagrams: CodeBlockRenderer {
    /// What the note couldn't be given yet.
    @MainActor
    final class Awaited {
        var codes: Set<String> = []
        /// The diagram files it embeds, by path, as they were when drawn.
        var files: [String: String] = [:]
    }
    let awaited: Awaited

    func draws(language: String) -> Bool { DiagramBlock.isDiagram(language: language) }

    /// Where boxes were put on the canvas.
    func isAside(line: String) -> Bool { line.hasPrefix("%% graph:") }

    /// The engine only styles text on the main thread.
    func render(code: String, language: String) -> CodeBlockRendering? {
        MainActor.assumeIsolated { drawing(of: code) }
    }

    @MainActor
    func drawing(of code: String) -> CodeBlockRendering? {
        let drawing = DiagramDrawings.shared.drawing(of: code)
        if DiagramDrawings.shared.isWaiting(for: code) { awaited.codes.insert(DiagramDrawings.key(code)) }
        return drawing
    }

    /// For `![[Flow.mmd]]`. One that can't be drawn stays a link.
    func picture(of file: URL) -> NSImage? {
        MainActor.assumeIsolated {
            guard let code = try? String(contentsOf: file, encoding: .utf8) else { return nil }
            if let old = awaited.files[file.path] { DiagramDrawings.shared.changed(old, to: code) }
            awaited.files[file.path] = code
            guard case .picture(let image)? = drawing(of: code) else { return nil }
            return image
        }
    }

    /// Whether an embedded file isn't what was drawn any more. Says so once.
    @MainActor
    func noticeChangedFiles() -> Bool {
        let changed = awaited.files.filter { path, code in
            (try? String(contentsOfFile: path, encoding: .utf8)).map { $0 != code } ?? false
        }
        // Asked for again when the note is styled, if it still embeds them.
        for (path, code) in changed {
            awaited.files[path] = nil
            if let now = try? String(contentsOfFile: path, encoding: .utf8) { DiagramDrawings.shared.changed(code, to: now) }
        }
        return !changed.isEmpty
    }
}
