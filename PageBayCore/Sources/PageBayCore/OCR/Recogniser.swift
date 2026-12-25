import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Vision

/// A line of recognised text and its place on the upright page, from 0 to 1.
public struct TextLine: Codable, Equatable, Sendable {
    public var text: String
    public var box: CGRect

    public init(text: String, box: CGRect) {
        self.text = text
        self.box = box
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
        (page.string ?? "").unicodeScalars.lazy.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.prefix(30).count >= 30
    }

    /// For every page of a file. The document is opened anew now and then: it
    /// keeps the text of every page it was asked for.
    static func hasText(in file: URL, pageCount: Int) throws -> [Bool] {
        try stride(from: 0, to: pageCount, by: 100).flatMap { start in
            try autoreleasepool {
                guard let document = PDFDocument(url: file) else { throw Failure(.damaged) }
                return (start..<min(start + 100, pageCount)).map { index in autoreleasepool { document.page(at: index).map(hasText) ?? false } }
            }
        }
    }

    static func lines(in image: CGImage, languages: [String]) throws -> [Reading] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = true
        // An error must end the job: an empty page would look like a blank one.
        do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch { throw Failure(.recogniserFailed, "\((error as NSError).code)") }
        return (request.results ?? []).compactMap { found in
            let readings = found.topCandidates(10).map(\.string)
            return readings.first.map { Reading(line: TextLine(text: $0.precomposedStringWithCanonicalMapping, box: found.boundingBox), alternatives: readings) }
        }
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
        let height = line.box.height * size.height, width = line.box.width * size.width
        let font = CTFontCreateWithName("Times New Roman" as CFString, max(4, height * 0.8), nil)
        // The space keeps the last word of a line apart from the next line's first.
        let text = CTLineCreateWithAttributedString(NSAttributedString(string: line.text + " ", attributes: [.font: font]))
        let natural = CTLineGetTypographicBounds(text, nil, nil, nil)
        guard natural > 0 else { return }
        context.saveGState()
        context.translateBy(x: line.box.minX * size.width, y: line.box.minY * size.height + height * 0.22)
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
                let pictures = try batch.map { index -> CGImage in
                    guard let page = document.page(at: index + 1), let picture = Recogniser.picture(of: page) else { throw Failure(.damaged) }
                    return picture
                }
                let slots = Slots(count: batch.count)
                DispatchQueue.concurrentPerform(iterations: batch.count) { slot in
                    autoreleasepool { slots.set(slot, Result { try Recogniser.lines(in: pictures[slot], languages: languages) }) }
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
        try lay(layer, over: places, of: file, to: output)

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
    func lay(_ layer: URL, over places: [Place], of file: OpenedPDF, to output: URL) throws {
        defer { try? FileManager.default.removeItem(at: layer) }
        let objects = try PDFObjects(of: file.url, with: qpdf, in: folder)
        let drawn = try PDFObjects(of: layer, with: qpdf, in: folder, streams: "layer")
        try objects.write(objects.laying(drawn, over: places, in: folder), to: output, with: qpdf, in: folder)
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
