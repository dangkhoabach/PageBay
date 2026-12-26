import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import PageBayCore

@Suite struct InspectTests {
    let samples = Samples()

    private func inspect(_ file: URL, password: String? = nil) throws -> Inspection {
        try #require(try samples.runner().run(Job(sources: [Source(path: file.path, password: password)], action: .inspect)).inspection)
    }

    @Test func scannedAndWrittenPagesAreToldApart() throws {
        let scan = samples.scan("scan.pdf", pages: 2), text = samples.text("text.pdf", pages: 1)
        let picks = [PagePick(source: 0, page: 1), PagePick(source: 1, page: 1), PagePick(source: 0, page: 2)]
        let joined = try samples.runner().run(Job(sources: [Source(path: scan.path), Source(path: text.path)], action: .assemble(pages: picks)))
        let facts = try inspect(URL(fileURLWithPath: joined.files[0]))
        #expect(facts.pages.map(\.hasText) == [false, true, false])
        #expect(facts.pages[0].pictures > 50_000 && facts.pages[1].pictures == 0 && facts.pages[2].pictures > 50_000)
        #expect(!facts.isProtected && !facts.isSigned && facts.notes == 0 && facts.fields == 0)
    }

    @Test func notesFieldsAndDetailsAreCounted() throws {
        let document = PDFDocument(url: samples.text("plain.pdf", pages: 1))!, page = document.page(at: 0)!
        page.addAnnotation(PDFAnnotation(bounds: CGRect(x: 50, y: 50, width: 30, height: 30), forType: .text, withProperties: nil))
        page.addAnnotation(PDFAnnotation(bounds: CGRect(x: 90, y: 50, width: 30, height: 30), forType: .link, withProperties: nil))
        let box = PDFAnnotation(bounds: CGRect(x: 50, y: 100, width: 120, height: 20), forType: .widget, withProperties: nil)
        box.widgetFieldType = .text
        box.fieldName = "name"
        page.addAnnotation(box)
        document.documentAttributes = [PDFDocumentAttribute.authorAttribute: "Someone"]
        let file = samples.url("form.pdf")
        document.write(to: file)
        let facts = try inspect(file)
        #expect(facts.notes == 1 && facts.fields == 1)
        #expect(facts.details.contains("Author"))
    }

    @Test func aProtectedFileSaysSo() throws {
        let locked = try samples.runner().run(Job(sources: [Source(path: samples.text("a.pdf", pages: 1).path)], action: .lock(Lock(password: "secret"))))
        #expect(try inspect(URL(fileURLWithPath: locked.files[0]), password: "secret").isProtected)
        #expect(throws: Failure(.needsPassword)) { try inspect(URL(fileURLWithPath: locked.files[0])) }
    }

    @Test func aSignedFileSaysSo() throws {
        // Only the part that marks a signature: PageBay never checks it.
        let body = "%PDF-1.4\n1 0 obj\n<</Type/Catalog/Pages 2 0 R/AcroForm<</Fields[4 0 R]/SigFlags 3>>>>\nendobj\n"
            + "2 0 obj\n<</Type/Pages/Kids[3 0 R]/Count 1>>\nendobj\n3 0 obj\n<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]/Annots[4 0 R]>>\nendobj\n"
            + "4 0 obj\n<</Type/Annot/Subtype/Widget/FT/Sig/T(s)/V 5 0 R/Rect[0 0 0 0]/P 3 0 R>>\nendobj\n"
            + "5 0 obj\n<</Type/Sig/Filter/Adobe.PPKLite/ByteRange[0 10 20 10]/Contents<00>>>\nendobj\ntrailer\n<</Root 1 0 R/Size 6>>\n%%EOF\n"
        let file = samples.url("signed.pdf")
        try Data(body.utf8).write(to: file)
        #expect(try inspect(file).isSigned)
    }

    /// Phones write where a photo was taken into the file.
    @Test func aPhotosPlaceDoesNotEndUpInTheDocument() throws {
        let plain = samples.photo("plain.jpg", type: .jpeg, width: 400, height: 300), photo = samples.url("photo.jpg")
        let image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(plain as CFURL, nil)!, 0, nil)!
        let target = CGImageDestinationCreateWithURL(photo as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(target, image, [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 10.5, kCGImagePropertyGPSLatitudeRef: "N"],
                                                   kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Telltale Phone"]] as CFDictionary)
        #expect(CGImageDestinationFinalize(target))
        #expect(try Data(contentsOf: photo).range(of: Data("Telltale".utf8)) != nil)
        let made = try samples.runner().run(Job(sources: [Source(path: photo.path)], action: .picturesToPDF(paper: .a4, margin: 0)))
        let bytes = try Data(contentsOf: URL(fileURLWithPath: made.files[0]))
        #expect(bytes.range(of: Data("Telltale".utf8)) == nil && bytes.range(of: Data("Exif".utf8)) == nil)
        // Still the camera's own pixels, not a second JPEG of them.
        #expect(bytes.range(of: Data("DCTDecode".utf8)) != nil)
    }
}

@Suite struct DeliveryTests {
    let samples = Samples()

    @Test func anExistingFileIsNeverWrittenOver() throws {
        let first = Delivery.freeName(for: "Hợp đồng", note: "nhẹ", ending: "pdf", in: samples.folder)
        #expect(first.lastPathComponent == "Hợp đồng (nhẹ).pdf")
        try Data("old".utf8).write(to: first)
        #expect(Delivery.freeName(for: "Hợp đồng", note: "nhẹ", ending: "pdf", in: samples.folder).lastPathComponent == "Hợp đồng (nhẹ) 2.pdf")
        // The same letters written the other way are the same file.
        #expect(Delivery.freeName(for: "Hợp đồng".decomposedStringWithCanonicalMapping, note: "nhẹ", ending: "pdf", in: samples.folder)
            .lastPathComponent.hasSuffix(" 2.pdf"))
        let made = samples.url("made")
        try Data("new".utf8).write(to: made)
        #expect(throws: Failure.self) { try Delivery.move(made, to: first) }
        #expect(try String(contentsOf: first, encoding: .utf8) == "old")
        #expect(try FileManager.default.contentsOfDirectory(atPath: samples.folder.path).filter { $0.hasPrefix(".PageBay") }.isEmpty)
    }

    @Test func aVeryLongNameStillFits() throws {
        let url = Delivery.freeName(for: String(repeating: "ộ", count: 120), note: "đọc được", ending: "pdf", in: samples.folder)
        #expect(url.lastPathComponent.utf8.count <= 255 && url.lastPathComponent.hasSuffix(" (đọc được).pdf".decomposedStringWithCanonicalMapping))
        try Data().write(to: url)
    }

    @Test func aFolderThatCannotBeWrittenIsAnError() throws {
        let made = samples.url("made"), closed = samples.url("closed")
        try Data("new".utf8).write(to: made)
        try FileManager.default.createDirectory(at: closed, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o500])
        #expect(throws: Failure.self) { try Delivery.move(made, to: closed.appendingPathComponent("a.pdf")) }
        #expect(FileManager.default.fileExists(atPath: made.path))
    }
}

@Suite struct SettingsTests {
    let samples = Samples()

    @Test func settingsComeBackAsTheyWereSaved() throws {
        var settings = Settings()
        settings.level = .strong
        settings.folder = "/tmp/x"
        let file = samples.url("deep/settings.json")
        try settings.save(to: file)
        #expect(Settings.load(from: file) == settings)
    }

    @Test func missingAndUnknownValuesFallBackToTheDefault() throws {
        let file = samples.url("settings.json")
        try Data(#"{"level":"enormous","fixTones":false,"later":1}"#.utf8).write(to: file)
        var expected = Settings()
        expected.fixTones = false
        #expect(Settings.load(from: file) == expected)
        try Data("not json".utf8).write(to: file)
        #expect(Settings.load(from: file) == Settings())
    }
}
