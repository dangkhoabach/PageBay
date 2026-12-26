import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Vision

/// A line of recognised text and its place on the upright page, from 0 to 1.
public struct TextLine: Codable, Equatable, Sendable {
    public var text: String
    public var box: CGRect
    /// Quarters against the clock the text is turned by.
    public var turn: Int

    public init(text: String, box: CGRect, turn: Int = 0) {
        self.text = text
        self.box = box
        self.turn = turn
    }
}

/// A line with everything the recogniser thought it might say.
struct Reading: Sendable {
    var line: TextLine
    var alternatives: [String]
}

public struct RecognitionResult: Codable, Equatable, Sendable {
    /// Pages that got a text layer.
    public var recognised: Int
    /// Pages left alone because they already have text.
    public var alreadyText: Int
    /// Pages with nothing to read, such as the blank back of a sheet.
    public var empty: Int
}

enum Recogniser {
    static let resolution = 150.0

    static var languages: [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        return (try? request.supportedRecognitionLanguages()) ?? []
    }

    /// A few characters are a scanner app's stamp, not the page's text.
    static func hasText(_ page: PDFPage) -> Bool {
        let text = page.string ?? ""
        return text.unicodeScalars.lazy.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.prefix(30).count >= 30 && !isMisread(text, page)
    }

    /// Vietnamese that a scanner read as if it were English: "Quy dinh nay quy
    /// dinh ve". Such words find nothing and are of no use to anyone.
    private static func isMisread(_ text: String, _ page: PDFPage) -> Bool {
        looksMisread(text) && page.pageRef.map { PageGlyphs($0).isScan } ?? false
    }

    static func looksMisread(_ text: String) -> Bool {
        let words = text.precomposedStringWithCanonicalMapping.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 1 }
        guard words.count >= 8 else { return false }
        let accented = words.count { word in word.unicodeScalars.contains { (0xC0...0x1B0).contains($0.value) || (0x1EA0...0x1EF9).contains($0.value) } }
        let bare = words.filter { bareSyllables.contains($0) }
        return Double(accented) < Double(words.count) * 0.35 && Double(bare.count) >= Double(words.count) * 0.08 && Set(bare).count >= 3
    }

    /// Common in any Vietnamese paper, and not words of English.
    private static let bareSyllables: Set<String> = [
        "cac", "cap", "chi", "chinh", "cho", "co", "cong", "cua", "dan", "dich", "dien", "dieu", "dinh", "doi", "dong", "duoc", "duong", "giao", "hanh", "hien", "hieu", "hoac", "hoat", "khac", "khi", "khoan", "khong",
        "kinh", "lam", "luat", "nam", "ngay", "nghi", "nguoi", "nha", "nhan", "nhu", "nuoc", "phai", "phap", "phu", "quan", "quoc", "quyen", "quyet", "quy", "sau", "sinh", "tai", "thang", "thanh", "theo", "thi", "thong", "thu",
        "thuc", "tinh", "tri", "trinh", "trong", "truong", "tu", "va", "van", "ve", "viec", "viet", "voi", "xa",
    ]

    /// For every page of a file, a hundred at a time and several hundreds at
    /// once. Each hundred opens the document anew: it keeps the text of every
    /// page it was asked for, and only one thread may ask it.
    static func hasText(in file: URL, pageCount: Int) throws -> [Bool] {
        let parts = (pageCount + 99) / 100, queue = Shared(0..<parts), found = Shared([Int: [Bool]]())
        DispatchQueue.concurrentPerform(iterations: min(parts, ProcessInfo.processInfo.activeProcessorCount / 2 + 1)) { _ in
            while let part = queue.change({ $0.popFirst() }) {
                autoreleasepool {
                    guard let document = PDFDocument(url: file) else { return }
                    let pages = (part * 100..<min(part * 100 + 100, pageCount)).map { index in autoreleasepool { document.page(at: index).map(hasText) ?? false } }
                    found.change { $0[part] = pages }
                }
            }
        }
        let pages = found.value
        guard pages.count == parts else { throw Failure(.damaged) }
        return (0..<parts).flatMap { pages[$0] ?? [] }
    }

    /// Lines are cut where a column of a table ends: next to each other, the
    /// words of two cells read like one sentence.
    static func lines(in image: CGImage, languages: [String], ruled: Ruled = Ruled()) throws -> [Reading] {
        let found = try read(image, languages: languages)
        var readings = found.flatMap { found -> [Reading] in
            let readings = found.topCandidates(10), box = found.boundingBox
            guard let first = readings.first else { return [] }
            // Text may stand on its side, on a page that was scanned like that.
            let along = CGVector(dx: (found.topRight.x - found.topLeft.x) * Double(image.width), dy: (found.topRight.y - found.topLeft.y) * Double(image.height))
            let turn = abs(along.dy) > abs(along.dx) ? along.dy > 0 ? 1 : -1 : 0
            func reading(_ text: String, _ box: CGRect, _ all: [String]) -> Reading { Reading(line: TextLine(text: text.precomposedStringWithCanonicalMapping, box: box, turn: turn), alternatives: all) }
            let (from, to, across, height) = turn == 0 ? (box.minX, box.maxX, box.midY, box.height) : (box.minY, box.maxY, box.midX, box.width)
            let cuts = (turn == 0 ? ruled.uprights : ruled.levels).filter { $0.place > from + height * 0.3 && $0.place < to - height * 0.3 && $0.from < across && $0.to > across }.map(\.place)
            let parts = cuts.isEmpty ? [] : cut(first, at: cuts, isUpright: turn == 0)
            guard parts.count > 1 else { return [reading(first.string, box, readings.map(\.string))] }
            return parts.map { reading($0.text, turn == 0 ? CGRect(x: $0.from, y: box.minY, width: $0.to - $0.from, height: box.height) : CGRect(x: box.minX, y: $0.from, width: box.width, height: $0.to - $0.from), [$0.text]) }
        }
        // The second look needs the page upright.
        let turn = [1, -1].first { turn in readings.count { $0.line.turn == turn } * 2 > readings.count } ?? 0
        guard let upright = turned(image, by: -turn) else { return readings }
        for index in readings.indices { readings[index].line.box = turned(readings[index].line.box, by: -turn) }
        for reading in try missed(in: upright, beside: found.map { turned($0.boundingBox, by: -turn) }, readings, languages: languages) { insert(reading, turn, into: &readings) }
        for index in readings.indices { readings[index].line.box = turned(readings[index].line.box, by: turn) }
        return readings
    }

    /// By quarters against the clock.
    private static func turned(_ box: CGRect, by turn: Int) -> CGRect {
        switch turn {
        case 1: CGRect(x: 1 - box.maxY, y: box.minX, width: box.height, height: box.width)
        case -1: CGRect(x: box.minY, y: 1 - box.maxX, width: box.height, height: box.width)
        default: box
        }
    }

    private static func turned(_ image: CGImage, by turn: Int) -> CGImage? {
        guard turn != 0 else { return image }
        let (width, height) = (image.height, image.width)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return nil }
        context.translateBy(x: turn > 0 ? Double(width) : 0, y: turn > 0 ? 0 : Double(height))
        context.rotate(by: Double(turn) * .pi / 2)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    private static func read(_ image: CGImage, languages: [String]) throws -> [VNRecognizedTextObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = true
        // An error must end the job: an empty page would look like a blank one.
        do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch { throw Failure(.recogniserFailed, "\((error as NSError).code)") }
        return request.results ?? []
    }

    /// A second look at the ink that the first one passed over.
    private static func missed(in image: CGImage, beside boxes: [CGRect], _ readings: [Reading], languages: [String]) throws -> [Reading] {
        guard var search = Missed(image) else { return [] }
        let places = search.places(beside: boxes)
        return try dots(places.dots, readings, in: image) + words(places.words, search, languages: languages)
    }

    /// As many dots as fit, for letters as large as those of the lines.
    private static func dots(_ places: [CGRect], _ readings: [Reading], in image: CGImage) -> [Reading] {
        let sizes = readings.compactMap { reading -> Double? in
            let width = Typesetter.width(of: reading.line.text, "TimesNewRomanPSMT", 1)
            return reading.line.text.count > 10 && width > 0 ? reading.line.box.width * Double(image.width) / width : nil
        }.sorted()
        guard !sizes.isEmpty else { return [] }
        return places.map { place in
            let text = String(repeating: ".", count: max(3, Int(place.width * Double(image.width) / sizes[sizes.count / 2] * 4)))
            return Reading(line: TextLine(text: text, box: place), alternatives: [text])
        }
    }

    private static func words(_ places: [CGRect], _ search: Missed, languages: [String]) throws -> [Reading] {
        guard !places.isEmpty, let sheet = search.sheet(of: places) else { return [] }
        let found = try read(sheet.image, languages: languages)
        return zip(places, sheet.rows).compactMap { place, row in
            let lines = found.filter { $0.boundingBox.midY > row.minY && $0.boundingBox.midY < row.maxY }.compactMap { line in line.topCandidates(1).first.map { (text: $0.string, from: Double(line.boundingBox.minX), confidence: $0.confidence) } }
            guard lines.allSatisfy({ $0.confidence >= 0.5 }), let words = Missed.words(lines.map { ($0.text, $0.from) }, in: row) else { return nil }
            let text = words.precomposedStringWithCanonicalMapping
            return Reading(line: TextLine(text: text, box: place), alternatives: [text])
        }
    }

    /// Where it would be read: after what stands on its left or else above it.
    private static func insert(_ reading: Reading, _ turn: Int, into readings: inout [Reading]) {
        var reading = reading
        reading.line.turn = turn
        let box = reading.line.box
        // Dots go on with the ones a line ends or begins with.
        if reading.line.text.allSatisfy({ $0 == "." }) {
            func join(_ index: Int, _ text: String) {
                (reading.line.text, reading.line.box) = (text, readings[index].line.box.union(reading.line.box))
                reading.alternatives = [text]
                readings.remove(at: index)
            }
            func touches(_ index: Int, _ gap: Double) -> Bool { let other = readings[index].line.box; return other.minY < box.midY && other.maxY > box.midY && abs(gap) < box.height * 0.6 }
            let before = readings.indices.first { readings[$0].line.text.hasSuffix(".") && touches($0, readings[$0].line.box.maxX - box.minX) }
            if let before { join(before, readings[before].line.text + reading.line.text) }
            let after = readings.indices.first { readings[$0].line.text.hasPrefix(".") && touches($0, readings[$0].line.box.minX - box.maxX) }
            if let after { join(after, reading.line.text + readings[after].line.text) }
        }
        func isBeside(_ other: CGRect) -> Bool { other.minY < box.midY && other.maxY > box.midY && other.maxX <= box.midX }
        func isAbove(_ other: CGRect) -> Bool { other.minY >= box.midY && other.minX < box.maxX && other.maxX > box.minX }
        let index = readings.indices.filter { isBeside(readings[$0].line.box) }.max { readings[$0].line.box.maxX < readings[$1].line.box.maxX }
            ?? readings.indices.filter { isAbove(readings[$0].line.box) }.min { readings[$0].line.box.minY < readings[$1].line.box.minY }
        readings.insert(reading, at: index.map { $0 + 1 } ?? 0)
    }

    private static func cut(_ text: VNRecognizedText, at cuts: [Double], isUpright: Bool) -> [(text: String, from: Double, to: Double)] {
        var parts: [(cell: Int, text: String, from: Double, to: Double)] = []
        for word in text.string.split(separator: " ") {
            guard let box = try? text.boundingBox(for: word.startIndex..<word.endIndex)?.boundingBox else { return [] }
            let (from, to) = isUpright ? (box.minX, box.maxX) : (box.minY, box.maxY), cell = cuts.count { $0 < (from + to) / 2 }
            if let last = parts.last, last.cell == cell {
                parts[parts.count - 1].text += " " + word
                (parts[parts.count - 1].from, parts[parts.count - 1].to) = (min(last.from, from), max(last.to, to))
            } else { parts.append((cell, String(word), from, max(to, from + 0.001))) }
        }
        return parts.map { ($0.text, $0.from, $0.to) }
    }

    /// The lines of tables on a scan, from 0 to 1.
    struct Ruled: Sendable {
        typealias Line = (place: Double, from: Double, to: Double)
        var uprights: [Line] = [], levels: [Line] = []
    }

    static func ruled(_ page: CGPDFPage) -> Ruled {
        let size = uprightSize(of: page)
        guard let picture = ScanPicture(page, size: size, transform: page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true)) else { return Ruled() }
        return Ruled(uprights: picture.rules.filter(\.isUpright).map { ($0.start.x / size.width, min($0.start.y, $0.end.y) / size.height, max($0.start.y, $0.end.y) / size.height) },
                     levels: picture.rules.filter(\.isLevel).map { ($0.start.y / size.height, min($0.start.x, $0.end.x) / size.width, max($0.start.x, $0.end.x) / size.width) })
    }

    /// The page upright and in grey, without the annotations on top of it.
    static func picture(of page: CGPDFPage) -> CGImage? {
        let size = uprightSize(of: page)
        let scale = min(resolution / 72, 5000 / max(size.width, size.height, 1))
        let width = max(1, Int(size.width * scale)), height = max(1, Int(size.height * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.scaleBy(x: scale, y: scale)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        return context.makeImage()
    }

    static func uprightSize(of page: CGPDFPage) -> CGSize {
        let box = page.getBoxRect(.cropBox)
        return page.rotationAngle % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
    }
}

/// A PDF with nothing but invisible text, page for page like the document it
/// is laid over.
enum TextLayer {
    static func write(_ pages: [[TextLine]], sizes: [CGSize], to url: URL) throws {
        guard let context = CGContext(url as CFURL, mediaBox: nil, nil) else { throw Failure(.cannotWrite) }
        for (lines, size) in zip(pages, sizes) {
            var box = CGRect(origin: .zero, size: size)
            context.beginPage(mediaBox: &box)
            draw(lines, in: context, size: size)
            context.endPage()
        }
        context.closePDF()
    }

    static func draw(_ lines: [TextLine], in context: CGContext, size: CGSize) {
        context.setTextDrawingMode(.invisible)
        for line in lines { draw(line, in: context, size: size) }
    }

    private static func draw(_ line: TextLine, in context: CGContext, size: CGSize) {
        let box = CGRect(x: line.box.minX * size.width, y: line.box.minY * size.height, width: line.box.width * size.width, height: line.box.height * size.height)
        let (width, height) = line.turn == 0 ? (box.width, box.height) : (box.height, box.width)
        let font = CTFontCreateWithName("Times New Roman" as CFString, max(4, height * 0.8), nil)
        // The space keeps the last word of a line apart from the next line's first.
        let text = CTLineCreateWithAttributedString(NSAttributedString(string: line.text + " ", attributes: [.font: font]))
        let natural = CTLineGetTypographicBounds(text, nil, nil, nil)
        guard natural > 0 else { return }
        context.saveGState()
        switch line.turn {
        case 0: context.translateBy(x: box.minX, y: box.minY + height * 0.22)
        case 1: context.translateBy(x: box.maxX - height * 0.22, y: box.minY)
        default: context.translateBy(x: box.minX + height * 0.22, y: box.maxY)
        }
        context.rotate(by: Double(line.turn) * .pi / 2)
        context.scaleBy(x: width / natural, y: 1)
        context.textPosition = .zero
        CTLineDraw(text, context)
        context.restoreGState()
    }
}

extension Workspace {
    func recognise(_ file: OpenedPDF, languages: [String], fixer: ToneFixer?, to output: URL,
                   progress: (Int, Int) -> Void) throws -> RecognitionResult {
        let count = file.pageCount
        let hasText = try Recogniser.hasText(in: file.url, pageCount: count), wanted = (0..<count).filter { !hasText[$0] }
        guard !wanted.isEmpty else { return RecognitionResult(recognised: 0, alreadyText: count, empty: 0) }

        var found = [[Reading]](repeating: [], count: count)
        // Two pages at a time is as fast as the recogniser gets. The document
        // is opened anew for each batch: it keeps every page it has drawn.
        for start in stride(from: 0, to: wanted.count, by: 2) {
            let batch = Array(wanted[start..<min(start + 2, wanted.count)])
            let results = try autoreleasepool { () throws -> [[Reading]] in
                guard let document = CGPDFDocument(file.url as CFURL) else { throw Failure(.damaged) }
                let pictures = try batch.map { index in
                    guard let page = document.page(at: index + 1), let picture = Recogniser.picture(of: page) else { throw Failure(.damaged) }
                    return (image: picture, ruled: Recogniser.ruled(page))
                }
                let slots = Slots(count: batch.count)
                DispatchQueue.concurrentPerform(iterations: batch.count) { slot in
                    autoreleasepool { slots.set(slot, Result { try Recogniser.lines(in: pictures[slot].image, languages: languages, ruled: pictures[slot].ruled) }) }
                }
                return try slots.values()
            }
            for (index, lines) in zip(batch, results) { found[index] = lines }
            progress(min(start + 2, wanted.count), wanted.count)
        }
        if let fixer {
            for index in wanted {
                let better = fixer.fix(found[index].map(\.line.text), alternatives: found[index].map(\.alternatives))
                for (line, text) in better.enumerated() { found[index][line].line.text = text }
            }
        }

        let read = wanted.filter { !found[$0].isEmpty }, result = RecognitionResult(recognised: read.count, alreadyText: count - wanted.count, empty: wanted.count - read.count)
        guard !read.isEmpty else { return result }
        let places = try places(for: read, in: file), layer = url("text-layer.pdf")
        try TextLayer.write(read.map { found[$0].map(\.line) }, sizes: places.map(\.size), to: layer)
        try lay(layer, over: places, of: file, clearing: true, to: output)

        if let first = read.first, CGPDFDocument(output as CFURL)?.isEncrypted == false,
           PDFDocument(url: output)?.page(at: first)?.string?.isEmpty ?? true { throw Failure(.toolFailed, "the text layer is missing") }
        if let protection = file.protection { try protect(output, like: protection) }
        return result
    }
}

extension Workspace {
    typealias Place = (page: Int, transform: CGAffineTransform, size: CGSize)

    /// From the upright page, as it is seen, back to the page's own measures,
    /// which a turned or cropped page has different.
    func places(for pages: [Int], in file: OpenedPDF) throws -> [Place] {
        guard let document = CGPDFDocument(file.url as CFURL) else { throw Failure(.damaged) }
        return try pages.map { index in
            guard let page = document.page(at: index + 1) else { throw Failure(.damaged) }
            let size = Recogniser.uprightSize(of: page)
            return (index, page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true).inverted(), size)
        }
    }

    /// Puts a PDF made here over a file, a page of it on each of the places.
    /// Words of a scan that were there before can be taken away.
    func lay(_ layer: URL, over places: [Place], of file: OpenedPDF, clearing: Bool = false, to output: URL) throws {
        defer { try? FileManager.default.removeItem(at: layer) }
        let objects = try PDFObjects(of: file.url, with: qpdf, in: folder)
        let drawn = try PDFObjects(of: layer, with: qpdf, in: folder, streams: "layer")
        var changes = try objects.laying(drawn, over: places, in: folder)
        if clearing { changes = try cleared(places.map(\.page), of: file, objects, changes) }
        try objects.write(changes, to: output, with: qpdf, in: folder)
        try check(output, pages: file.pageCount)
    }
}

/// Results of a few threads, each writing its own place.
private final class Slots: @unchecked Sendable {
    private let lock = NSLock()
    private var results: [Result<[Reading], any Error>?]

    init(count: Int) { results = Array(repeating: nil, count: count) }

    func set(_ index: Int, _ result: Result<[Reading], any Error>) { lock.withLock { results[index] = result } }
    func values() throws -> [[Reading]] { try lock.withLock { try results.map { try $0?.get() ?? [] } } }
}
