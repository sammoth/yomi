import Foundation
import Testing
@testable import YomiCore

@Suite struct NoteImageTests {
    @Test func findsBothKinds() {
        let text = "One ![a](x/a.png)\n\n![b|300](<b c.png> \"Title\")\n![[c.png]] ![[d.png|Work/d.png|250x90]]\n![e](my shot.png)"
        let images = NoteImage.all(in: text)
        #expect(images.map(\.target) == ["x/a.png", "b c.png", "c.png", "d.png", "my shot.png"])
        #expect(images.map(\.width) == [nil, 300, nil, 250, nil])
        #expect(images.map(\.isEmbed) == [false, false, true, true, false])
        #expect((text as NSString).substring(with: images[0].range) == "![a](x/a.png)")
    }

    @Test func notInCode() {
        #expect(NoteImage.all(in: "`![a](a.png)`\n```\n![b](b.png)\n```\n![c](c.png)").map(\.target) == ["c.png"])
    }

    @Test func parenthesesInPaths() {
        #expect(NoteImage.all(in: "![a](a(1).png)").map(\.target) == ["a(1).png"])
    }

    @Test func setsWidths() {
        let text = "![a](a.png) ![b|300](b.png) ![[c.png|Work/c.png|80]] ![[d.png]] ![e|f](e.png)"
        #expect(NoteImage.setting([0: 400.4, 1: nil, 2: 90, 3: 50, 4: 10], in: text)
            == "![a|400](a.png) ![b](b.png) ![[c.png|Work/c.png|90]] ![[d.png|50]] ![e|f|10](e.png)")
        #expect(NoteImage.setting([2: nil], in: text) == text.replacingOccurrences(of: "|80", with: ""))
        #expect(NoteImage.setting([:], in: text) == text)
    }

    /// Or `a|600.png` would be taken for a width.
    @Test func namesHaveNoWidth() {
        let folder = URL(fileURLWithPath: "/notes")
        #expect(MarkdownLink.image(folder.appendingPathComponent("a|600.png"), from: folder).hasPrefix("![a600]("))
    }
}
