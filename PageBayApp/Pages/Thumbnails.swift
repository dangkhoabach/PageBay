import CoreGraphics
import Foundation
import ImageIO
import PageBayCore
import PDFKit

/// Draws small pictures of pages away from the window.
actor Thumbnails {
    static let shared = Thumbnails()

    struct Facts { let pageCount: Int, isSigned: Bool }
    private struct Key: Hashable { let path: String, page: Int, size: Int, isBare: Bool }

    private var documents: [String: (document: CGPDFDocument, drawn: Int)] = [:]
    /// The same file for PDFKit, which draws notes and boxes too. Only the last
    /// one with any.
    private var noted: (path: String, document: PDFDocument, drawn: Int)?
    private var kept: [Key: CGImage] = [:]
    /// Oldest first.
    private var order: [Key] = []
    private var bytes = 0
    private static let limit = 96 << 20

    /// Opens a file, or tells why it does not.
    func open(_ source: Source) throws -> Facts {
        if JobRunner.isPicture(source.path) {
            guard let count = JobRunner.pagesOfPicture(source.path) else { throw Failure(.notAnImage) }
            return Facts(pageCount: count, isSigned: false)
        }
        let document = try Self.document(source)
        documents[source.path] = (document, 0)
        if noted?.path == source.path { noted = nil }
        // Drawn from an older file at the same place.
        for key in order where key.path == source.path { forget(key) }
        order.removeAll { $0.path == source.path }
        var form: CGPDFDictionaryRef?, flags: CGPDFInteger = 0
        if let catalog = document.catalog, CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form {
            CGPDFDictionaryGetInteger(form, "SigFlags", &flags)
        }
        return Facts(pageCount: document.numberOfPages, isSigned: flags & 1 == 1)
    }

    private static func document(_ source: Source) throws -> CGPDFDocument {
        guard FileManager.default.isReadableFile(atPath: source.path) else { throw Failure(.unreadable) }
        guard let document = CGPDFDocument(URL(fileURLWithPath: source.path) as CFURL) else {
            throw Failure(OpenedPDF.hasHeader(source.path) ? .damaged : .notAPDF)
        }
        guard document.isUnlocked || document.unlockWithPassword(source.password ?? "") else {
            throw Failure(source.password == nil ? .needsPassword : .wrongPassword)
        }
        guard document.numberOfPages > 0 else { throw Failure(.damaged) }
        return document
    }

    /// Upright, in points; nil for a picture, whose points say nothing.
    func size(of source: Source, page number: Int) -> CGSize? {
        guard !JobRunner.isPicture(source.path), let page = (documents[source.path]?.document ?? (try? Self.document(source)))?.page(at: number) else { return nil }
        let box = page.getBoxRect(.cropBox)
        return page.rotationAngle % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
    }

    /// The page, upright, with its longer side `size` pixels, and with its notes
    /// and boxes unless it is to be bare.
    func picture(of source: Source, page: Int, size: Int, isBare: Bool = false) -> CGImage? {
        let key = Key(path: source.path, page: page, size: size, isBare: isBare)
        if let known = kept[key] { return known }
        guard !Task.isCancelled else { return nil }
        let image = autoreleasepool { JobRunner.isPicture(source.path) ? photo(source.path, page, size) : draw(source, page, size, isBare) }
        guard let image else { return nil }
        kept[key] = image
        order.append(key)
        bytes += image.bytesPerRow * image.height
        while bytes > Self.limit, order.count > 1 { forget(order.removeFirst()) }
        return image
    }

    private func forget(_ key: Key) {
        guard let image = kept.removeValue(forKey: key) else { return }
        bytes -= image.bytesPerRow * image.height
    }

    private func photo(_ path: String, _ page: Int, _ size: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, page - 1, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: size,
                                                               kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
    }

    private func draw(_ source: Source, _ number: Int, _ size: Int, _ isBare: Bool) -> CGImage? {
        // An open document keeps the pictures of every page it has drawn.
        if documents[source.path].map({ $0.drawn > 60 }) ?? true { documents[source.path] = (try? Self.document(source)).map { ($0, 0) } }
        documents[source.path]?.drawn += 1
        guard let page = documents[source.path]?.document.page(at: number) else { return nil }
        let box = page.getBoxRect(.cropBox), isSideways = page.rotationAngle % 180 != 0
        let upright = isSideways ? CGSize(width: box.height, height: box.width) : box.size
        let scale = Double(size) / max(upright.width, upright.height, 1)
        let width = max(1, Int(upright.width * scale)), height = max(1, Int(upright.height * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .medium
        context.scaleBy(x: scale, y: scale)
        var notes: CGPDFArrayRef?
        if !isBare, let dictionary = page.dictionary, CGPDFDictionaryGetArray(dictionary, "Annots", &notes), let notes, CGPDFArrayGetCount(notes) > 0, let page = notedPage(source, number) {
            page.draw(with: .cropBox, to: context)
            return context.makeImage()
        }
        // Never scaled up by this call, so the scaling is done above.
        context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: upright), rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        return context.makeImage()
    }

    private func notedPage(_ source: Source, _ number: Int) -> PDFPage? {
        if noted?.path != source.path || noted!.drawn > 60 {
            guard let document = PDFDocument(url: URL(fileURLWithPath: source.path)), !document.isLocked || document.unlock(withPassword: source.password ?? "") else { return nil }
            noted = (source.path, document, 0)
        }
        noted?.drawn += 1
        return noted?.document.page(at: number - 1)
    }
}
