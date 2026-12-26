import CoreGraphics
import Foundation

/// What there is to say about one signature in a document.
public struct SignatureReport: Codable, Equatable, Identifiable, Sendable {
    public enum State: Codable, Equatable, Sendable {
        /// Everything in the file is as it was signed.
        case intact
        /// What was signed is unchanged. Since then only further signatures,
        /// and what proves them, came to it.
        case signedAgain
        /// What was signed is unchanged, but something else was added, which
        /// may show other things than were signed.
        case addedTo
        /// Changed after it was signed, or never signed this way.
        case broken
        case unknown(Obstacle)
    }

    /// Why a signature cannot be checked here.
    public enum Obstacle: String, Codable, Error, Sendable {
        /// Of a kind PageBay does not know.
        case format
        /// It is not written the way signatures are.
        case contents
        case algorithm
        /// The certificate of the signer is not with it.
        case certificate
    }

    public enum Trust: String, Codable, Sendable {
        case trusted
        /// Nothing on this Mac vouches for whoever issued the certificate.
        case unknownIssuer
        /// Made by the signer, who may be anyone.
        case selfSigned
        /// Not valid on the day of the signature.
        case expired
    }

    public enum DateSource: String, Codable, Sendable {
        /// Signed along with the document, by the signer's own clock.
        case signature
        /// Only written next to it in the file.
        case file
    }

    /// The word of a third party for when it was signed.
    public struct Stamp: Codable, Equatable, Sendable {
        public var date: Date
        public var authority: String?
        public var isTrusted: Bool
    }

    /// The object of its field in the file.
    public var id: String
    public var field: String
    /// Nobody's signature, only proof that the document was there at a time.
    public var isTimestamp = false
    public var state: State
    /// nil when there is no certificate to judge.
    public var trust: Trust?
    public var signer: String?
    public var organisation: String?
    public var issuer: String?
    public var serial: String?
    public var validFrom: Date?
    public var validTo: Date?
    public var reason: String?
    public var location: String?
    public var date: Date?
    public var dateSource: DateSource?
    public var stamp: Stamp?
    /// From 1; nil when it is not to be seen on a page.
    public var page: Int?
    /// On the upright page, from 0 to 1, from the lower left.
    public var box: CGRect?
}

extension PDFObjects {
    struct SignatureField {
        var reference: String
        var name: String
        var boxes: [String]
        /// Where the signature itself is; nil when it is still to be signed.
        var value: Any?
    }

    /// The fields for signatures, those that are not listed too.
    var signatureFields: [SignatureField] {
        var fields: [SignatureField] = [], seen: Set<String> = []
        func walk(_ reference: String, _ above: (kind: Any?, value: Any?), _ name: String, _ depth: Int) {
            guard depth < 32, seen.insert(reference).inserted, let own = dictionary(reference) else { return }
            let facts = (kind: own["/FT"] ?? above.kind, value: own["/V"] ?? above.value), name = [name, text(own["/T"]) ?? ""].filter { !$0.isEmpty }.joined(separator: ".")
            let kids = (value(own["/Kids"]) as? [Any] ?? []).compactMap { $0 as? String }, below = kids.filter { dictionary($0)?["/T"] != nil }
            below.forEach { walk($0, facts, name, depth + 1) }
            guard below.isEmpty, value(facts.kind) as? String == "/Sig" else { return }
            seen.formUnion(kids)
            fields.append(.init(reference: reference, name: name, boxes: own["/Rect"] != nil ? [reference] : kids, value: facts.value))
        }
        for field in value(dictionary(catalog["/AcroForm"])?["/Fields"]) as? [Any] ?? [] { if let reference = field as? String { walk(reference, (nil, nil), "", 0) } }
        for page in pages {
            for note in value(dictionary(page)?["/Annots"]) as? [Any] ?? [] {
                guard let reference = note as? String, dictionary(reference)?["/Subtype"] as? String == "/Widget" else { continue }
                walk(root(of: reference), (nil, nil), "", 0)
            }
        }
        return fields
    }
}

extension Workspace {
    /// Looks at the file itself, not at a mended copy or one without its
    /// password: a signature is about the bytes as they are.
    func signatures(of file: OpenedPDF, _ source: Source) throws -> [SignatureReport] {
        let original = url("original.pdf"), password = file.protection?.password
        try FileManager.default.createSymbolicLink(at: original, withDestinationURL: URL(fileURLWithPath: source.path))
        let objects = try PDFObjects(of: original, with: qpdf, in: folder, password: password, asIs: true)
        let fields = objects.signatureFields.filter { objects.value($0.value) is [String: Any] }
        guard !fields.isEmpty else { return [] }
        guard let bytes = FileHandle(forReadingAtPath: source.path), let document = CGPDFDocument(file.url as CFURL) else { throw Failure(.unreadable) }
        defer { try? bytes.close() }
        let history = objects.isMended ? nil : try History(of: original, objects, bytes, password: password, in: self)
        let pageOf = objects.pages.enumerated().reduce(into: [String: Int]()) { found, page in
            for note in objects.value(objects.dictionary(page.element)?["/Annots"]) as? [Any] ?? [] { if let reference = note as? String { found[reference] = page.offset } }
        }
        let reports = try fields.map { field in
            var (report, end) = try check(field, objects, bytes, history)
            for box in field.boxes {
                guard let index = pageOf[box], let page = document.page(at: index + 1), let rect = objects.rectangle(objects.dictionary(box)?["/Rect"]), rect.width > 1, rect.height > 1 else { continue }
                let size = Recogniser.uprightSize(of: page)
                guard size.width > 1, size.height > 1 else { continue }
                let seen = rect.applying(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
                (report.page, report.box) = (index + 1, CGRect(x: seen.minX / size.width, y: seen.minY / size.height, width: seen.width / size.width, height: seen.height / size.height))
                break
            }
            return (report, end)
        }
        // In the order they were signed.
        return reports.enumerated().sorted { ($0.element.1, $0.offset) < ($1.element.1, $1.offset) }.map(\.element.0)
    }

    private func check(_ field: PDFObjects.SignatureField, _ objects: PDFObjects, _ bytes: FileHandle, _ history: History?) throws -> (SignatureReport, end: Int) {
        let facts = objects.dictionary(field.value) ?? [:], kind = objects.value(facts["/SubFilter"]) as? String ?? ""
        var report = SignatureReport(id: field.reference, field: field.name, state: .broken)
        /// Who it is by is still there when it no longer fits the file.
        func broken(at end: Int) -> (SignatureReport, Int) {
            if !isKnown(kind) { report.state = .unknown(.format) } else if let text = objects.value(facts["/Contents"]) as? String, text.hasPrefix("b:"), let message = try? SignedMessage(Self.bytes(text.dropFirst(2).utf8) ?? []) { describe(message) }
            return (report, end)
        }
        func isKnown(_ kind: String) -> Bool { ["/adbe.pkcs7.detached", "/ETSI.CAdES.detached", "/adbe.pkcs7.sha1", "/ETSI.RFC3161"].contains(kind) }

        func describe(_ message: SignedMessage) {
            let signer = message.signer
            (report.signer, report.organisation, report.issuer, report.serial) = (signer.name, signer.organisation, signer.issuerName, signer.serialText)
            (report.validFrom, report.validTo) = (signer.validFrom, signer.validTo)
        }

        // Everything but the signature's own bytes, and nothing twice.
        let size = Int(try bytes.seekToEnd()), numbers = (objects.value(facts["/ByteRange"]) as? [Any] ?? []).compactMap { objects.value($0) as? Int }
        guard numbers.count == 4, numbers[0] == 0, numbers.allSatisfy({ (0...size).contains($0) }), numbers[1] > 0, numbers[1] < numbers[2], numbers[3] > 0, numbers[2] + numbers[3] <= size else {
            return broken(at: 0)
        }
        let end = numbers[2] + numbers[3]
        guard let contents = try Self.contents(between: numbers[1], and: numbers[2], in: bytes) else { return broken(at: end) }

        // What is written next to the signature counts only if it was signed
        // as well: anybody could put other words next to the same bytes.
        let isSigned = history?.wasThere(field.value as? String ?? field.reference, before: numbers[1])
        if isSigned == false, field.value is String { return broken(at: end) }
        if isSigned == true {
            (report.reason, report.location) = (objects.text(facts["/Reason"])?.nonEmpty, objects.text(facts["/Location"])?.nonEmpty)
            report.date = objects.text(facts["/M"]).flatMap { Date(digits: $0.hasPrefix("D:") ? String($0.dropFirst(2)) : $0) }
            if report.date != nil { report.dateSource = .file }
        }
        guard isKnown(kind) else {
            report.state = .unknown(.format)
            return (report, end)
        }

        do {
            let message = try SignedMessage(contents), signer = message.signer, covered = [0..<numbers[1], numbers[2]..<end]
            report.isTimestamp = kind == "/ETSI.RFC3161"
            if report.isTimestamp { (report.date, report.dateSource) = (message.time?.date, .signature) } else if let date = message.date { (report.date, report.dateSource) = (date, .signature) }
            report.stamp = report.isTimestamp ? nil : message.stamped
            describe(message)
            report.trust = signer.trust(on: report.stamp?.date ?? report.date ?? Date(), among: message.certificates, isForTime: report.isTimestamp)

            let holds: Bool
            switch kind {
            case "/ETSI.RFC3161":
                guard let time = message.time else { throw SignatureReport.Obstacle.contents }
                holds = try time.sum == time.method.of(covered, in: bytes) && message.isOwnWord
            case "/adbe.pkcs7.sha1":
                // Signs the sum of the document, which it carries.
                guard let content = message.content else { throw SignatureReport.Obstacle.contents }
                holds = try content == Digest.sha1.of(covered, in: bytes) && message.isOwnWord
            // A sum of nothing: with other content inside, that was signed.
            default: holds = try message.content == nil && message.holds(for: message.digest.of(covered, in: bytes))
            }
            report.state = holds ? try later(than: end, size, bytes, history) : .broken
        } catch let obstacle as SignatureReport.Obstacle { report.state = .unknown(obstacle) }
        return (report, end)
    }

    private func later(than end: Int, _ size: Int, _ bytes: FileHandle, _ history: History?) throws -> SignatureReport.State {
        // Some programs end the file with one more empty line.
        if end == size { return .intact }
        if size - end <= 8, try bytes.bytes(end..<size).allSatisfy({ $0 <= 0x20 }) { return .intact }
        return try history?.isOnlySigned(since: end) == true ? .signedAgain : .addedTo
    }

    /// The signature itself: what was left out must be that alone, in hex. A
    /// few programs count its brackets as signed.
    private static func contents(between start: Int, and end: Int, in bytes: FileHandle) throws -> [UInt8]? {
        guard end - start < 1 << 26, start > 0 else { return nil }
        var signs = try bytes.bytes(start - 1..<end + 1)[...]
        if signs.dropFirst().first == UInt8(ascii: "<") { signs = signs.dropFirst().dropLast() }
        guard signs.first == UInt8(ascii: "<"), signs.last == UInt8(ascii: ">") else { return nil }
        return Self.bytes(signs.dropFirst().dropLast())
    }

    private static func bytes(_ signs: some Collection<UInt8>) -> [UInt8]? {
        var contents: [UInt8] = [], open: UInt8?
        contents.reserveCapacity(signs.count / 2)
        for sign in signs {
            let digit: UInt8
            switch sign {
            case 0x30...0x39: digit = sign - 0x30
            case 0x41...0x46: digit = sign - 0x37
            case 0x61...0x66: digit = sign - 0x57
            case 0x00, 0x09, 0x0A, 0x0C, 0x0D, 0x20: continue
            default: return nil
            }
            if let high = open {
                contents.append(high << 4 | digit)
                open = nil
            } else { open = digit }
        }
        return contents
    }
}
