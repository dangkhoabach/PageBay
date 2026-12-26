import Foundation
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import PageBayCore

@Suite struct ProtectTests {
    let samples = Samples()

    private func run(_ file: String, _ action: Job.Action, password: String? = nil) throws -> Outcome {
        try samples.runner().run(Job(sources: [Source(path: file, password: password)], action: action))
    }

    @Test func theProtectedFileUsesAES256() throws {
        let file = samples.text("a.pdf", pages: 2)
        let result = try run(file.path, .lock(Lock(password: "Quarterly 2026"))).files[0]
        let bytes = try String(decoding: Data(contentsOf: URL(fileURLWithPath: result)), as: Unicode.ASCII.self)
        #expect(bytes.contains("/AESV3") && bytes.contains("/R 6"))
        let document = try #require(PDFDocument(url: URL(fileURLWithPath: result)))
        #expect(document.isLocked && !document.unlock(withPassword: "quarterly 2026") && document.unlock(withPassword: "Quarterly 2026"))
    }

    @Test func aPasswordWithVietnameseMarksIsNotSilentlyIgnored() {
        let file = samples.text("a.pdf", pages: 1)
        for password in ["mật khẩu", "café", "", "a\nb"] {
            #expect(throws: Failure(.passwordCharacters)) { try run(file.path, .lock(Lock(password: password))) }
        }
    }

    @Test func removingAPasswordGivesAnOpenFile() throws {
        let file = samples.text("a.pdf", pages: 2)
        let locked = try run(file.path, .lock(Lock(password: "abc"))).files[0]
        #expect(throws: Failure(.wrongPassword)) { try run(locked, .removePassword, password: "abd") }
        let open = try run(locked, .removePassword, password: "abc").files[0]
        #expect(PDFDocument(url: URL(fileURLWithPath: open))!.isEncrypted == false && pageText(open, 2) == pageText(file.path, 2))
        #expect(try run(file.path, .removePassword).files.isEmpty)
    }

    @Test func otherJobsKeepTheProtection() throws {
        let locked = try run(samples.scan("s.pdf", pages: 2).path, .lock(Lock(password: "abc"))).files[0]
        for action in [Job.Action.compress(.strong), .assemble(pages: [PagePick(source: 0, page: 2)]), .clean(information: true, flatten: false)] {
            let result = PDFDocument(url: URL(fileURLWithPath: try run(locked, action, password: "abc").files[0]))!
            #expect(result.isLocked && result.unlock(withPassword: "abc"))
        }
    }

    @Test func informationIsGoneFromTheBytes() throws {
        let document = PDFDocument(url: samples.text("a.pdf", pages: 1))!, url = samples.url("info.pdf")
        document.documentAttributes = [PDFDocumentAttribute.authorAttribute: "Jane Example", PDFDocumentAttribute.titleAttribute: "Secret plan"]
        document.write(to: url)
        let result = try run(url.path, .clean(information: true, flatten: false)).files[0]
        let attributes = PDFDocument(url: URL(fileURLWithPath: result))!.documentAttributes ?? [:]
        #expect(attributes[PDFDocumentAttribute.authorAttribute] == nil && attributes[PDFDocumentAttribute.titleAttribute] == nil)
        #expect(try Data(contentsOf: URL(fileURLWithPath: result)).range(of: Data("Jane Example".utf8)) == nil)
    }

    @Test func nothingHiddenStaysInPagesAndPictures() throws {
        func stream(_ dictionary: String, _ data: String) -> String { "<<\(dictionary)/Length \(data.utf8.count)>>stream\n\(data)\nendstream" }
        // The program that made the picture and the page left its own words in
        // each. The font called "Metadata" is something else.
        let parts = ["<</Type/Catalog/Pages 2 0 R/Metadata 6 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1>>",
                     "<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 300]/Contents 4 0 R/LastModified(D:20260102030405Z)/PieceInfo<</Maker<</Private(Hidden Hanna)>>>>"
                         + "/Resources<</XObject<</Im 5 0 R>>/Font 9 0 R>>>>",
                     stream("", "q 90 0 0 90 9 9 cm /Im Do Q BT /Metadata 20 Tf 20 200 Td (Words that stay) Tj ET"),
                     stream("/Type/XObject/Subtype/Image/Width 1/Height 1/ColorSpace/DeviceGray/BitsPerComponent 8/Metadata 7 0 R", "a"),
                     stream("/Type/Metadata/Subtype/XML", "<x>Author One</x>"), stream("/Type/Metadata/Subtype/XML", "<x>Author Two</x>"),
                     "<</Author(Author Three)/ModDate(D:20260102030405Z)>>", "<</Metadata 10 0 R>>",
                     "<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>"]
        let body = "%PDF-1.4\n" + parts.enumerated().map { "\($0.offset + 1) 0 obj\n\($0.element)\nendobj\n" }.joined()
            + "trailer\n<</Root 1 0 R/Info 8 0 R/Size 11>>\n%%EOF\n"
        let url = samples.url("hidden.pdf")
        try Data(body.utf8).write(to: url)
        #expect(try run(url.path, .inspect).inspection?.details == ["Author", "ModDate", "Metadata"])
        let result = try run(url.path, .clean(information: true, flatten: false)).files[0]
        #expect(try run(result, .inspect).inspection?.details == [])
        #expect(pageText(result).contains("Words that stay"))
        #expect(difference(url, URL(fileURLWithPath: result)) == 0)
        let plain = samples.url("plain.pdf")
        try QPDF(program: Samples.qpdf!).run([result, "--qdf", "--object-streams=disable", plain.path], in: samples.folder)
        let bytes = try Data(contentsOf: plain)
        for word in ["Author", "Hidden Hanna", "20260102", "PieceInfo"] { #expect(bytes.range(of: Data(word.utf8)) == nil, "\(word)") }
    }

    @Test func flatteningDrawsTheNotesIntoThePage() throws {
        let document = PDFDocument(url: samples.text("a.pdf", pages: 1))!, url = samples.url("note.pdf")
        let note = PDFAnnotation(bounds: CGRect(x: 100, y: 200, width: 200, height: 40), forType: .freeText, withProperties: nil)
        note.contents = "Approved"
        document.page(at: 0)!.addAnnotation(note)
        document.write(to: url)
        let result = try run(url.path, .clean(information: false, flatten: true)).files[0]
        #expect(PDFDocument(url: URL(fileURLWithPath: result))!.page(at: 0)!.annotations.isEmpty)
        #expect(pageText(result).contains("Approved"))
    }

    @Test func picturesFillThePageUpright() throws {
        for (type, name) in [(UTType.jpeg, "a.jpg"), (.png, "a.png"), (.heic, "a.heic"), (.tiff, "a.tiff")] {
            // Orientation 6: the stored top left corner is at the top right.
            let photo = samples.photo(name, type: type, width: 400, height: 300, orientation: 6)
            let result = try run(photo.path, .picturesToPDF(paper: .a4, margin: 20)).files[0]
            let page = PDFDocument(url: URL(fileURLWithPath: result))!.page(at: 0)!
            #expect(page.bounds(for: .mediaBox).size == CGSize(width: 595, height: 842))
            let bitmap = NSBitmapImageRep(data: page.thumbnail(of: CGSize(width: 595, height: 842), for: .cropBox).tiffRepresentation!)!
            let scale = Double(bitmap.pixelsWide) / 595
            func isRed(_ x: Double, _ y: Double) -> Bool { bitmap.colorAt(x: Int(x * scale), y: Int(y * scale)).map { $0.redComponent > 0.8 && $0.greenComponent < 0.3 } ?? false }
            #expect(isRed(540, 90) && !isRed(60, 90) && !isRed(540, 740), "\(name)")
        }
        #expect(throws: Failure(.notAnImage)) { try run(samples.text("t.pdf", pages: 1).path + "x", .picturesToPDF(paper: .a4, margin: 0)) }
    }

    @Test func pagesBecomePicturesAtTheAskedResolution() throws {
        let files = try run(samples.text("a.pdf", pages: 2).path, .pagesToPictures(PictureExport(format: .png, resolution: 144))).files
        let picture = try #require(NSBitmapImageRep(data: Data(contentsOf: URL(fileURLWithPath: files[1]))))
        #expect(files.count == 2 && picture.pixelsWide == 1190 && picture.pixelsHigh == 1684)
    }

    @Test func whatAFileAllowsIsWritten() throws {
        let file = samples.text("a.pdf", pages: 2)
        let open = try run(file.path, .lock(Lock(allowsPrinting: false, allowsCopying: false, allowsChanges: false))).files[0]
        let document = try #require(CGPDFDocument(URL(fileURLWithPath: open) as CFURL))
        #expect(document.isUnlocked && !document.allowsPrinting && !document.allowsCopying)
        #expect(PDFDocument(url: URL(fileURLWithPath: open))?.allowsDocumentChanges == false)
        #expect(throws: Failure(.passwordCharacters)) { try run(file.path, .lock(Lock())) }
        let closed = try run(file.path, .lock(Lock(password: "abc", allowsCopying: false))).files[0], both = try #require(CGPDFDocument(URL(fileURLWithPath: closed) as CFURL))
        #expect(!both.isUnlocked && both.unlockWithPassword("abc") && both.allowsPrinting && !both.allowsCopying)
    }

    @Test func aFileGetsNewDetails() throws {
        let file = samples.raw("a.pdf", ["<</Type/Catalog/Pages 2 0 R/Metadata 5 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1>>", "<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 300]>>",
                                         "<</Title(Old)/Author(Lan)/Creator(Word)/CreationDate(D:20250102030405+07'00')>>", Samples.stream("/Type/Metadata/Subtype/XML", "<x>Old</x>")], info: 4)
        var about = try #require(try run(file.path, .inspect).inspection).about
        #expect(about.title == "Old" && about.author == "Lan" && about.program == "Word" && about.created == Date(timeIntervalSince1970: 1_735_761_845))
        (about.title, about.author, about.keywords) = ("Hợp đồng số 12", "", "thuê nhà")
        let result = try run(file.path, .describe(about)).files[0], read = try #require(try run(result, .inspect).inspection).about
        #expect(read.title == "Hợp đồng số 12" && read.author.isEmpty && read.keywords == "thuê nhà" && read.program == "Word" && read.created == about.created && read.changed != nil)
        let plain = try samples.plain(result)
        #expect(plain.range(of: Data("<x>".utf8)) == nil && plain.range(of: Data("Lan".utf8)) == nil)
        // One that says nothing about itself yet.
        about.title = "Mới"
        let bare = samples.raw("b.pdf", ["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1>>", "<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 300]>>"])
        #expect(try run(run(bare.path, .describe(about)).files[0], .inspect).inspection?.about.title == "Mới")
    }
}
