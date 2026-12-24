import AppKit
import Testing
@testable import YomiCore

@Suite struct CopiedTextTests {
    @Test(arguments: [
        ("swift", "func greet(_ name: String) -> String {\n    guard let first = name.first else { return \"\" }\n    return \"Hello \\(first)\"\n}"),
        ("swift", "import SwiftUI\n\nstruct RowView: View {\n    @State private var isOn = false\n\n    var body: some View {\n        Toggle(\"On\", isOn: $isOn)\n            .padding()\n    }\n}"),
        ("python", "import os\nfrom pathlib import Path\n\ndef main():\n    # Every file\n    for path in Path('.').iterdir():\n        if path.is_dir():\n            print(path)\n\nif __name__ == '__main__':\n    main()"),
        ("python", "x = np.linspace(0, 1, 100)\ny = np.sin(x)\nfor i in range(10):\n    print(y[i])\nwhile True:\n    pass"),
        ("javascript", "const express = require('express');\nconst app = express();\n\napp.get('/', (req, res) => {\n  res.send('Hi');\n});"),
        ("typescript", "interface User {\n  id: number;\n  name: string;\n}\n\nexport const load = async (id: number): Promise<User> => {\n  return fetch(`/u/${id}`).then(r => r.json());\n}"),
        ("java", "public class Main {\n    public static void main(String[] args) {\n        System.out.println(\"Hi\");\n    }\n}"),
        ("c", "#include <stdio.h>\n\nint main(void) {\n    printf(\"hi\\n\");\n    return 0;\n}"),
        ("cpp", "#include <iostream>\nint main() {\n    std::cout << \"hi\";\n    int x = 1;\n    return 0;\n}"),
        ("go", "package main\n\nimport \"fmt\"\n\nfunc main() {\n\tx, err := run()\n\tif err != nil {\n\t\tfmt.Println(err)\n\t}\n}"),
        ("rust", "fn main() {\n    let mut v = vec![1, 2];\n    v.push(3);\n    println!(\"{:?}\", v);\n}"),
        ("ruby", "class Dog\n  def initialize(name)\n    @name = name\n  end\n\n  def bark\n    puts \"Woof\"\n  end\nend"),
        ("bash", "#!/bin/sh\necho hi"),
        ("bash", "cd ~/code\ngit pull\nnpm install\nnpm run build"),
        ("bash", "$ brew install neovim"),
        ("bash", "if [ -f x ]; then\n  rm x\nfi\nfor f in *.txt; do\n  mv \"$f\" out/\ndone"),
        ("css", ".card {\n  color: red;\n  margin: 0 auto;\n}\n\n.card a:hover {\n  color: blue;\n}"),
        ("json", "{\"name\": \"yomi\", \"tags\": [\"a\", \"b\"]}"),
        ("json", "[\n  {\"id\": 1},\n  {\"id\": 2}\n]"),
        ("html", "<div class=\"a\">\n  <p>Hi</p>\n</div>"),
        ("xml", "<?xml version=\"1.0\"?>\n<a><b/></a>"),
        ("sql", "SELECT id, name\nFROM users\nWHERE age > 3\nORDER BY name"),
        ("yaml", "services:\n  web:\n    image: nginx\n    ports:\n      - \"80:80\"\n  db:\n    image: postgres"),
        ("ini", "[package]\nname = \"yomi\"\nversion = \"0.1.0\"\n\n[dependencies]\nserde = \"1\""),
        ("diff", "diff --git a/x b/x\nindex 1..2 100644\n--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+b"),
    ]) func code(_ language: String, _ text: String) {
        #expect(CopiedText.kind(of: text) == .code(language))
    }

    @Test func codeInNoClearLanguage() {
        #expect(CopiedText.kind(of: "total = price * count;\nshow(total);") == .code(nil))
    }

    @Test(arguments: [
        "2026-12-23 17:45:01 INFO Starting\n2026-12-23 17:45:02 ERROR Failed to connect\n2026-12-23 17:45:03 INFO Retrying",
        "2026-12-23T17:45:01.123Z starting up\n2026-12-23T17:45:01.456Z ready",
        "[17:45:01] build started\n[17:45:09] build finished",
        "Dec 23 17:45:01 mac kernel[0]: wake\nDec 23 17:45:02 mac launchd[1]: started",
        "INFO: Server started\nWARNING: No config\nERROR: Giving up",
        "127.0.0.1 - - [23/Dec/2026:17:45:01 +0000] \"GET / HTTP/1.1\" 200 612\n127.0.0.1 - - [23/Dec/2026:17:45:02 +0000] \"GET /a HTTP/1.1\" 404 12",
        "2026-12-23 17:45:01 ERROR Boom\njava.lang.IllegalStateException: no\n    at com.x.Main.run(Main.java:12)\n    at com.x.Main.main(Main.java:5)\n2026-12-23 17:45:02 INFO Bye",
        "Traceback (most recent call last):\n  File \"a.py\", line 3, in <module>\n    main()\n  File \"a.py\", line 2, in main\n    1/0\nZeroDivisionError: division by zero",
        "2026-12-23 17:45:01 ERROR one line",
    ]) func logs(_ text: String) {
        #expect(CopiedText.kind(of: text) == .log)
    }

    @Test(arguments: [
        "Just a sentence.",
        "Buy milk",
        "https://example.com/a/b?c=d",
        "Hi Anna,\n\nThanks for the notes; they were very useful. If you have time tomorrow, let me know:\n\n- the budget\n- the date\n\nBest,\nTom",
        "# Plan\n\nPlant the garlic.\n\n- [ ] Buy eggs\n- [x] Call home\n\nSee [the site](https://x.y).",
        "Use this:\n\n```swift\nlet x = 1\nlet y = 2\n```",
        "# Heading\n## Another\ntext",
        "10:30 Standup\n11:00 Dentist\n12:15 Lunch with Sam",
        "2026-12-23 Bought eggs\n2026-12-24 Sold eggs",
        "2026-12-23 17:45 Met Anna\n2026-12-24 09:10 Met Tom",
        "Groceries:\n  - eggs\n  - milk",
        "Name: Anna\nPhone: 555 1234\nCity: Oslo",
        "name: Anna\nphone: 555 1234\ncity: Oslo",
        "Dear all,\nplease return the forms by Friday,\nimport duties have changed,\nand let me know if it is a problem,\nregards",
        "let me know\nwhile you wait\nreturn the book\nfor example",
        "[x] done\n[ ] not done",
        "[1, 2]",
        "Select one from the list below",
        "The total (with tax) is 5 = 3 + 2.\nSee f(x) for more.",
        "Error: the printer is on fire",
        "Two roads diverged in a yellow wood,\nAnd sorry I could not travel both\nAnd be one traveler, long I stood\nAnd looked down one as far as I could",
        "| a | b |\n|---|---|\n| 1 | 2 |",
        "1. Open the app\n2. Click Save (or press Return)\n3. Wait",
        "Name\tAge\nAnna\t31\nTom\t29",
        "Remember to go shopping\ngo running\nmake dinner.\nCall mum",
        "I ate 3 {weird} things; then left",
        "", "\n \n",
    ]) func ordinaryText(_ text: String) {
        #expect(CopiedText.kind(of: text) == .text)
        #expect(CopiedText.markdown(text) == text)
    }

    @Test func codeKeepsItsTextInALongerFence() {
        #expect(CopiedText.codeBlock("\n  a  \n\n  b\n\n") == "```\n  a  \n\n  b\n```\n")
        #expect(CopiedText.codeBlock("x ``` y", language: "swift") == "````swift\nx ``` y\n````\n")
    }

    @Test func names() {
        #expect(CopiedText.name(for: "# The **big** plan\n\ntext") == "The big plan")
        #expect(CopiedText.name(for: "\n\nBuy eggs/milk: today.\nmore") == "Buy eggs-milk- today")
        #expect(CopiedText.name(for: "https://www.example.com/a") == "example.com-a")
        #expect(CopiedText.name(for: "```\ncode\n```\n") == nil)
        #expect(CopiedText.name(for: "a \\[b\\] #c") == "a b c")
        let long = CopiedText.name(for: String(repeating: "word ", count: 40))!
        #expect(long.count <= 60 && long.hasSuffix("word"))
        #expect(CopiedText.name(for: String(repeating: "é", count: 500))!.utf8.count <= 200)
    }

    @Test func html() {
        func markdown(_ html: String) -> String? { HTMLMarkdown.markdown(from: html) }
        #expect(markdown("<h2><b>Title</b></h2><p>One <b>two </b>and <i>three</i>, <a href=\"https://x.y\">four</a>.</p><ul><li>a<ul><li>b</li></ul></li></ul>")
            == "## Title\n\nOne **two** and *three*, [four](https://x.y).\n\n- a\n\t- b")
        #expect(markdown("<meta charset='utf-8'><b style=\"font-weight:normal;\" id=\"docs-internal-guid-1\"><p><span style=\"font-weight:400;\">Some </span><span style=\"font-weight:700;\">bold</span><span style=\"font-style:italic\"> text</span></p></b>")
            == "Some **bold** *text*")
        #expect(markdown("<p>snake_case &mdash; 2 * 3<a href=\"#\"></a></p>") == "snake_case \u{2014} 2 \\* 3")
        #expect(markdown("<table><tr><th>a</th><th>b</th></tr><tr><td>1</td><td>2</td></tr></table>") == "| a | b |\n|---|---|\n| 1 | 2 |")
        #expect(markdown("plain") == nil)
    }

    @Test func formattedHTML() {
        #expect(HTMLMarkdown.isFormatted("<p>a <strong>b</strong></p>"))
        #expect(HTMLMarkdown.isFormatted("<div><span><a href='https://x.y'>z</a></span></div>"))
        #expect(HTMLMarkdown.isFormatted("<span style='font-weight: 700'>a</span>"))
        // Ordinary text from a browser, and code from an editor.
        #expect(!HTMLMarkdown.isFormatted("<meta charset='utf-8'><span style=\"color: red; font-weight: 400\">a</span>"))
        #expect(!HTMLMarkdown.isFormatted("<p>a</p><p>b</p>"))
        #expect(!HTMLMarkdown.isFormatted("<b style='font-weight:normal'><p>a</p></b>"))
        #expect(!HTMLMarkdown.isFormatted("<pre><b>a</b></pre>"))
    }

    @Test func richText() throws {
        func font(_ size: CGFloat, bold: Bool = false) -> NSFont { bold ? .boldSystemFont(ofSize: size) : .systemFont(ofSize: size) }
        let text = NSMutableAttributedString(string: "Title\n", attributes: [.font: font(24, bold: true)])
        text.append(.init(string: "Some <plain> and ", attributes: [.font: font(12)]))
        text.append(.init(string: "bold", attributes: [.font: font(12, bold: true)]))
        text.append(.init(string: " and ", attributes: [.font: font(12)]))
        text.append(.init(string: "link", attributes: [.font: font(12), .link: URL(string: "https://x.y")!]))
        text.append(.init(string: ".\n", attributes: [.font: font(12)]))
        let list = NSMutableParagraphStyle()
        list.textLists = [NSTextList(markerFormat: .disc, options: 0)]
        text.append(.init(string: "\t\u{2022}\tone\n\t\u{2022}\ttwo\n", attributes: [.font: font(12), .paragraphStyle: list]))
        // As it is on the clipboard.
        let data = try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        let read = try NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
        #expect(RichTextMarkdown.markdown(from: read) == "# Title\n\nSome <plain> and **bold** and [link](https://x.y).\n\n- one\n- two")
        #expect(RichTextMarkdown.markdown(from: NSAttributedString(string: "a\nb", attributes: [.font: font(12)])) == nil)
    }

    @Test func longTextIsQuick() {
        let words = String(repeating: "word and from other ", count: 10_000)
        let texts: [(String, CopiedText.Kind)] = [
            (words, .text), ("Select " + words, .text), ("select " + words + ";", .code("sql")),
            ("let key = \"" + String(repeating: "0f3a", count: 50_000) + "\"\nlet other = f(key)\nreturn other;", .code(nil)),
            ("<a>" + String(repeating: "<b c=\"d\">e</b>", count: 10_000) + "</a>", .code("html")),
        ]
        let clock = ContinuousClock()
        for (text, kind) in texts {
            var found: CopiedText.Kind?
            let time = clock.measure { found = CopiedText.kind(of: text); _ = CopiedText.name(for: CopiedText.markdown(text)) }
            if case .code(nil) = kind { if case .code = found {} else { Issue.record("\(found as Any)") } } else { #expect(found == kind) }
            #expect(time < .seconds(5), "\(text.prefix(20)) took \(time)")
        }
    }

    @Test func htmlKeepsAllText() {
        func markdown(_ html: String) -> String? { HTMLMarkdown.markdown(from: html) }
        #expect(markdown("<pre>line 1<br>line 2</pre>") == "```\nline 1\nline 2\n```")
        #expect(markdown("<pre>a\n```\nb</pre>") == "````\na\n```\nb\n````")
        #expect(markdown("<p><code>a`b</code> <code>`c`</code></p>") == "``a`b`` `` `c` ``")
        #expect(markdown("<table><tr><td><p>One</p><p>Two</p></td><td><div>a</div><div>b|c</div></td></tr></table>") == "| One Two | a b\\|c |\n|---|---|")
        #expect(markdown("<table><tr><td>a<table><tr><td>in</td><td>side</td></tr></table></td><td>b</td></tr></table>") == "| a in side | b |\n|---|---|")
        #expect(markdown("<dl><dt>Term</dt><dd>Definition</dd></dl>") == "Term\n\nDefinition")
        #expect(markdown("<ul><li>Plain<ul><li><input type=checkbox checked>Done</li></ul></li></ul>") == "- Plain\n\t- [x] Done")
        #expect(markdown("<p>a</p><script>if (a<b) { x('<p>') }</SCRIPT><style>a<b</style><p>c</p>") == "a\n\nc")
        #expect(markdown("<p>a</p><script>a<b") == "a")
        #expect(markdown("<p><em><strong>x</strong></em> <strong><em>y</em></strong> <b><strong>z</strong></b> <i><em>w</em></i></p>") == "***x*** ***y*** **z** *w*")
    }
}
