//
//  DrawnCodeBlockTests.swift
//  MarkdownEngineTests
//
//  Added by Yomi.
//

import AppKit
import Testing
@testable import MarkdownEngine

@Suite struct DrawnCodeBlockTests {
    struct Renderer: CodeBlockRenderer {
        let rendering: CodeBlockRendering?
        func draws(language: String) -> Bool { language == "dia" }
        func render(code: String, language: String) -> CodeBlockRendering? { rendering }
    }

    private func images(_ text: String, _ rendering: CodeBlockRendering?, active: Bool = false) -> [(at: Int, width: CGFloat)] {
        var configuration = MarkdownEditorConfiguration.default
        configuration.services.codeBlocks = Renderer(rendering: rendering)
        let tokens = MarkdownTokenizer.parseTokensViaAST(in: text, registry: configuration.extensionRegistry)
        let blocks = Set(tokens.indices.filter { tokens[$0].kind == .codeBlock })
        return MarkdownStyler.styleAttributes(text: text, fontName: "Helvetica", fontSize: 14, caretLocation: -1, activeTokenIndices: active ? blocks : [],
                                              configuration: configuration).compactMap { range, attributes in
            attributes[.latexImage] == nil ? nil : (range.location, (attributes[.latexBounds] as? NSValue)?.rectValue.width ?? 0)
        }
    }

    private let note = "Above\n\n```dia\na to b\n```\n\nBelow\n"
    private var picture: CodeBlockRendering { .picture(NSImage(size: NSSize(width: 4000, height: 100))) }

    @Test func pictureInsteadOfCode() {
        let found = images(note, picture)
        #expect(found.map(\.at) == [(note as NSString).range(of: "a to b").location])
        // No wider than the text.
        #expect((found.first?.width ?? 0) < 4000)
    }

    @Test func codeWhileTheCaretIsInIt() {
        #expect(images(note, picture, active: true).isEmpty)
    }

    @Test func codeWithoutPicture() {
        #expect(images(note, nil).isEmpty)
        #expect(images(note.replacingOccurrences(of: "dia", with: "swift"), picture).isEmpty)
        #expect(images("```dia\n```\n", picture).isEmpty)
    }

    @Test func problemAtTheClosingFence() {
        let found = images(note, .problem("Mistake on line 1"))
        #expect(found.map(\.at) == [(note as NSString).range(of: "```\n\nBelow").location])
    }
}
