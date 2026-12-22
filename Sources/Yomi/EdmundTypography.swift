import AppKit
import MarkdownEngine

/// The editor's typography: Edmund's out-of-the-box defaults, mapped onto
/// the engine's settings.
///
/// Edmund's defaults: `EditorTheme.default` plus the shipped `iowan` font preset
/// (Sources/EdmundCore/Model/EditorTheme.swift, Resources/Themes/Font/iowan.json):
///   body      Iowan Old Style 16pt, line height 1.25 → 4pt extra leading per line
///   paragraph 2pt spacing before, 0 after
///   code      system monospaced 14pt (inline, blocks and tables)
///   headings  bold, ×1.5 / ×1.3 / ×1.15 for H1–H3, body size for H4–H6
///   column    12 cm of physical screen width (5 in for US locales)
///   link      #3366E6
enum EdmundTypography {
    /// PostScript name: the engine builds its font with `NSFont(name:size:)`,
    /// which doesn't accept the family name "Iowan Old Style".
    static let fontName = "IowanOldStyle-Roman"
    static let fontSize: CGFloat = 16
    static let codeFontSize: CGFloat = 14
    static let extraLeading: CGFloat = 4
    static let paragraphSpacingBefore: CGFloat = 2

    /// Edmund's spacing and sizes, around `fontName` (the serif default, or
    /// the sans setting).
    static func apply(to config: inout MarkdownEditorConfiguration, fontSize: CGFloat, fontName: String = fontName) {
        let scale = fontSize / Self.fontSize
        let body = NSFont(name: fontName, size: fontSize) ?? .systemFont(ofSize: fontSize)

        // Engine line height = natural line height + lineHeightExtraSpacing.
        // Edmund = natural line height + lineSpacing (4pt at 16pt).
        config.paragraph.lineHeightExtraSpacing = extraLeading * scale

        // The engine's paragraph gap is a fraction of the natural line height;
        // convert Edmund's fixed 2pt into that fraction.
        let naturalLineHeight = ceil(NSLayoutManager().defaultLineHeight(for: body))
        config.paragraph.spacingFactor = (paragraphSpacingBefore * scale) / naturalLineHeight

        // Code at 14/16 of the body size, like Edmund's 14pt next to 16pt.
        config.codeBlock.fontSizeScale = codeFontSize / Self.fontSize
        config.inlineCode.fontSizeScale = codeFontSize / Self.fontSize

        config.headings.fontMultipliers = [1.5, 1.3, 1.15, 1.0, 1.0, 1.0]

        config.theme.link = NSColor(srgbRed: 0x33 / 255.0, green: 0x66 / 255.0, blue: 0xE6 / 255.0, alpha: 1)
    }

    /// 12 cm (or 5 in in US locales) of real screen width, in points: what
    /// Edmund's default "max content width" comes to on this display.
    @MainActor
    static func readingWidth(on screen: NSScreen? = NSScreen.main) -> CGFloat {
        let cm = Locale.current.measurementSystem == .us ? 5.0 * 2.54 : 12.0
        return CGFloat(cm) / 2.54 * physicalPPI(of: screen)
    }

    /// Same calculation as Edmund's `NSScreen.physicalPPI`, including its
    /// 109 PPI fallback.
    @MainActor
    private static func physicalPPI(of screen: NSScreen?) -> CGFloat {
        guard let screen,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { return 109 }
        let mm = CGDisplayScreenSize(CGDirectDisplayID(number.uint32Value))
        guard mm.width > 0 else { return 109 }
        let points = screen.frame.size
        return max(points.width, points.height) / (max(mm.width, mm.height) / 25.4)
    }
}
