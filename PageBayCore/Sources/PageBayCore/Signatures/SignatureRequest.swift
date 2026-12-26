import CoreGraphics
import CoreText
import Foundation

/// What a signature says besides who signed.
public struct SignatureRequest: Codable, Equatable, Sendable {
    /// Of the signer, for programs that only read what is written.
    public var name: String
    public var reason: String?
    public var location: String?
    public var date: Date
    /// nil for one that is not to be seen on any page.
    public var look: SignatureLook?

    public init(name: String, reason: String? = nil, location: String? = nil, date: Date = Date(), look: SignatureLook? = nil) {
        self.name = name
        self.reason = reason
        self.location = location
        self.date = date
        self.look = look
    }
}

/// What is to be seen of a signature on the page.
public struct SignatureLook: Codable, Equatable, Sendable {
    /// From 1.
    public var page: Int
    /// On the upright page, from 0 to 1, from the lower left.
    public var box: CGRect
    /// In bold, above the other lines.
    public var title: String
    public var lines: [String]
    /// The path of a written signature or a stamp.
    public var picture: String?
    /// Leaves the paper it was written on behind.
    public var isCutOut: Bool

    public init(page: Int, box: CGRect, title: String, lines: [String] = [], picture: String? = nil, isCutOut: Bool = false) {
        self.page = page
        self.box = box
        self.title = title
        self.lines = lines
        self.picture = picture
        self.isCutOut = isCutOut
    }
}

/// Draws a signature: in the result, and in the app before there is one.
public enum SignaturePainter {
    /// With the lower left corner of the box at zero. The picture stands next
    /// to the words, or above them where there is no room for that.
    public static func draw(_ look: SignatureLook, picture: CGImage?, size: CGSize, in context: CGContext) {
        let inset = min(4, min(size.width, size.height) * 0.06)
        var room = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
        guard room.width > 1, room.height > 1 else { return }
        let words = ([look.title] + look.lines).filter { !$0.isEmpty }
        context.saveGState()
        defer { context.restoreGState() }
        if let picture {
            var part = room
            if !words.isEmpty {
                let isWide = room.width > room.height * 1.5
                (part, room) = isWide ? room.divided(atDistance: room.width * 0.42, from: .minXEdge) : room.divided(atDistance: room.height * 0.55, from: .maxYEdge)
                room = isWide ? room.divided(atDistance: inset, from: .minXEdge).remainder : room.divided(atDistance: inset, from: .maxYEdge).remainder
            }
            let scale = min(part.width / Double(max(1, picture.width)), part.height / Double(max(1, picture.height)))
            let shape = CGSize(width: Double(picture.width) * scale, height: Double(picture.height) * scale)
            context.interpolationQuality = .high
            context.draw(picture, in: CGRect(x: part.midX - shape.width / 2, y: part.midY - shape.height / 2, width: shape.width, height: shape.height))
        }
        guard !words.isEmpty, room.width > 1, room.height > 1 else { return }

        // As large as fits, up to the size of ordinary text.
        var size = 12.0
        while true {
            let text = NSMutableAttributedString()
            for (index, line) in words.enumerated() {
                let isTitle = index == 0 && !look.title.isEmpty, font = CTFontCreateWithName((isTitle ? "Arial-BoldMT" : "ArialMT") as CFString, isTitle ? size : size * 0.85, nil)
                text.append(NSAttributedString(string: (index == 0 ? "" : "\n") + line, attributes: [.init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): CGColor(gray: 0.1, alpha: 1)]))
            }
            let setter = CTFramesetterCreateWithAttributedString(text), whole = CFRange(location: 0, length: text.length)
            let needed = CTFramesetterSuggestFrameSizeWithConstraints(setter, whole, nil, CGSize(width: room.width, height: .greatestFiniteMagnitude), nil)
            if needed.height > room.height || needed.width > room.width, size > 3 {
                size -= 0.5
                continue
            }
            let height = min(room.height, needed.height.rounded(.up) + 1)
            CTFrameDraw(CTFramesetterCreateFrame(setter, whole, CGPath(rect: CGRect(x: room.minX, y: room.midY - height / 2, width: room.width, height: height), transform: nil), nil), context)
            return
        }
    }
}

extension Workspace {
    /// Adds a field with room for a signature to the file. The rest is up to
    /// `Signing.seal`, where the key is.
    func prepareSignature(_ request: SignatureRequest, in file: OpenedPDF, _ source: Source, to output: URL) throws {
        // Only additions to the file as it is keep earlier signatures good, and
        // there is nothing sound to add to when its table has to be guessed.
        guard file.protection == nil else { throw Failure(.cannotSign, "protected") }
        let original = url("original.pdf")
        try FileManager.default.createSymbolicLink(at: original, withDestinationURL: URL(fileURLWithPath: source.path))
        let objects = try PDFObjects(of: original, with: qpdf, in: folder, asIs: true), catalog = objects.catalog
        guard !objects.isMended, let root = objects.catalogReference else { throw Failure(.cannotSign, "damaged") }
        // Whoever signed first may have ruled out any change, this one too.
        let first = objects.dictionary(objects.dictionary(catalog["/Perms"])?["/DocMDP"])
        for rule in objects.value(first?["/Reference"]) as? [Any] ?? [] {
            if objects.value(objects.dictionary(objects.dictionary(rule)?["/TransformParams"])?["/P"]) as? Int == 1 { throw Failure(.cannotSign, "closed") }
        }
        guard let bytes = FileHandle(forReadingAtPath: source.path), let document = CGPDFDocument(file.url as CFURL) else { throw Failure(.unreadable) }
        defer { try? bytes.close() }
        var update = try PDFUpdate(to: bytes, objects)

        let look = request.look, index = (look?.page ?? 1) - 1
        guard objects.pages.indices.contains(index), let page = document.page(at: index + 1), var own = objects.dictionary(objects.pages[index]) else { throw Failure(.badRange) }
        // qpdf makes pages of their own where a file lists one twice.
        guard try History(of: original, objects, bytes, password: nil, in: self).wasThere(objects.pages[index], before: .max) else { throw Failure(.cannotSign, "a page that is not an object") }
        var rect = CGRect.zero, appearance: String?
        if let look {
            let size = Recogniser.uprightSize(of: page), box = CGRect(x: look.box.minX * size.width, y: look.box.minY * size.height, width: look.box.width * size.width, height: look.box.height * size.height)
            rect = box.applying(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true).inverted())
            guard rect.width > 1, rect.height > 1, !rect.isInfinite else { throw Failure(.nothingSelected) }
            appearance = try draw(look, box.size, turn: Int(page.rotationAngle), rect.size, &update)
        }

        // The box and the field are one object, as is usual.
        let names = Set((objects.value(objects.dictionary(catalog["/AcroForm"])?["/Fields"]) as? [Any] ?? []).compactMap { objects.text(objects.dictionary($0)?["/T"]) } + objects.signatureFields.map(\.name))
        let number = (1...).first { !names.contains("Signature\($0)") } ?? 1
        let signature = update.newReference(), field = update.newReference()
        var facts: [String: Any] = ["/Type": "/Sig", "/Filter": "/Adobe.PPKLite", "/SubFilter": "/ETSI.CAdES.detached", "/M": "u:" + request.date.pdfText, "/Name": "u:" + request.name]
        if let reason = request.reason?.nonEmpty { facts["/Reason"] = "u:" + reason }
        if let location = request.location?.nonEmpty { facts["/Location"] = "u:" + location }
        update.setSignature(signature, facts, room: Signing.room)
        // To be printed, and not to be moved.
        var box: [String: Any] = ["/Type": "/Annot", "/Subtype": "/Widget", "/FT": "/Sig", "/T": "u:Signature\(number)", "/F": 132, "/P": objects.pages[index], "/V": signature,
                                  "/Rect": [rect.minX, rect.minY, rect.maxX, rect.maxY].map { ($0 * 1000).rounded() / 1000 }]
        if let appearance { box["/AP"] = ["/N": appearance] }
        if look != nil, page.rotationAngle != 0 { box["/MK"] = ["/R": Int(page.rotationAngle)] }
        update.set(field, box)

        // A list may be an object of its own or a part of what it belongs to.
        func add(to dictionary: inout [String: Any], _ key: String) -> Bool {
            let list = (objects.value(dictionary[key]) as? [Any] ?? []) + [field]
            if let reference = dictionary[key] as? String, objects.value(reference) is [Any] {
                update.set(reference, list)
                return false
            }
            dictionary[key] = list
            return true
        }
        if add(to: &own, "/Annots") { update.set(objects.pages[index], own) }
        var form = objects.dictionary(catalog["/AcroForm"]) ?? [:]
        form["/SigFlags"] = 3
        _ = add(to: &form, "/Fields")
        if let reference = catalog["/AcroForm"] as? String, objects.dictionary(reference) != nil { update.set(reference, form) } else { update.set(root, catalog.merging(["/AcroForm": form]) { $1 }) }

        let size = Int(try bytes.seekToEnd()), copy = try QPDF.newFile(output)
        do {
            try bytes.pass(0..<size) { try copy.write(contentsOf: $0) }
            try copy.write(contentsOf: update.written(after: size, signature: signature))
            try copy.close()
        } catch { throw error as? Failure ?? Failure(.cannotWrite) }
        try check(output, pages: file.pageCount)
    }

    private func draw(_ look: SignatureLook, _ size: CGSize, turn: Int, _ frame: CGSize, _ update: inout PDFUpdate) throws -> String {
        let picture = try look.picture.map { path in
            guard let picture = MarkPicture.open(path, isCutOut: look.isCutOut) else { throw Failure(.notAnImage) }
            return picture
        }
        let layer = url("look.pdf")
        var box = CGRect(origin: .zero, size: size)
        guard let context = CGContext(layer as CFURL, mediaBox: &box, nil) else { throw Failure(.cannotWrite) }
        context.beginPage(mediaBox: &box)
        SignaturePainter.draw(look, picture: picture, size: size, in: context)
        context.endPage()
        context.closePDF()

        let drawn = try PDFObjects(of: layer, with: qpdf, in: folder, streams: "look"), turned = FieldPainter.turned(size, by: turn, into: CGRect(origin: .zero, size: frame))
        return try update.add(drawn, turned, size)
    }
}
