import AppKit

/// Works out what text on the clipboard is, to make a note of it.
public enum CopiedText {
    public enum Kind: Equatable, Sendable {
        /// Ordinary text, or markdown.
        case text
        case log
        /// With the language's name for a code block, if it's clear.
        case code(String?)
    }

    /// The text as it goes in a note: logs and code in a code block.
    public static func markdown(_ text: String) -> String {
        switch kind(of: text) {
        case .text: text
        case .log: codeBlock(text)
        case .code(let language): codeBlock(text, language: language)
        }
    }

    /// Around the text as it is, with a fence that's longer than any in it.
    public static func codeBlock(_ text: String, language: String? = nil) -> String {
        var code = text[...]
        while code.last?.isNewline == true { code.removeLast() }
        while let first = code.firstIndex(where: \.isNewline), code[..<first].allSatisfy(\.isWhitespace) { code = code[code.index(after: first)...] }
        let fence = backticks(around: code, atLeast: 3)
        return "\(fence)\(language ?? "")\n\(code)\n\(fence)\n"
    }

    /// More than there are together in the code.
    static func backticks(around code: some StringProtocol, atLeast count: Int) -> String {
        var longest = 0, run = 0
        for character in code {
            run = character == "`" ? run + 1 : 0
            longest = max(longest, run)
        }
        return String(repeating: "`", count: max(count, longest + 1))
    }

    /// A name for a note, from its first heading or line. Nil if there's none
    /// outside code.
    public static func name(for markdown: String) -> String? {
        let title = NoteText.summarizeMarkdown(markdown, fallbackTitle: "").title
        let plain = title.replacingOccurrences(of: #"\\([\\*_`\[\]#>~|.()-])"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"^https?://(www\.)?"#, with: "", options: .regularExpression)
            .map { "/:".contains($0) ? "-" : "[]|#^\\".contains($0) || $0.unicodeScalars.contains { $0.properties.generalCategory == .control } ? " " : String($0) }
            .joined()
        var name = ""
        for word in plain.split(whereSeparator: \.isWhitespace) {
            let longer = name.isEmpty ? String(word) : name + " " + word
            if longer.count > 60 { break }
            name = longer
        }
        if name.isEmpty { name = String(plain.prefix(60)) }
        while name.utf8.count > 200 { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".,;:-")))
        return name.isEmpty ? nil : name
    }

    // MARK: What it is

    /// Text unless it's fairly sure.
    public static func kind(of text: String) -> Kind {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .text }
        // It has code blocks: it's markdown.
        if matches(#"(?m)^ {0,3}(```|~~~)"#, trimmed) { return .text }
        // Enough to tell by.
        let lines = trimmed.split(maxSplits: 400, omittingEmptySubsequences: false, whereSeparator: \.isNewline).prefix(400)
            .filter { !$0.allSatisfy(\.isWhitespace) }.map(ends(of:))
        if let language = document(trimmed, lines) { return .code(language) }
        if isLog(lines) { return .log }
        return isCode(lines) ? .code(language(of: lines)) : .text
    }

    /// A long line without its middle: many of the patterns take four times as
    /// long for twice the length.
    private static func ends(of line: Substring) -> String {
        let start = line.prefix(400), rest = line[start.endIndex...]
        return String(start) + (rest.utf8.count > 400 ? rest.suffix(100) : rest)
    }

    /// The kinds of file that are clear from their start or as a whole.
    private static func document(_ text: String, _ lines: [String]) -> String? {
        if let shebang = first(#"^#!\s*\S*/(?:env\s+(?:-S\s+)?)?([a-z]+)"#, text) {
            return ["sh": "bash", "node": "javascript", "deno": "typescript", "osascript": "applescript"][shebang] ?? shebang
        }
        if let start = text.first, "{[".contains(start), text.contains("\"") || text.hasPrefix("[{"),
           (try? JSONSerialization.jsonObject(with: Data(text.utf8))) != nil { return "json" }
        if matches(#"^(diff --git |Index: \S+\n=+)|(?m)^--- .*\n\+\+\+ .*\n@@ -\d"#, text) || matches(#"^@@ -\d+(,\d+)? \+\d+(,\d+)? @@"#, text) { return "diff" }
        if matches(#"(?i)^<(!doctype html|html[\s>])"#, text) { return "html" }
        if text.hasPrefix("<?xml") { return "xml" }
        if matches(#"^<[A-Za-z][\w:-]*(\s[^<>]*)?/?>"#, text), matches(#"(</[\w:-]+>|/>)$"#, String(text.suffix(200))), share(lines, #"</?[A-Za-z][^<>]*>"#) >= 0.5 {
            return matches(#"(?i)</?(div|span|p|a|ul|li|table|td|h[1-6]|head|body|script|style|img|input|button|form|section|nav)[\s>/]"#, text) ? "html" : "xml"
        }
        if matches(#"^(SELECT\s[\s\S]+\sFROM\s|INSERT INTO\s|UPDATE\s\S+\sSET\s|DELETE FROM\s|CREATE (OR REPLACE |UNIQUE |TEMP(ORARY)? )*(TABLE|INDEX|VIEW|FUNCTION)\s|ALTER TABLE\s|DROP TABLE\s|WITH\s+\w+\s+AS\s*\()"#, text)
            || text.hasSuffix(";") && matches(#"(?i)^(select\s[\s\S]+\sfrom\s|insert into\s|update\s\S+\sset\s|delete from\s|create table\s)"#, text) { return "sql" }
        // `key: value` alone could be anything.
        if share(lines, #"^\s*(- )?[a-z_][\w.-]*:(\s|$)|^\s*- \S|^\s*#|^---$"#) == 1, count(lines, #"^\s*[a-z_][\w.-]*:\s*$"#) >= 1,
           count(lines, #"^\s+(- )?[a-z_][\w.-]*:(\s|$)"#) >= 2 { return "yaml" }
        if count(lines, #"^\[\[?[\w."-]+\]\]?$"#) >= 1, count(lines, #"^[\w.-]+\s*=\s*\S"#) >= 2,
           share(lines, #"^\[\[?[\w."-]+\]\]?$|^[\w."-]+\s*=|^\s*[#;]|^\s+\S|^\]"#) == 1 { return "ini" }
        return nil
    }

    private static let time = #"\d{1,2}:\d{2}:\d{2}([.,]\d+)?"#
    private static let level = #"(?i:\b(trace|debug|info|notice|warn|warning|error|err|fatal|critical|severe)\b)"#
    private static let stamped = regex(#"^\W{0,2}(\d{4}[-/.]\d{2}[-/.]\d{2}[T ]"# + time
        + #"|"# + time + #"\b|\d{1,2}[/.-](\d{1,2}|[A-Z][a-z]{2})[/.-]\d{2,4}[ :T]"# + time
        + #"|(\w{3} )?[A-Z][a-z]{2} +\d{1,2} ("# + time + #")|\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}\b.{0,12}"# + level
        // Android, and seconds since a computer started or 1970.
        + #"|\d{2}-\d{2} "# + time + #"|\[ *\d+\.\d{3,}\]|\d{10}(\.\d+)? )"#)
    private static let leveled = regex(#"^\W?(TRACE|DEBUG|INFO|NOTICE|WARN|WARNING|ERROR|FATAL|CRITICAL|SEVERE)\]?(:|\s|\[|\()"#)
    /// Web servers'.
    private static let access = regex(#"^\S+ \S+ \S+ \[\d{2}/[A-Z][a-z]{2}/\d{4}:"#)
    private static let trace = regex(#"^\s*(at\s+\S+.*[()\d]|File ".*", line \d+|Caused by: |\.\.\. \d+ more|\d+\s+\S+\s+0x[0-9a-f]{6,})|^(Traceback \(most recent call last\)|Exception in thread|thread '.*' panicked at|goroutine \d+ \[)|^([a-z_]\w*\.)*[A-Z]\w*(Error|Exception)(:|$)"#)

    private static func isLog(_ lines: [String]) -> Bool {
        let starts = lines.map { matches(stamped, $0) || matches(access, $0) }
        let stampedCount = starts.filter { $0 }.count
        let leveledCount = lines.filter { matches(leveled, $0) }.count
        let traced = lines.filter { matches(trace, $0) }.count
        if lines.count == 1 { return starts[0] && (matches(level, lines[0]) || matches(access, lines[0])) }
        if traced >= 2, traced * 3 >= lines.count { return true }
        let count = max(stampedCount, leveledCount)
        // An entry can go on for several lines.
        let more = lines.filter { !matches(stamped, $0) && !matches(access, $0) && !matches(leveled, $0) && ($0.first!.isWhitespace || matches(trace, $0)) }.count
        return count >= 2 && Double(max(count, lines.filter { matches(stamped, $0) || matches(access, $0) || matches(leveled, $0) }.count) + more) >= Double(lines.count) * 0.7
    }

    /// Lines like these aren't in ordinary text.
    private static let codeLines = [
        // Ends as a statement or block does.
        #"[;{}]\s*(//.*|#.*)?$|^\s*[})\]]+[,;]?$|[({\[]$|=>$|^\s+.*,$"#,
        #"^\s*(#include\s*[<"]|#(define|if|ifdef|ifndef|endif|pragma)\b|@\w+(\(.*\))?$|import (\w+(\.\w+)*( as \w+)?|[\w{*].* from .*|".*"|static .*)$|from [\w.]+ import |package [\w.]+$|use \w+(::|\\)|using \w+)"#,
        #"^\s*((public|private|internal|fileprivate|open|static|final|override|abstract|async|export|default|pub|mutating|inline|const|virtual)\s+)*(func|def|fn|function|class|struct|enum|interface|protocol|trait|impl|extension|namespace|module|type)\s+\w+.*[({:<=]"#,
        #"^\s*(let|var|const|val|local|my)\s+[\w{(\[$][^=]*(=|:\s*\w)|^\s*((public|private|static|final|const)\s+)+\w"#,
        #"^\s*(if|elif|while|for|else if|switch|with|except|catch|guard)\b.*[:{]$|^\s*(else|try|do|finally|default|loop)\s*[:{]$|^\s*(fi|done|esac|end|then)$|^\s*case\s.*:"#,
        #"^\s*(return|throw|raise|yield|await|defer|break|continue|pass|puts|echo|print)\b(\s*$|.*[()\[\]"$.=+*/;]|\s+\w+$)"#,
        #"^\s*[A-Za-z_$@][\w.\[\]"'$]*(\s*:\s*\w+)?\s*([-+*/|&?:]|\|\||&&)?=\s*\S"#,
        #"^\s*(await\s+)?[A-Za-z_$][\w.$]*[!?]?\(.*\)$|^\s*\??\.\w+[({]"#,
        #"^\s*\$ [a-z./~]|^\s*(sudo|cd|mkdir|git|npm|npx|yarn|pnpm|pip3?|brew|apt|apt-get|docker|kubectl|curl|wget|export|chmod|rm|cp|mv|cargo|swift|go|make|source|ssh)\s+[-\w./~"$@:=+]+(\s+[-\w./~"'$@:=+|&>]+)*$"#,
    ].map { regex($0) }
    private static let comment = regex(#"^\s*(//|/\*|\*/|\* |#($|\s|!)|--\s|<!--)"#)
    /// What markdown and other lists begin with, and sentences end with.
    private static let prose = regex(#"^\s*([-*+] |\d+[.)] |> |#{1,6} \S.*\w$|\|)|^[A-Z][\w'’,]* .*[a-z] .*[.!?:]$"#)

    private static func isCode(_ lines: [String]) -> Bool {
        let told = lines.filter { !matches(comment, $0) }
        guard !told.isEmpty else { return false }
        let features = told.map { line in matches(prose, line) && !line.hasSuffix(";") ? 0 : codeLines.filter { matches($0, line) }.count }
        let likely = features.filter { $0 > 0 }.count
        if told.count == 1 { return features[0] >= 2 || matches(#"^\$ [a-z./~]"#, told[0]) }
        // What's indented under a line of code counts a little.
        return likely >= 2 && features.contains { $0 >= 1 } && Double(likely) >= Double(told.count) * 0.55
    }

    /// What tells the languages from each other.
    private static let languages: [(name: String, signs: [NSRegularExpression])] = [
        ("swift", [#"\bfunc \w+.*(->|\{$)"#, #"\b(guard|if) (let|var) "#, #"^(@testable )?import [A-Z]\w+$"#, #"^\s*(let|var) \w+(: [\[\w<>?\]:. ]+)?( = [^;]*)?( \{)?$"#, #"\b(extension|protocol) \w+.*\{"#, #"@(State|MainActor|Published|Binding|objc|Test|Observable|IBOutlet)\b"#, #"\binit\(.*\{"#, #"\\\("#]),
        ("python", [#"^\s*def \w+\(.*:$"#, #"^\s*from [\w.]+ import |^\s*import [a-z_][\w., ]*$"#, #"^\s*(elif .*|else|try|except.*|finally|with .*|for .* in .*|while .*|if .*):$"#, #"\(self[,)]"#, #"\b(None|True|False)\b"#, #"^\s*class \w+(\(.*\))?:$"#, #"^\s*(print|raise) ?\(|^\s*raise \w+|__\w+__"#]),
        ("typescript", [#"^\s*(export )?(interface|type) \w+.*[{=]"#, #"[\w)?]: (string|number|boolean|any|void|unknown|Promise<|Record<|Array<)"#, #"\bas (const|string|any|unknown)\b"#, #"^\s*(private|public|readonly) \w+(: |\()"#]),
        ("javascript", [#"^\s*(export )?(const|let|var) [\w{\[$, }\]]+ = .*(;|\{|\(|=>)$"#, #"=> ?[\w({\[]|=>$"#, #"\bfunction\b.*\("#, #"\b(console\.|document\.|window\.|require\(|module\.exports)"#, #"===|!=="#, #"^import .* from ['"]"#, #"^\s*(export )?(default )?async function\b"#]),
        ("java", [#"\bpublic (static |final )*(class|void|interface|int|String)\b"#, #"^import (static )?(java|javax|org|com)\.[\w.*]+;$"#, #"\bSystem\.out\."#, #"^\s*(private|protected|public) .*[;{]$"#, #"\bnew \w+(<.*>)?\(.*\);$"#, #"^\s*@Override$"#]),
        ("kotlin", [#"\bfun \w+.*[{=]"#, #"^\s*val \w+"#, #"\bdata class \w+"#]),
        ("c", [#"^\s*#(include|define|ifdef|ifndef)\b"#, #"^\s*(static |const |unsigned )*(int|char|void|float|double|size_t|long) \*?\w+(\(|;| =|\[)"#, #"\b(printf|malloc|free|sizeof|memcpy)\("#, #"\w->\w"#]),
        ("cpp", [#"\bstd::"#, #"^\s*#include <(iostream|vector|string|memory|map|algorithm)>"#, #"\btemplate ?<"#, #"\b(cout|cerr) <<"#, #"^\s*using namespace "#, #"\bnullptr\b"#]),
        ("csharp", [#"^using System"#, #"\bConsole\.Write"#, #"\{ get; "#, #"^namespace [\w.]+;?$"#]),
        ("go", [#"^package \w+$"#, #"^func (\(\w+ \*?\w+\) )?\w+\(.*\{$"#, #"\w+(, \w+)* := "#, #"\bif err != nil"#, #"\bfmt\.\w+\("#]),
        ("rust", [#"\bfn \w+.*(->|\{$)"#, #"\blet mut "#, #"^\s*use (std|crate|super|\w+)::"#, #"\b(println|vec|format|panic)!"#, #"^\s*impl\b.*\{"#, #"&(mut|str|self)\b"#, #"\.unwrap\(\)"#, #"^\s*#\[\w+"#]),
        ("ruby", [#"^\s*def [\w.?!]+(\(.*\))?$"#, #"^\s*end$"#, #"\bdo( \|.*\|)?$"#, #"^\s*(puts|require|attr_accessor|attr_reader) "#, #"@\w+ = "#]),
        ("php", [#"<\?php"#, #"^\s*\$\w+ = .*;$"#, #"\$this->"#]),
        ("bash", [#"^\s*\$ [a-z./~]"#, #"^\s*(if|while) \[\[? "#, #"^\s*(fi|done|esac|then|do)$|; (then|do)$"#, #"^\s*(sudo|cd|mkdir|git|npm|npx|yarn|pip3?|brew|apt|apt-get|docker|kubectl|curl|wget|export|chmod|rm|cp|mv|cargo|make|source|ssh|echo) "#, #"^[A-Z_]+=\S*$"#]),
        ("css", [#"^\s*([.#:@][\w-]+|body|html|a|p|h\d|ul|li|div|span|table|img|input|button|\*)\b([ ,.:>#][\w\s.,:>#()-]*)? ?\{$"#, #"^\s*-{0,2}[a-z-]+: [^;{]+;$"#]),
    ].map { ($0.0, $0.1.map { regex($0) }) }

    private static func language(of lines: [String]) -> String? {
        // What was typed at a prompt, and perhaps what that printed.
        if count(lines, #"^\$ [a-z./~]"#) > 0 { return "bash" }
        var scores: [(name: String, score: Int)] = languages.map { language in
            let counts = language.signs.map { sign in lines.filter { matches(sign, $0) }.count }
            // Different signs say more than one again and again.
            return (language.name, counts.filter { $0 > 0 }.count * 3 + min(counts.reduce(0, +), 6))
        }
        func score(_ name: String) -> Int { scores.first { $0.name == name }?.score ?? 0 }
        // These have all of the other's, and more.
        for (more, less) in [("typescript", "javascript"), ("cpp", "c")] where score(more) >= 4 && score(less) > 0 {
            let sum = score(more) + score(less)
            scores = scores.map { ($0.name, $0.name == more ? sum : $0.name == less ? 0 : $0.score) }
        }
        scores.sort { $0.score > $1.score }
        return scores[0].score >= 5 && scores[0].score >= scores[1].score + 2 ? scores[0].name : nil
    }

    // MARK: Matching

    private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool { matches(regex(pattern), text) }

    private static func first(_ pattern: String, _ text: String) -> String? {
        guard let match = regex(pattern).firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    private static func count(_ lines: [String], _ pattern: String) -> Int {
        let regex = regex(pattern)
        return lines.filter { matches(regex, $0) }.count
    }

    private static func share(_ lines: [String], _ pattern: String) -> Double { Double(count(lines, pattern)) / Double(max(lines.count, 1)) }
}

/// Copied rich text, from apps that don't give HTML, as markdown.
public enum RichTextMarkdown {
    /// Nil if there's nothing in it that plain text doesn't have.
    public static func markdown(from text: NSAttributedString) -> String? {
        let html = html(from: text)
        return HTMLMarkdown.isFormatted(html) ? HTMLMarkdown.markdown(from: html) : nil
    }

    static func html(from text: NSAttributedString) -> String {
        let string = text.string as NSString
        // Headings are larger than most of the text.
        var sizes: [CGFloat: Int] = [:]
        text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { font, range, _ in
            if let font = font as? NSFont { sizes[font.pointSize, default: 0] += range.length }
        }
        let body = sizes.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? 12

        var html = ""
        var lists: [String] = []
        func setLists(_ new: [String]) {
            let shared = zip(lists, new).prefix { $0 == $1 }.count
            for tag in lists[shared...].reversed() { html += "</\(tag)>" }
            for tag in new[shared...] { html += "<\(tag)>" }
            lists = new
        }
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: .byParagraphs) { _, range, _, _ in
            var range = range
            let style = range.length > 0 ? text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle : nil
            let textLists = style?.textLists ?? []
            // The text has the bullet or number too.
            let marker = string.range(of: #"^\t[^\t]{1,8}\t"#, options: .regularExpression, range: range)
            if !textLists.isEmpty, marker.location != NSNotFound {
                range = NSRange(location: NSMaxRange(marker), length: NSMaxRange(range) - NSMaxRange(marker))
            }
            guard !string.substring(with: range).allSatisfy(\.isWhitespace) else { return }
            setLists(textLists.map { list in
                ["decimal", "alpha", "roman", "latin"].contains { list.markerFormat.rawValue.contains($0) } ? "ol" : "ul"
            })
            var inner = ""
            var largest: CGFloat = 0
            text.enumerateAttributes(in: range) { attributes, part, _ in
                let font = attributes[.font] as? NSFont
                largest = max(largest, font?.pointSize ?? 0)
                let traits = font?.fontDescriptor.symbolicTraits ?? []
                var piece = escaped(string.substring(with: part).replacingOccurrences(of: "\u{FFFC}", with: ""))
                if traits.contains(.italic) { piece = "<i>\(piece)</i>" }
                if traits.contains(.bold) { piece = "<b>\(piece)</b>" }
                let link = attributes[.link]
                if let link = (link as? URL)?.absoluteString ?? link as? String { piece = "<a href=\"\(escaped(link))\">\(piece)</a>" }
                inner += piece
            }
            let scale = largest / body
            let tag = !textLists.isEmpty ? "li" : range.length > 200 ? "p" : scale >= 1.6 ? "h1" : scale >= 1.3 ? "h2" : scale >= 1.15 ? "h3" : "p"
            html += "<\(tag)>\(inner)</\(tag)>"
        }
        setLists([])
        return html
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "\u{2028}", with: "<br>")
    }
}
