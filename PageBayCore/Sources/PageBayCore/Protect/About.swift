import CoreGraphics
import Foundation

/// What a file says about itself.
public struct About: Codable, Equatable, Sendable {
    public var title = ""
    public var author = ""
    public var subject = ""
    public var keywords = ""
    /// The program it was written in, and the one that made the PDF of it.
    public private(set) var program = ""
    public private(set) var producer = ""
    public private(set) var created: Date?
    public private(set) var changed: Date?
    public private(set) var version = ""

    public init() {}

    init(_ objects: PDFObjects, _ document: CGPDFDocument) {
        let facts = objects.information
        func text(_ key: String) -> String { objects.text(facts[key]) ?? "" }
        (title, author, subject, keywords, program, producer) = (text("/Title"), text("/Author"), text("/Subject"), text("/Keywords"), text("/Creator"), text("/Producer"))
        (created, changed) = (Self.date(text("/CreationDate")), Self.date(text("/ModDate")))
        var major: Int32 = 0, minor: Int32 = 0
        document.getVersion(majorVersion: &major, minorVersion: &minor)
        version = "\(major).\(minor)"
    }

    /// "D:20261226103000+07'00'", of which everything after the year may be
    /// missing.
    static func date(_ text: String) -> Date? {
        guard let parts = text.firstMatch(of: /^(?:D:)?(\d{4})(\d\d)?(\d\d)?(\d\d)?(\d\d)?(\d\d)?(?:([+\-Z])(\d\d)?'?(\d\d)?)?/) else { return nil }
        func number(_ part: Substring?) -> Int? { part.flatMap { Int($0) } }
        let away = ((number(parts.8) ?? 0) * 60 + (number(parts.9) ?? 0)) * 60 * (parts.7 == "-" ? -1 : 1)
        return DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: parts.7 == nil ? .current : TimeZone(secondsFromGMT: away), year: number(parts.1), month: number(parts.2) ?? 1, day: number(parts.3) ?? 1,
                              hour: number(parts.4) ?? 0, minute: number(parts.5) ?? 0, second: number(parts.6) ?? 0).date
    }

    static func text(_ date: Date) -> String {
        let shape = DateFormatter()
        (shape.locale, shape.timeZone, shape.dateFormat) = (Locale(identifier: "en_US_POSIX"), TimeZone(identifier: "UTC"), "'D:'yyyyMMddHHmmss'Z'")
        return shape.string(from: date)
    }
}

extension Workspace {
    func describe(_ file: OpenedPDF, as about: About, to output: URL) throws {
        let objects = try PDFObjects(of: file.url, with: qpdf, in: folder)
        try objects.write(objects.describing(about), to: output, with: qpdf, in: folder)
        try check(output, pages: file.pageCount)
        if let protection = file.protection { try protect(output, like: protection) }
    }
}
