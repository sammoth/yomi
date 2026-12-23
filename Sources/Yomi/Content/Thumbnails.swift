import AppKit
import WebKit
import YomiCore

/// Small pictures for the search results page, which can't read files
/// itself. Only of pictures in the notes folders.
@MainActor
final class Thumbnails: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "yomi-picture"

    private weak var workspace: Workspace?
    /// Those that are still wanted.
    private var tasks: Set<ObjectIdentifier> = []

    init(workspace: Workspace) { self.workspace = workspace }

    /// Another one when the picture changes.
    static func address(of entry: NoteEntry) -> String {
        var address = URLComponents()
        address.scheme = scheme
        address.host = "notes"
        address.path = entry.url.path
        address.queryItems = [URLQueryItem(name: "changed", value: "\(entry.modified.timeIntervalSince1970)-\(entry.size)")]
        return address.string ?? ""
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let address = task.request.url,
              let entry = workspace?.entry(for: URL(fileURLWithPath: address.path(percentEncoded: false))), entry.kind == .image else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let id = ObjectIdentifier(task)
        tasks.insert(id)
        Task { [weak self] in
            let url = entry.url
            let png = await Task.detached(priority: .userInitiated) { Self.thumbnail(of: url) }.value
            // After it was stopped, it mustn't be answered.
            guard let self, tasks.remove(id) != nil else { return }
            guard let png else { task.didFailWithError(URLError(.cannotDecodeContentData)); return }
            task.didReceive(URLResponse(url: address, mimeType: "image/png", expectedContentLength: png.count, textEncodingName: nil))
            task.didReceive(png)
            task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) { tasks.remove(ObjectIdentifier(task)) }

    /// Twice the size it's shown at.
    nonisolated private static func thumbnail(of url: URL) -> Data? {
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
               kCGImageSourceThumbnailMaxPixelSize: 360,
           ] as CFDictionary) {
            return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        }
        // A drawing.
        guard let image = NSImage(contentsOf: url), image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(360 / image.size.width, 240 / image.size.height)
        var rect = NSRect(x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
            .flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }
}
