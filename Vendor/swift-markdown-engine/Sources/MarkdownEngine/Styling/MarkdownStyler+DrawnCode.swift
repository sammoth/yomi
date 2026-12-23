//
//  MarkdownStyler+DrawnCode.swift
//  MarkdownEngine
//
//  Added by Yomi: fenced code that shows as a picture (see `CodeBlockRenderer`)
//  while the caret isn't in it.
//

import AppKit
import Foundation

extension NSAttributedString.Key {
    static let drawnCode = NSAttributedString.Key("DrawnCode")
}

extension MarkdownStyler {

    static func styleDrawnCodeBlocks(_ ctx: StylingContext) -> [StyledRange] {
        var attrs: [StyledRange] = []
        let renderer = ctx.services.codeBlocks
        for (idx, token) in ctx.scoped(ctx.codeBlockIndexed) {
            guard let language = MarkdownTokenizer.extractLanguage(from: token, in: ctx.nsText as String),
                  renderer.draws(language: language) else { continue }
            let code = ctx.nsText.substring(with: token.contentRange)
            styleAsides(in: token, renderer: renderer, ctx, into: &attrs)
            guard !ctx.activeTokenIndices.contains(idx), !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let rendering = renderer.render(code: code, language: language) else { continue }

            switch rendering {
            case .picture(let image):
                guard image.size.width > 0, let paragraph = token.standaloneParagraphRange(in: ctx.nsText) else { continue }
                let scale = min(1, columnWidth(ctx) / image.size.width)
                let spacing = ctx.configuration.imageEmbed.paragraphSpacing
                attrs.append((paragraph, [.backgroundColor: NSColor.clear, .drawnCode: true]))
                _ = appendRenderedStandaloneBlock(
                    for: token,
                    rawContent: code,
                    image: image,
                    imageBounds: CGRect(x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale),
                    paragraphSpacingBefore: spacing,
                    paragraphSpacing: spacing,
                    alignment: .left,
                    mode: .collapsedSource(markerTexts: []),
                    // There can be many lines, and they'd add up to a gap.
                    collapsedLineHeight: 0.01,
                    ctx: ctx,
                    attrs: &attrs
                )
            case .problem(let message):
                // In the line of the closing fence, which is hidden.
                guard let fence = token.markerRanges.last, fence.length > 0, fence.location > token.range.location else { continue }
                let font = NSFont.systemFont(ofSize: max(10, ctx.baseFont.pointSize * 0.75))
                let text = NSAttributedString(string: message, attributes: [
                    .font: font, .foregroundColor: ctx.configuration.theme.mutedText,
                ])
                let size = CGSize(width: min(ceil(text.size().width), columnWidth(ctx) - 2 * ctx.configuration.codeBlock.horizontalIndent), height: ceil(text.size().height))
                let image = NSImage(size: size, flipped: true) { rect in
                    text.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
                    return true
                }
                attrs.append((fence, [.font: ctx.latexMarkerFont]))
                attrs.append((NSRange(location: fence.location, length: 1), [
                    .latexImage: image,
                    .latexBounds: NSValue(rect: CGRect(x: 0, y: font.descender, width: size.width, height: size.height)),
                ]))
            }
        }
        return attrs
    }

    private static func styleAsides(in token: MarkdownToken, renderer: any CodeBlockRenderer, _ ctx: StylingContext, into attrs: inout [StyledRange]) {
        var found: [StyledRange] = []
        ctx.nsText.enumerateSubstrings(in: token.contentRange, options: .byLines) { line, range, enclosing, _ in
            guard let line, range.length > 0, renderer.isAside(line: line) else { return }
            let font = ctx.services.syntaxHighlighter.codeFont(size: round(ctx.baseFont.pointSize * ctx.configuration.codeBlock.fontSizeScale))
            let height = ceil(font.ascender - font.descender + font.leading)
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            style.minimumLineHeight = height
            style.maximumLineHeight = height
            style.headIndent = ctx.configuration.codeBlock.horizontalIndent
            style.firstLineHeadIndent = style.headIndent
            style.tailIndent = -style.headIndent
            found.append((enclosing, [.paragraphStyle: style, .foregroundColor: ctx.configuration.theme.disabledText]))
        }
        attrs += found
    }

    /// The width pictures are fitted to.
    private static func columnWidth(_ ctx: StylingContext) -> CGFloat {
        let config = ctx.configuration.imageEmbed
        if let container = ctx.layoutBridge?.firstTextContainer {
            let width = container.containerSize.width - container.lineFragmentPadding * 2
            if width > 0, width < config.unreasonableMaxWidth { return width }
        }
        return config.fallbackMaxWidth
    }
}
