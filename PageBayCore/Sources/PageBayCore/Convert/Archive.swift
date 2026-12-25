import CoreGraphics
import Foundation
import PDFKit

extension Workspace {
    private struct Link {
        let rect: CGRect, url: URL?
        /// Of the place it leads to, when that is in the document.
        var name: String?
    }

    /// PDF/A-2b, the kind of PDF made to be kept. macOS draws the pages anew
    /// with every font and colour in the file; the links and the outline are
    /// put back, notes and form boxes become part of the page.
    func archive(_ file: OpenedPDF, to output: URL, progress: (Int, Int) -> Void) throws {
        let flat = try flattened(file), drawn = url("drawn.pdf"), count = file.pageCount
        guard let source = PDFDocument(url: flat) else { throw Failure(.damaged) }
        var facts: [CFString: Any] = [kCGPDFContextCreatePDFA: true]
        for (name, key) in [(PDFDocumentAttribute.titleAttribute, kCGPDFContextTitle), (.authorAttribute, kCGPDFContextAuthor), (.subjectAttribute, kCGPDFContextSubject)] {
            if let text = source.documentAttributes?[name] as? String, !text.isEmpty { facts[key] = text }
        }
        var targets: [Int: [(name: String, point: CGPoint)]] = [:], links: [Int: [Link]] = [:]
        for index in 0..<count {
            for link in source.page(at: index)?.annotations.filter({ $0.type == "Link" }) ?? [] {
                if let url = link.url {
                    links[index, default: []].append(Link(rect: link.bounds, url: url))
                } else if let target = link.destination ?? (link.action as? PDFActionGoTo)?.destination, let page = target.page, case let place = source.index(for: page), place != NSNotFound {
                    let name = "link-\(index)-\(links[index]?.count ?? 0)"
                    links[index, default: []].append(Link(rect: link.bounds, url: nil, name: name))
                    targets[place, default: []].append((name, target.point))
                }
            }
        }

        /// Returns the pages with something in them PDF/A would not take.
        func draw(asPictures pictures: Set<Int>) throws -> Set<Int> {
            guard let context = CGContext(drawn as CFURL, mediaBox: nil, facts as CFDictionary) else { throw Failure(.cannotWrite) }
            try eachPage(of: file.url, or: flat) { index, page in
                let crop = page.getBoxRect(.cropBox)
                var box = CGRect(origin: .zero, size: Recogniser.uprightSize(of: page))
                context.beginPage(mediaBox: &box)
                let turn = page.getDrawingTransform(.cropBox, rect: box, rotate: 0, preserveAspectRatio: true)
                context.saveGState()
                if pictures.contains(index) {
                    guard let picture = Self.picture(of: page, without: []) else { throw Failure(.toolFailed, "no memory for a page") }
                    context.draw(ImageEncoder.jpeg(picture, quality: 0.85) ?? picture, in: box)
                    TextLayer.draw(Self.lines(of: source.page(at: index), turn, box.size), in: context, size: box.size)
                } else {
                    context.concatenate(turn)
                    context.drawPDFPage(page)
                }
                context.restoreGState()
                for link in links[index] ?? [] {
                    let rect = link.rect.applying(turn)
                    if let url = link.url { context.setURL(url as CFURL, for: rect) } else if let name = link.name { context.setDestination(name as CFString, for: rect) }
                }
                for target in targets[index] ?? [] {
                    // Unset where the link only names the page.
                    let point = CGPoint(x: target.point.x < 1e6 ? target.point.x : crop.minX, y: target.point.y < 1e6 ? target.point.y : crop.maxY)
                    context.addDestination(target.name as CFString, at: point.applying(turn))
                }
                context.endPage()
                progress((index + 1) / 2, count)
            }
            if let outline = CGPDFDocument(flat as CFURL)?.outline { CGPDFContextSetOutline(context, outline) }
            context.closePDF()
            let objects = try PDFObjects(of: drawn, with: qpdf, in: folder)
            guard objects.pages.count == count else { throw Failure(.toolFailed, "pages were lost") }
            try objects.write(objects.archiveCorrections, to: output, with: qpdf, in: folder, options: ["--newline-before-endstream"])
            return objects.pagesNotToKeep
        }

        // macOS gets some patterns and shadings wrong on the way, without a
        // word: every page is held against the original, and one that differs
        // is kept as a picture.
        var pictures = try draw(asPictures: []), result: CGPDFDocument?
        try eachPage(of: file.url, or: flat) { index, page in
            if index % 10 == 0 { result = CGPDFDocument(output as CFURL) }
            guard let new = result?.page(at: index + 1) else { throw Failure(.toolFailed, "a page does not open") }
            if !pictures.contains(index), !Self.look(page, like: new) { pictures.insert(index) }
            progress((count + index + 1) / 2, count)
        }
        if !pictures.isEmpty { _ = try draw(asPictures: pictures) }
        try check(output, pages: count)
    }

    /// The pages of a file as they came, but those with notes from the copy
    /// that has them drawn in. A document keeps every page it has drawn, so
    /// they are opened anew now and then.
    private func eachPage(of file: URL, or flat: URL, _ work: (Int, CGPDFPage) throws -> Void) throws {
        var index = 0, count = 1
        while index < count {
            try autoreleasepool {
                guard let plain = CGPDFDocument(file as CFURL), let drawn = CGPDFDocument(flat as CFURL) else { throw Failure(.damaged) }
                count = plain.numberOfPages
                for _ in 0..<min(10, count - index) {
                    var notes: CGPDFArrayRef?
                    guard var page = plain.page(at: index + 1) else { throw Failure(.damaged) }
                    if let own = page.dictionary, CGPDFDictionaryGetArray(own, "Annots", &notes) {
                        guard let other = drawn.page(at: index + 1) else { throw Failure(.damaged) }
                        page = other
                    }
                    try autoreleasepool { try work(index, page) }
                    index += 1
                }
            }
        }
    }

    /// Whether two pages look the same, by a small drawing of each. Compared
    /// are the means of squares of six points: the edges of a scan's letters
    /// fall a little differently, as PDF/A has no smoothing of pictures, and
    /// that is no reason to encode the scan once more.
    private static func look(_ first: CGPDFPage, like second: CGPDFPage) -> Bool {
        let size = Recogniser.uprightSize(of: first), scale = min(1, 700 / max(size.width, size.height, 1))
        let width = max(1, Int(size.width * scale)), height = max(1, Int(size.height * scale)), side = 6
        guard abs(Recogniser.uprightSize(of: second).width - size.width) < 1, abs(Recogniser.uprightSize(of: second).height - size.height) < 1 else { return false }
        func pixels(_ page: CGPDFPage) -> [UInt8] {
            var bytes = [UInt8](repeating: 255, count: width * height)
            bytes.withUnsafeMutableBytes {
                guard let context = CGContext(data: $0.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return }
                context.scaleBy(x: scale, y: scale)
                context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
                context.drawPDFPage(page)
            }
            return bytes
        }
        let a = pixels(first), b = pixels(second)
        var squares = 0, different = 0
        for top in stride(from: 0, to: height, by: side) {
            for left in stride(from: 0, to: width, by: side) {
                var sum = 0, count = 0
                for y in top..<min(height, top + side) {
                    for index in (y * width + left)..<(y * width + min(width, left + side)) {
                        sum += Int(a[index]) - Int(b[index])
                        count += 1
                    }
                }
                squares += 1
                if abs(sum) > 24 * count { different += 1 }
            }
        }
        return different * 2000 <= squares
    }

    /// The text a page has, for the picture that takes its place.
    private static func lines(of page: PDFPage?, _ turn: CGAffineTransform, _ size: CGSize) -> [TextLine] {
        guard let page, let all = page.selection(for: page.bounds(for: .cropBox)) else { return [] }
        return all.selectionsByLine().compactMap { line in
            let box = line.bounds(for: page).applying(turn)
            guard let text = line.string, !text.isEmpty, !box.isEmpty else { return nil }
            return TextLine(text: text, box: CGRect(x: box.minX / size.width, y: box.minY / size.height, width: box.width / size.width, height: box.height / size.height))
        }
    }
}
