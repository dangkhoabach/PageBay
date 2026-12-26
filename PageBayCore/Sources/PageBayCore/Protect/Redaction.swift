import CoreGraphics
import Foundation
import PDFKit

/// What is to be blacked out on one page.
public struct Redaction: Codable, Equatable, Sendable {
    /// From 1.
    public var page: Int
    /// On the upright page, from 0 to 1, from the lower left.
    public var boxes: [CGRect]

    public init(page: Int, boxes: [CGRect]) {
        self.page = page
        self.boxes = boxes
    }
}

extension Workspace {
    /// What is under the boxes is taken out of a page, which stays sharp. Where
    /// that cannot be done for certain, or does not hold when the result is
    /// looked at, the page becomes a picture with the boxes already in it, and
    /// its text is read anew from that picture. Of the rest of the file only
    /// the other pages come along, not what might repeat the hidden words: the
    /// outline, attachments, forms, descriptions. Returns the pages that stayed
    /// sharp, from 1.
    func redact(_ file: OpenedPDF, _ redactions: [Redaction], languages: [String], fixer: ToneFixer?, to output: URL, progress: (Int, Int) -> Void) throws -> [Int] {
        var boxes: [Int: [CGRect]] = [:]
        for redaction in redactions where !redaction.boxes.isEmpty {
            guard (1...file.pageCount).contains(redaction.page) else { throw Failure(.badRange) }
            boxes[redaction.page - 1, default: []] += redaction.boxes
        }
        guard !boxes.isEmpty else { throw Failure(.nothingSelected) }
        let flat = try flattened(file)
        // Which layers are hidden is written in what is left behind. A page
        // qpdf finds fault with may keep pictures of its neighbours. In both
        // cases every page becomes a picture.
        let objects = try PDFObjects(of: flat, with: qpdf, in: folder)
        var sharp = objects.hasLayers ? [:] : try cut(boxes, out: flat, objects), isDone = false
        let fonts = FontTrimmer(objects: objects), names = Set(boxes.keys.flatMap(fonts.fonts(ofPage:)).map(fonts.name))
        while !objects.hasLayers {
            let telling: [Int]
            (isDone, telling) = try write(boxes.filter { sharp[$0.key] == nil }, over: flat, file.pageCount, sharp, names, languages, fixer, to: output, progress)
            // Looked at as another program would.
            guard isDone, let result = PDFDocument(url: output) else { break }
            let failed = sharp.keys.filter { page in autoreleasepool { telling.contains(page) || result.page(at: page).map { !sharp[page]!.isBlack($0) } ?? true } }
            if failed.isEmpty { break }
            for page in failed { sharp[page] = nil }
        }
        if !isDone {
            sharp = [:]
            for page in 0..<file.pageCount where boxes[page] == nil { boxes[page] = [] }
            guard try write(boxes, over: flat, file.pageCount, sharp, names, languages, fixer, to: output, progress).isDone else { throw Failure(.toolFailed, "the pages did not come out clean") }
        }
        try check(output, pages: file.pageCount)
        if let protection = file.protection { try protect(output, like: protection) }
        return sharp.keys.map { $0 + 1 }.sorted()
    }

    /// Writes a copy of the file with everything under the boxes taken out, and
    /// tells of which pages that is true.
    private func cut(_ boxes: [Int: [CGRect]], out flat: URL, _ objects: PDFObjects) throws -> [Int: Blackout] {
        var sharp: [Int: Blackout] = [:], writer = StreamWriter(objects: objects, changes: [:], folder: folder)
        for (page, shares) in boxes {
            try autoreleasepool {
                guard let source = CGPDFDocument(flat as CFURL)?.page(at: page + 1), let blackout = Blackout(source, shares) else { return }
                let before = writer
                if try blackout.write(page + 1, with: &writer) { sharp[page] = blackout } else { writer = before }
            }
        }
        guard !sharp.isEmpty else { return [:] }
        try objects.write(writer.changes, to: url("cut.pdf"), with: qpdf, in: folder)
        return sharp.filter { page, blackout in
            autoreleasepool {
                guard let before = CGPDFDocument(flat as CFURL)?.page(at: page + 1), let after = CGPDFDocument(url("cut.pdf") as CFURL)?.page(at: page + 1) else { return false }
                return blackout.isTrue(before, after)
            }
        }
    }

    /// Not done when a page that stays could not be told apart from the others
    /// for certain. Also returns the sharp pages with a font that still tells
    /// which letters were under the boxes.
    private func write(_ boxes: [Int: [CGRect]], over flat: URL, _ count: Int, _ sharp: [Int: Blackout], _ names: Set<String>, _ languages: [String], _ fixer: ToneFixer?, to output: URL,
                       _ progress: (Int, Int) -> Void) throws -> (isDone: Bool, telling: [Int]) {
        let wanted = boxes.keys.sorted(), pictures = url("blacked-out.pdf"), joined = url("joined.pdf")
        guard let context = CGContext(pictures as CFURL, mediaBox: nil, nil) else { throw Failure(.cannotWrite) }
        for (done, page) in wanted.enumerated() {
            try autoreleasepool {
                guard let source = CGPDFDocument(flat as CFURL)?.page(at: page + 1), let picture = Self.picture(of: source, without: boxes[page] ?? []) else { throw Failure(.damaged) }
                var lines = languages.isEmpty ? [] : try Recogniser.lines(in: picture, languages: languages)
                if let fixer { for (index, text) in fixer.fix(lines.map(\.line.text), alternatives: lines.map(\.alternatives)).enumerated() { lines[index].line.text = text } }
                var box = CGRect(origin: .zero, size: Recogniser.uprightSize(of: source))
                context.beginPage(mediaBox: &box)
                context.draw(ImageEncoder.jpeg(picture, quality: 0.85) ?? picture, in: box)
                TextLayer.draw(lines.map(\.line), in: context, size: box.size)
                context.endPage()
            }
            progress(done + 1, wanted.count)
        }
        context.closePDF()

        var arguments = ["--empty", "--remove-unreferenced-resources=yes", "--pages"], page = 0
        while page < count {
            let isPicture = boxes[page] != nil, end = (page..<count).first { (boxes[$0] != nil) != isPicture } ?? count
            let numbers = isPicture ? (page..<end).map { wanted.firstIndex(of: $0)! + 1 } : Array(page + 1...end)
            arguments += [isPicture ? pictures.path : sharp.isEmpty ? flat.path : url("cut.pdf").path, PageRanges.text(numbers)]
            page = end
        }
        guard try !qpdf.ask(arguments + ["--", joined.path], in: folder).isDamaged else { return (false, []) }
        let objects = try PDFObjects(of: joined, with: qpdf, in: folder)
        var writer = StreamWriter(objects: objects, changes: objects.withoutDetails.merging(objects.barePages) { $1 }, folder: folder)
        for (page, blackout) in sharp { try writer.cover(page + 1, with: blackout) }
        guard let document = CGPDFDocument(joined as CFURL) else { throw Failure(.damaged) }
        let fonts = FontTrimmer(objects: objects), done = try fonts.trim(names, of: document, with: &writer)
        try objects.write(writer.changes, to: output, with: qpdf, in: folder, options: [])
        // A font that other pages are written with too may have its letters from
        // there. Two fonts with the same letters differ in the mark before the
        // name.
        func plain(_ name: String) -> Substring { name.dropFirst().split(separator: "+").last ?? "" }
        let telling = sharp.filter { page, blackout in
            blackout.tellingFonts.contains { name, isLeft in
                let own = fonts.fonts(ofPage: page).filter { plain(fonts.name(of: $0)) == plain(name) }
                return own.isEmpty && isLeft || own.contains { font in !done.contains(font) && !objects.pages.indices.contains { $0 != page && fonts.fonts(ofPage: $0).contains(font) } }
            }
        }
        return (true, Array(telling.keys))
    }

    /// Every place the words stand, whatever their case, a box for each line.
    func places(of words: String, in file: OpenedPDF) throws -> [Redaction] {
        guard let document = PDFDocument(url: file.url) else { throw Failure(.damaged) }
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { throw Failure(.nothingSelected) }
        // A letter with its accent is one sign in some files and two in others.
        let spellings = Set([words.precomposedStringWithCanonicalMapping, words.decomposedStringWithCanonicalMapping].map { $0.unicodeScalars.map(\.value) })
        var boxes: [Int: [CGRect]] = [:]
        for spelling in spellings {
            let text = String(String.UnicodeScalarView(spelling.compactMap(Unicode.Scalar.init)))
            for line in document.findString(text, withOptions: .caseInsensitive).flatMap({ $0.selectionsByLine() }) {
                guard let page = line.pages.first, let facts = page.pageRef else { continue }
                let size = Recogniser.uprightSize(of: facts)
                let turn = facts.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true)
                // A little more than the letters, whose ends may stick out.
                let box = line.bounds(for: page).insetBy(dx: -1.5, dy: -1.5).applying(turn).intersection(CGRect(origin: .zero, size: size))
                guard !box.isEmpty else { continue }
                let share = CGRect(x: box.minX / size.width, y: box.minY / size.height, width: box.width / size.width, height: box.height / size.height)
                let index = document.index(for: page)
                if boxes[index]?.contains(where: { abs($0.midX - share.midX) + abs($0.midY - share.midY) < 0.002 }) != true { boxes[index, default: []].append(share) }
            }
        }
        return boxes.sorted { $0.key < $1.key }.map { Redaction(page: $0.key + 1, boxes: $0.value) }
    }

    static func picture(of page: CGPDFPage, without boxes: [CGRect]) -> CGImage? {
        let size = Recogniser.uprightSize(of: page), scale = min(200 / 72, 6000 / max(size.width, size.height, 1))
        let width = max(1, Int((size.width * scale).rounded())), height = max(1, Int((size.height * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.saveGState()
        context.scaleBy(x: scale, y: scale)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        context.restoreGState()
        // Whole pixels, outwards: an edge that is half covered still tells.
        context.setShouldAntialias(false)
        context.setFillColor(gray: 0, alpha: 1)
        for box in boxes {
            context.fill(CGRect(x: box.minX * Double(width), y: box.minY * Double(height), width: box.width * Double(width), height: box.height * Double(height)).integral)
        }
        return context.makeImage()
    }
}
