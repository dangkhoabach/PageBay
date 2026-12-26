import CoreGraphics
import Foundation

/// What a file is made of, read once when it is opened.
public struct Inspection: Codable, Equatable, Sendable {
    public struct Page: Codable, Equatable, Sendable {
        /// Bytes of the pictures on the page. One that several pages use is
        /// counted on the first of them.
        public var pictures: Int
        /// Whether the page's words can be searched already.
        public var hasText: Bool
    }

    public var pages: [Page]
    public var isProtected: Bool
    /// Any change to a signed file breaks its signature.
    public var isSigned: Bool
    /// Notes, stamps and drawings that lie on top of the pages.
    public var notes: Int
    /// Boxes of a form.
    public var fields: Int
    /// Names of the details the file carries, such as "Author".
    public var details: [String]
    public var about: About
    /// What its maker asks other programs not to do.
    public var allowsPrinting: Bool
    public var allowsCopying: Bool
}

extension Workspace {
    func inspect(_ file: OpenedPDF) throws -> Inspection {
        let objects = try PDFObjects(of: file.url, with: qpdf, in: folder)
        guard let document = CGPDFDocument(file.url as CFURL) else { throw Failure(.damaged) }
        var weights = [Int](repeating: 0, count: file.pageCount)
        for image in PlacedImages(in: document, objects: objects).images.values where weights.indices.contains(image.firstPage) {
            weights[image.firstPage] += objects.value(objects.dictionary(image.reference)?["/Length"]) as? Int ?? 0
        }
        let pages = zip(weights, try Recogniser.hasText(in: file.url, pageCount: file.pageCount)).map { Inspection.Page(pictures: $0, hasText: $1) }

        // Of the file itself: the open copy has no lock.
        let original = file.protection.flatMap { source in CGPDFDocument(URL(fileURLWithPath: source.path) as CFURL).flatMap { $0.unlockWithPassword(source.password ?? "") ? $0 : nil } }
        var notes = 0, fields = 0
        for page in objects.pages {
            for item in objects.value(objects.dictionary(page)?["/Annots"]) as? [Any] ?? [] {
                switch objects.dictionary(item)?["/Subtype"] as? String {
                case "/Widget": fields += 1
                case "/Link", "/Popup", nil: break
                default: notes += 1
                }
            }
        }
        return Inspection(pages: pages, isProtected: file.protection != nil, isSigned: objects.isSigned, notes: notes, fields: fields,
                          details: objects.details, about: About(objects, document), allowsPrinting: original?.allowsPrinting ?? true, allowsCopying: original?.allowsCopying ?? true)
    }
}
