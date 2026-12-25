//
//  ImageSizeTests.swift
//  MarkdownEngineTests
//
//  Added by Yomi.
//

import AppKit
import Testing
@testable import MarkdownEngine

@Suite struct ImageSizeTests {
    struct Images: EmbeddedImageProvider {
        let width: CGFloat
        func image(for reference: EmbeddedImageRequest) -> NSImage? { NSImage(size: NSSize(width: width, height: width / 2)) }
        func fingerprint() -> AnyHashable { width }
    }

    private func bounds(_ text: String, natural: CGFloat) -> CGRect? {
        var configuration = MarkdownEditorConfiguration.default
        configuration.services.images = Images(width: natural)
        return MarkdownStyler.styleAttributes(text: text, fontName: "Helvetica", fontSize: 14, caretLocation: -1, activeTokenIndices: [],
                                              configuration: configuration)
            .first { $0.1[.latexImage] != nil }.flatMap { ($0.1[.latexBounds] as? NSValue)?.rectValue }
    }

    @Test func widthInTheText() {
        #expect(bounds("![a](a.png)\n", natural: 400) == CGRect(x: 0, y: 0, width: 400, height: 200))
        #expect(bounds("![a|300](a.png)\n", natural: 400) == CGRect(x: 0, y: 0, width: 300, height: 150))
        #expect(bounds("![a|300x20](a.png)\n", natural: 400)?.size == CGSize(width: 300, height: 150))
        // Not a width.
        #expect(bounds("![a|b](a.png)\n", natural: 400)?.width == 400)
    }

    @Test func noWiderThanTheTextWithoutAView() {
        #expect(bounds("![a|9000](a.png)\n", natural: 400)?.width == ImageEmbedStyle.default.fallbackMaxWidth)
    }

    @Test func widthInHTML() {
        #expect(ImageEmbedReference(content: "a.png|250x90")?.requestedWidth == 250)
        let html = MarkdownHTMLRenderer.html(from: "![shot|600](a.png)")
        #expect(html.contains("alt=\"shot\" width=\"600\""))
    }
}
