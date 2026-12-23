import AppKit
import PDFKit
import Vision

/// The text found in a picture or a PDF, for searching.
public struct FileText: Equatable, Sendable {
    /// A word in a picture.
    public struct Word: Equatable, Sendable {
        /// In `text`.
        public let range: NSRange
        /// From the top left corner, in parts of the picture's size.
        public let box: CGRect
    }

    public let text: String
    /// The line that each page of a PDF starts at.
    public let pages: [Int]
    public let words: [Word]

    public init(_ text: String, pages: [Int] = [], words: [Word] = []) {
        self.text = text
        self.pages = pages
        self.words = words
    }

    /// The page a line is on, from 1. Nil in a picture.
    public func page(ofLine line: Int) -> Int? { pages.lastIndex { $0 <= line }.map { $0 + 1 } }

    /// Where part of the text is in the picture: a box for each line of it.
    public func boxes(for range: NSRange) -> [CGRect] {
        let ns = text as NSString
        var boxes: [CGRect] = []
        var end: Int?
        for word in words {
            let part = NSIntersectionRange(word.range, range)
            guard part.length > 0 else { continue }
            // Letters are taken to be equally wide.
            let letter = word.box.width / CGFloat(word.range.length)
            let box = CGRect(x: word.box.minX + CGFloat(part.location - word.range.location) * letter, y: word.box.minY,
                             width: CGFloat(part.length) * letter, height: word.box.height)
            if let end, end <= part.location, !ns.substring(with: NSRange(location: end, length: part.location - end)).contains("\n") {
                boxes[boxes.count - 1] = boxes[boxes.count - 1].union(box)
            } else {
                boxes.append(box)
            }
            end = part.upperBound
        }
        return boxes
    }

    /// Where the lines of a string are, without what ends them.
    public static func lines(of string: String) -> [NSRange] {
        let ns = string as NSString
        var lines: [NSRange] = []
        var next = 0
        while next < ns.length {
            var start = 0, end = 0
            ns.getLineStart(&start, end: &next, contentsEnd: &end, for: NSRange(location: next, length: 0))
            lines.append(NSRange(location: start, length: end - start))
        }
        return lines
    }

    // MARK: Reading

    static func isRead(_ kind: NoteKind) -> Bool { kind == .image || kind == .pdf }

    /// The text in a file's contents; nil if they can't be read. Blocking,
    /// and it takes a while.
    static func read(_ data: Data, kind: NoteKind, isSVG: Bool = false) -> FileText? {
        if kind == .pdf { return PDFDocument(data: data).flatMap(read) }
        return (isSVG ? drawing(data) : picture(data)).flatMap(read)
    }

    /// Only the text it has: scanned pages have none.
    private static func read(_ document: PDFDocument) -> FileText? {
        if document.isLocked { return nil }
        var lines: [String] = [], pages: [Int] = []
        for i in 0..<document.pageCount {
            autoreleasepool {
                pages.append(lines.count)
                let string = document.page(at: i)?.string ?? ""
                lines += Self.lines(of: string).map { (string as NSString).substring(with: $0) }
            }
        }
        return FileText(lines.joined(separator: "\n"), pages: pages)
    }

    /// Upright, and no larger than it needs to be.
    private static func picture(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 30_000,
        ] as CFDictionary)
    }

    private static func drawing(_ data: Data) -> CGImage? {
        guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = 2400 / max(image.size.width, image.size.height)
        let (width, height) = (Int(image.size.width * scale), Int(image.size.height * scale))
        guard let context = CGContext(data: nil, width: max(width, 3), height: max(height, 3), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: context.width, height: context.height)
        context.setFillColor(.white)
        context.fill(rect)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: rect)
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    /// The largest picture that small text is still recognised in. In very
    /// tall ones, there's none at all.
    private static let piece = (width: 2560, height: 2000)
    /// Wider ones are screens full of small text, where shrinking them to a
    /// piece's width loses too much. A photo isn't as wide, and breaking its
    /// lines in two would be worse.
    private static let widest = 4200
    private static let overlap = 200

    /// Reads it in pieces, which overlap by more than a line's height.
    private static func read(_ image: CGImage) -> FileText? {
        // Too small for any.
        if min(image.width, image.height) < 8 { return FileText("") }
        let isWide = image.width > widest
        let scale = isWide ? 1 : min(1, CGFloat(piece.width) / CGFloat(image.width))
        let columns = parts(of: image.width, size: isWide ? piece.width : image.width)
        let rows = parts(of: image.height, size: Int(CGFloat(piece.height) / scale))
        var text = "", words: [Word] = []
        for column in columns {
            for row in rows {
                guard let piece = image.cropping(to: CGRect(x: column.start, y: row.start, width: column.size, height: row.size)).flatMap({ scaled($0, by: scale) }) else { return nil }
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                request.automaticallyDetectsLanguage = true
                do { try VNImageRequestHandler(cgImage: piece).perform([request]) } catch { return nil }
                for line in request.results ?? [] {
                    guard let string = line.topCandidates(1).first else { continue }
                    var length = text.isEmpty ? 0 : text.utf16.count + 1
                    var line = ""
                    for word in string.string.split(whereSeparator: \.isWhitespace) {
                        guard let box = try? string.boundingBox(for: word.startIndex..<word.endIndex)?.boundingBox else { continue }
                        let (x, y) = (CGFloat(column.start) + box.minX * CGFloat(column.size), CGFloat(row.start) + (1 - box.maxY) * CGFloat(row.size))
                        let (width, height) = (box.width * CGFloat(column.size), box.height * CGFloat(row.size))
                        // Where pieces overlap, each has the words in its half.
                        guard column.has(x + width / 2), row.has(y + height / 2) else { continue }
                        if !line.isEmpty { line += " "; length += 1 }
                        line += word
                        words.append(Word(range: NSRange(location: length, length: word.utf16.count),
                                          box: CGRect(x: x / CGFloat(image.width), y: y / CGFloat(image.height),
                                                      width: width / CGFloat(image.width), height: height / CGFloat(image.height))))
                        length += word.utf16.count
                    }
                    if !line.isEmpty { text += (text.isEmpty ? "" : "\n") + line }
                }
            }
        }
        return FileText(text, words: words)
    }

    /// One of the pieces along a side of a picture.
    private struct Part {
        let start: Int, size: Int
        /// What's between these is this one's.
        let from: CGFloat, to: CGFloat

        func has(_ position: CGFloat) -> Bool { position >= from && position < to }
    }

    private static func parts(of length: Int, size: Int) -> [Part] {
        guard length > size else { return [Part(start: 0, size: length, from: -.infinity, to: .infinity)] }
        // As many as it takes, all as large.
        let count = Int((Double(length - overlap) / Double(size - overlap)).rounded(.up))
        let step = Double(length - size) / Double(count - 1)
        let starts = (0..<count).map { Int(Double($0) * step) }
        func middle(_ i: Int) -> CGFloat { CGFloat(starts[i] + starts[i - 1] + size) / 2 }
        return starts.indices.map { i in
            Part(start: starts[i], size: size, from: i == 0 ? -.infinity : middle(i), to: i == count - 1 ? .infinity : middle(i + 1))
        }
    }

    private static func scaled(_ image: CGImage, by scale: CGFloat) -> CGImage? {
        if scale >= 1 { return image }
        let (width, height) = (max(Int(CGFloat(image.width) * scale), 3), max(Int(CGFloat(image.height) * scale), 3))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

/// As it's kept: a word is six numbers.
extension FileText: Codable {
    private enum Key: String, CodingKey { case version, text, pages, words }
    /// Text kept by another version is read again.
    private static let version = 1

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        guard try values.decode(Int.self, forKey: .version) == Self.version else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: values, debugDescription: "Another version")
        }
        let text = try values.decode(String.self, forKey: .text)
        let length = text.utf16.count
        self.init(text, pages: try values.decodeIfPresent([Int].self, forKey: .pages) ?? [],
                  words: try (values.decodeIfPresent([[Double]].self, forKey: .words) ?? []).compactMap { n in
            guard n.count == 6, let start = Int(exactly: n[0]), let count = Int(exactly: n[1]),
                  start >= 0, count > 0, start <= length, count <= length - start else { return nil }
            return Word(range: NSRange(location: start, length: count), box: CGRect(x: n[2], y: n[3], width: n[4], height: n[5]))
        })
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: Key.self)
        try values.encode(Self.version, forKey: .version)
        try values.encode(text, forKey: .text)
        if !pages.isEmpty { try values.encode(pages, forKey: .pages) }
        if !words.isEmpty {
            func short(_ n: CGFloat) -> Double { (Double(n) * 100_000).rounded() / 100_000 }
            try values.encode(words.map {
                [Double($0.range.location), Double($0.range.length), short($0.box.minX), short($0.box.minY), short($0.box.width), short($0.box.height)]
            }, forKey: .words)
        }
    }
}
