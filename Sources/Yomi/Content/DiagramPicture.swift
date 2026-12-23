import AppKit
import ImageIO
import UniformTypeIdentifiers
import WebKit

/// Makes a PNG or PDF of a diagram the page has drawn as SVG. WebKit turns it
/// into a PDF, which keeps shapes and text as such; a PNG is drawn from that
/// at its full size.
@MainActor
final class DiagramPicture: NSObject, WKScriptMessageHandlerWithReply {
    struct Failed: LocalizedError { var errorDescription: String? { "The picture couldn’t be drawn." } }

    func userContentController(_ content: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard let body = message.body as? [String: Any], let svg = body["svg"] as? String,
              let width = body["width"] as? Double, let height = body["height"] as? Double, width > 0, height > 0 else {
            return (nil, Failed().localizedDescription)
        }
        let size = CGSize(width: width, height: height)
        let background = (body["background"] as? String).flatMap(Self.color)
        do {
            let page = try await Self.page(of: svg, size: size)
            if body["format"] as? String == "pdf" {
                let data = try Self.pdf(page, size: size, paper: body["page"] as? String ?? "fit", background: background)
                return ("data:application/pdf;base64," + data.base64EncodedString(), nil)
            }
            let data = try Self.png(page, size: size, scale: body["scale"] as? Double ?? 2, background: background)
            return ("data:image/png;base64," + data.base64EncodedString(), nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    // MARK: SVG to PDF

    private static func page(of svg: String, size: CGSize) async throws -> CGPDFPage {
        let data = try await Printer().data(of: svg, size: size)
        guard let provider = CGDataProvider(data: data as CFData), let page = CGPDFDocument(provider)?.page(at: 1) else { throw Failed() }
        return page
    }

    /// Turns SVGs into PDFs of one page, one at a time.
    @MainActor
    final class Printer {
        private let webView: WKWebView
        private let loading = PageLoading(allowed: nil)

        init() {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.defaultWebpagePreferences.allowsContentJavaScript = false
            config.preferences.inactiveSchedulingPolicy = .none
            webView = WKWebView(frame: .zero, configuration: config)
            webView.setValue(false, forKey: "drawsBackground")
        }

        func data(of svg: String, size: CGSize) async throws -> Data {
            webView.setFrameSize(size)
            // Nothing in a drawing may be fetched.
            let html = """
                <!doctype html><meta charset="utf-8">
                <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:">
                <style>html, body { margin: 0; overflow: hidden } svg { display: block }</style>
                """ + svg
            try await loading.load({ webView.loadHTMLString(html, baseURL: nil) }, in: webView)
            let pdf = WKPDFConfiguration()
            pdf.rect = CGRect(origin: .zero, size: size)
            return try await webView.pdf(configuration: pdf)
        }
    }

    // MARK: PDF to file

    private static func draw(_ page: CGPDFPage, in rect: CGRect, background: CGColor?, context: CGContext) {
        context.saveGState()
        if let background {
            context.setFillColor(background)
            context.fill(rect)
        }
        let box = page.getBoxRect(.mediaBox)
        context.clip(to: rect)
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / box.width, y: rect.height / box.height)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.drawPDFPage(page)
        context.restoreGState()
    }

    private static func png(_ page: CGPDFPage, size: CGSize, scale: Double, background: CGColor?) throws -> Data {
        // At most 100 megapixels.
        let scale = min(scale, (100_000_000 / (size.width * size.height)).squareRoot(), 16_000 / max(size.width, size.height))
        let rect = CGRect(x: 0, y: 0, width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        guard rect.width >= 1, rect.height >= 1,
              let context = CGContext(data: nil, width: Int(rect.width), height: Int(rect.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failed() }
        draw(page, in: rect, background: background, context: context)
        let data = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { throw Failed() }
        // Its size in documents is the diagram's, however many pixels it has.
        let density = 72 * scale
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyDPIWidth: density, kCGImagePropertyDPIHeight: density] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failed() }
        return data as Data
    }

    private static func pdf(_ page: CGPDFPage, size: CGSize, paper: String, background: CGColor?) throws -> Data {
        // 96 of the page's units to the inch, 72 of a PDF's.
        var drawing = CGRect(x: 0, y: 0, width: size.width * 0.75, height: size.height * 0.75)
        var sheet = drawing
        if let paper = ["a4": CGSize(width: 595.28, height: 841.89), "letter": CGSize(width: 612, height: 792)][paper] {
            sheet.size = drawing.width > drawing.height ? CGSize(width: paper.height, height: paper.width) : paper
            let room = sheet.insetBy(dx: 36, dy: 36)
            // Never enlarged.
            let fit = min(1, room.width / drawing.width, room.height / drawing.height)
            drawing.size = CGSize(width: drawing.width * fit, height: drawing.height * fit)
            drawing.origin = CGPoint(x: sheet.midX - drawing.width / 2, y: sheet.midY - drawing.height / 2)
        }
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &sheet, nil) else { throw Failed() }
        context.beginPDFPage(nil)
        draw(page, in: drawing, background: background, context: context)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// `#rrggbb`
    private static func color(_ hex: String) -> CGColor? {
        guard hex.count == 7, let value = Int(hex.dropFirst(), radix: 16) else { return nil }
        return CGColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat(value >> 8 & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}
