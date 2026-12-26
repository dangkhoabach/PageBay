import Foundation
import ImageIO
import PDFKit
import Testing
@testable import PageBayCore

@Suite struct ConvertTests {
    let samples = Samples()

    private func run(_ path: String, _ action: Job.Action, password: String? = nil) throws -> [String] {
        try samples.runner().run(Job(sources: [Source(path: path, password: password)], action: action)).files
    }

    @Test func textComesOutPageByPage() throws {
        let files = try run(samples.text("a.pdf", pages: 120, title: "Chương").path, .extractText)
        let text = try String(contentsOfFile: files[0], encoding: .utf8)
        #expect(files[0].hasSuffix(".txt") && text == text.precomposedStringWithCanonicalMapping)
        let pages = text.components(separatedBy: "\n\n")
        #expect(pages.count == 120 && pages[118].hasPrefix("Chương page 119\n" + Samples.sentences[0] + "\n" + Samples.sentences[1]))
        #expect(try run(samples.scan("s.pdf").path, .extractText).isEmpty)
    }

    /// Lines of a scan that was read come out one below the other.
    @Test @MainActor func aScanThatWasReadGivesItsLines() throws {
        let read = try run(samples.scan("s.pdf").path, .recognise(languages: ["vi-VT", "en-US"], fixTones: true))[0]
        let lines = try String(contentsOfFile: run(read, .extractText)[0], encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(lines.count == 7 && lines[1] == Samples.sentences[0], "\(lines)")
    }

    // MARK: - PDF/A

    private func objects(_ path: String) throws -> PDFObjects {
        try PDFObjects(of: URL(fileURLWithPath: path), with: QPDF(program: Samples.qpdf!), in: samples.folder)
    }

    /// Whether a file conforms is for veraPDF to say; this is what it looks
    /// for that macOS does not do by itself.
    @Test func aFileToKeepHasAllItNeeds() throws {
        let file = samples.raw("plain.pdf", ["<</Type/Catalog/Pages 2 0 R/Outlines 7 0 R>>", "<</Type/Pages/Kids[3 0 R 6 0 R]/Count 2/MediaBox[0 0 300 300]>>",
            "<</Type/Page/Parent 2 0 R/Rotate 90/Contents 4 0 R/Resources<</Font<</F 5 0 R>>>>/Annots[<</Type/Annot/Subtype/Link/Rect[10 20 60 40]/A<</S/URI/URI(https://example.com/a)>>>>"
                + "<</Type/Annot/Subtype/Link/Rect[10 60 60 80]/Dest[6 0 R/XYZ 0 250 0]>>]>>",
            Samples.stream("", "BT /F 20 Tf 20 200 Td (Words that stay) Tj ET"), "<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>",
            "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Resources<</Font<</F 5 0 R>>>>>>", "<</Type/Outlines/First 8 0 R/Last 8 0 R/Count 1>>",
            "<</Title(Second part)/Parent 7 0 R/Dest[6 0 R/Fit]>>", "<</Title(The title)>>"], info: 9)
        let result = try run(file.path, .archive)[0], document = try #require(PDFDocument(url: URL(fileURLWithPath: result)))
        #expect(try objects(result).pagesNotToKeep.isEmpty && objects(file.path).pagesNotToKeep == [0, 1])
        #expect(try objects(result).archiveCorrections.isEmpty)
        let bytes = try samples.plain(result)
        for word in ["pdfaid", "GTS_PDFA1"] { #expect(bytes.range(of: Data(word.utf8)) != nil, "\(word)") }
        #expect(pageText(result, 2).contains("Words that stay") && document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "The title")
        #expect(difference(file, URL(fileURLWithPath: result), page: 2) < 60)

        let outline = document.outlineRoot?.child(at: 0)
        #expect(outline?.label == "Second part" && outline?.destination?.page.map(document.index) == 1)
        let links = try #require(document.page(at: 0)).annotations
        #expect(links.compactMap(\.url?.absoluteString) == ["https://example.com/a"])
        #expect(links.contains { ($0.destination ?? ($0.action as? PDFActionGoTo)?.destination)?.page.map(document.index) == 1 })
        // The page was turned; the link turned with it.
        #expect(links.first { $0.url != nil }.map { $0.bounds.insetBy(dx: -1, dy: -1).contains(CGRect(x: 20, y: 240, width: 20, height: 50)) } == true, "\(links.map(\.bounds))")
    }

    /// macOS 27 writes this shading with numbers nobody can read back.
    @Test func aPageThatWouldLookDifferentIsKeptAsAPicture() throws {
        let shade = "<</FunctionType 4/Domain[0 1 0 1]/Range[0 1]"
        let function = Samples.stream(String(shade.dropFirst(2)), "{ add 2 div }")
        let tile = Samples.stream("/PatternType 1/PaintType 1/TilingType 1/BBox[0 0 100 100]/XStep 100/YStep 100/Resources<</Shading<</S 8 0 R>>>>", "q 100 0 0 100 0 0 cm /S sh Q")
        let file = samples.raw("pattern.pdf", ["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R 10 0 R]/Count 2/MediaBox[0 0 300 300]>>",
            "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Resources<</Font<</F 5 0 R>>/Pattern<</P 6 0 R>>/Shading<</S 8 0 R>>>>>>",
            Samples.stream("", "/Pattern cs /P scn 0 0 300 200 re f 0 g BT /F 20 Tf 20 240 Td (Words above) Tj ET"), "<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>", tile, function,
            "<</ShadingType 1/ColorSpace/DeviceGray/Function 7 0 R>>", "null",
            "<</Type/Page/Parent 2 0 R/Contents 11 0 R/Resources<</Font<</F 5 0 R>>>>>>", Samples.stream("", "BT /F 20 Tf 20 200 Td (Plain page) Tj ET")])
        let result = try run(file.path, .archive)[0]
        #expect(pageText(result, 1).contains("Words above") && pageText(result, 2).contains("Plain page"))
        let (before, after) = (Drawn(file.path), Drawn(result))
        for (x, y) in [(0.1, 0.1), (0.5, 0.3), (0.95, 0.6), (0.3, 0.5)] { #expect(zip(before.color(x, y), after.color(x, y)).allSatisfy { abs($0 - $1) < 30 }, "\(x) \(y)") }
        let made = try objects(result), drawings = made.pages.map { made.dictionary(made.resources(ofPage: $0)["/XObject"])?.count ?? 0 }
        // macOS 26 still writes the shading right, and the page stays as it is.
        if #available(macOS 27, *) { #expect(drawings == [1, 0], "\(drawings)") } else { #expect(drawings[0] <= 1 && drawings[1] == 0, "\(drawings)") }
    }

    @Test func aLockedFileIsKeptWithoutItsPassword() throws {
        let locked = try run(samples.text("a.pdf", pages: 1).path, .lock(Lock(password: "abc")))[0]
        let result = try run(locked, .archive, password: "abc")[0]
        #expect(PDFDocument(url: URL(fileURLWithPath: result))?.isEncrypted == false && pageText(result).contains(Samples.sentences[0]))
    }

    @Test @MainActor func aScanThatWasReadStaysSearchableAndAsLight() throws {
        let read = try run(samples.scan("s.pdf", pages: 3).path, .recognise(languages: ["vi-VT"], fixTones: true))[0], result = try run(read, .archive)[0]
        #expect(pageText(result, 3).contains(Samples.sentences[1]))
        #expect(Double(fileSize(URL(fileURLWithPath: result))) < Double(fileSize(URL(fileURLWithPath: read))) * 1.1)
    }

    /// Many programs ask for their scans to be smoothed, which PDF/A does not
    /// know: the letters' edges differ a little, and the picture must stay.
    @Test func aScanIsNotEncodedOnceMore() throws {
        let page = Samples.picture(resolution: 200, colour: false, title: "Scan"), data = NSMutableData()
        let target = try #require(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(target, page, nil)
        CGImageDestinationFinalize(target)
        let file = samples.url("smooth.pdf"), context = try #require(CGContext(file as CFURL, mediaBox: nil, nil))
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        context.beginPage(mediaBox: &box)
        context.draw(try #require(CGImage(jpegDataProviderSource: CGDataProvider(data: data)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)), in: box)
        context.endPage()
        context.closePDF()
        #expect(try samples.plain(file.path).range(of: Data("/Interpolate true".utf8)) != nil)
        let result = try Data(contentsOf: URL(fileURLWithPath: run(file.path, .archive)[0]))
        #expect(result.range(of: data as Data) != nil)
    }
}
