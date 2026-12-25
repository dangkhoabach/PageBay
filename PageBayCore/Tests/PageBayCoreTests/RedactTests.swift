import Foundation
import PDFKit
import Testing
@testable import PageBayCore

@Suite struct RedactTests {
    let samples = Samples()

    private func run(_ file: URL, _ redactions: [Redaction], languages: [String] = [], password: String? = nil) throws -> String {
        try samples.runner().run(Job(sources: [Source(path: file.path, password: password)], action: .redact(redactions, languages: languages, fixTones: false))).files[0]
    }

    /// Two pages with the same resources, and the first page's words again in
    /// every other place a PDF has for them.
    private func leaky(_ name: String, layers: Bool = false) -> URL {
        let image = "/Type/XObject/Subtype/Image/Width 4/Height 1/ColorSpace/DeviceGray/BitsPerComponent 8"
        return samples.raw(name, [
            "<</Type/Catalog/Pages 2 0 R/Outlines 10 0 R/AcroForm<</Fields[12 0 R]>>/StructTreeRoot 13 0 R/Metadata 14 0 R/Names<</EmbeddedFiles<</Names[(SECRET-file)15 0 R]>>/JavaScript<</Names[(j)<</S/JavaScript/JS(SECRET-script)>>]>>>>"
                + (layers ? "/OCProperties<</OCGs[18 0 R]/D<</OFF[18 0 R]>>>>" : "") + ">>",
            "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2/Resources 5 0 R/MediaBox[0 0 400 400]>>",
            "<</Type/Page/Parent 2 0 R/Contents 6 0 R/Annots[12 0 R 17 0 R]/Thumb 8 0 R/PieceInfo<</Maker<</Private(SECRET-maker)>>>>>>",
            "<</Type/Page/Parent 2 0 R/Contents 7 0 R/Annots[<</Type/Annot/Subtype/Link/Rect[10 10 90 30]/Dest[3 0 R/Fit]/Contents(SECRET-link)>>"
                + "<</Type/Annot/Subtype/Link/Rect[10 40 90 60]/A<</S/URI/URI(https://example.com/kept)>>>>]/B[16 0 R]>>",
            "<</Font<</F 9 0 R>>/XObject<</One 8 0 R/Two 11 0 R>>\(layers ? "/Properties<</L 18 0 R>>" : "")>>",
            Samples.stream("", "BT /F 20 Tf 20 300 Td (SECRET-text here) Tj ET BT /F 20 Tf 20 100 Td (Public words) Tj ET q 90 0 0 90 200 200 cm /One Do Q"),
            Samples.stream("", "BT /F 20 Tf 20 300 Td (Second page) Tj ET q 90 0 0 90 200 200 cm /Two Do Q"
                + (layers ? " /OC /L BDC BT /F 20 Tf 20 200 Td (SECRET-layer) Tj ET EMC" : "")),
            Samples.stream(image, "SEC1"), "<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>",
            "<</Type/Outlines/First 19 0 R/Last 19 0 R/Count 1>>", Samples.stream(image, "PUB2"),
            "<</Type/Annot/Subtype/Widget/FT/Tx/T(SECRET-field)/V(SECRET-value)/DA(/F 12 Tf 0 g)/Rect[20 340 200 360]/P 3 0 R>>",
            "<</Type/StructTreeRoot/K<</S/P/ActualText(SECRET-tag)/Pg 3 0 R>>>>",
            Samples.stream("/Type/Metadata/Subtype/XML", "<x>SECRET-xmp</x>"), "<</Type/Filespec/F(SECRET.txt)/Desc(SECRET-attachment)>>",
            "<</Type/Bead/P 3 0 R/T<</I<</Title(SECRET-thread)>>>>>>",
            "<</Type/Annot/Subtype/Text/Contents(SECRET-note)/Rect[300 300 320 320]/P 3 0 R>>", "<</Type/OCG/Name(SECRET-group)>>",
            "<</Title(SECRET-heading)/Parent 10 0 R/Dest[3 0 R/Fit]>>", "<</Title(SECRET-title)/Author(SECRET-author)>>",
        ], info: 20)
    }

    @Test func nothingOfWhatWasHiddenIsLeftAnywhere() throws {
        let file = leaky("leaky.pdf"), before = try Data(contentsOf: file)
        let result = try run(file, [Redaction(page: 1, boxes: [CGRect(x: 0.03, y: 0.73, width: 0.6, height: 0.2), CGRect(x: 0.48, y: 0.48, width: 0.27, height: 0.27)])])
        let bytes = try samples.plain(result)
        for word in ["SECRET", "SEC1"] { #expect(bytes.range(of: Data(word.utf8)) == nil, "\(word)") }
        // Text is not always written in one byte a letter.
        #expect(bytes.range(of: "SECRET".data(using: .utf16BigEndian)!) == nil)
        // The other page is still itself, with the link that leads outside.
        #expect(pageText(result, 2).contains("Second page") && bytes.range(of: Data("PUB2".utf8)) != nil && bytes.range(of: Data("example.com/kept".utf8)) != nil)
        #expect(try Data(contentsOf: file) == before)
    }

    @Test func hiddenLayersStayHidden() throws {
        let result = try run(leaky("layers.pdf", layers: true), [Redaction(page: 1, boxes: [CGRect(x: 0, y: 0.7, width: 1, height: 0.3)])])
        let bytes = try samples.plain(result)
        #expect(bytes.range(of: Data("SECRET".utf8)) == nil)
        // The other page is a picture too, and what was hidden on it did not show up.
        let drawn = Drawn(result, 2)
        #expect(drawn.ink(CGRect(x: 0, y: 0.7, width: 0.5, height: 0.15)) > 0.01 && drawn.ink(CGRect(x: 0, y: 0.45, width: 0.45, height: 0.15)) == 0)
    }

    @Test func theRestOfThePageCanStillBeSearched() throws {
        let file = samples.text("a.pdf", pages: 3, title: "Hidden")
        // The first line, which starts with the title.
        let line = CGRect(x: 0.08, y: 755 / 842, width: 0.5, height: 18 / 842)
        let result = try run(file, [Redaction(page: 2, boxes: [line])], languages: ["vi-VT", "en-US"])
        #expect(!pageText(result, 2).contains("Hidden") && pageText(result, 2).contains("stays unchanged"))
        #expect(pageText(result, 1).contains("Hidden page 1") && pageText(result, 3).contains("Hidden page 3"))
        #expect(Drawn(result, 2).color(0.3, 763 / 842) == [0, 0, 0])
        #expect(difference(file, URL(fileURLWithPath: result), page: 3) == 0)
    }

    /// Boxes are drawn on the page as it is seen.
    @Test func boxesLandWhereTheyWereDrawnOnTurnedAndCroppedPages() throws {
        for turn in [0, 90, 180, 270] {
            let page = "<</Type/Page/Parent 2 0 R/MediaBox[0 0 700 500]/CropBox[100 50 600 450]/Rotate \(turn)/Contents 4 0 R>>"
            let file = samples.raw("turn-\(turn).pdf", ["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1>>", page, Samples.stream("", "0.8 1 0.8 rg 0 0 700 500 re f")])
            let result = try run(file, [Redaction(page: 1, boxes: [CGRect(x: 0.1, y: 0.7, width: 0.3, height: 0.2)])])
            let drawn = Drawn(result), size = PDFDocument(url: URL(fileURLWithPath: result))!.page(at: 0)!.bounds(for: .cropBox).size
            #expect(size == (turn % 180 == 0 ? CGSize(width: 500, height: 400) : CGSize(width: 400, height: 500)))
            #expect(drawn.color(0.12, 0.72) == [0, 0, 0] && drawn.color(0.38, 0.88) == [0, 0, 0])
            for (x, y) in [(0.07, 0.8), (0.43, 0.8), (0.25, 0.66), (0.25, 0.94), (0.9, 0.1)] { #expect(drawn.color(x, y)[1] > 240, "\(turn) \(x) \(y)") }
        }
    }

    @Test func everyPlaceOfAWordIsFoundAndCovered() throws {
        let file = samples.text("a.pdf", pages: 3, title: "Nguyễn Hà"), runner = samples.runner()
        func find(_ words: String) throws -> [Redaction] { try runner.run(Job(sources: [Source(path: file.path)], action: .find(words))).found ?? [] }
        // However the accents are written, and in any case.
        for words in ["nguyễn hà", "Nguyễn Hà".decomposedStringWithCanonicalMapping] { #expect(try find(words).map { [$0.page, $0.boxes.count] } == [[1, 1], [2, 1], [3, 1]], "\(words)") }
        #expect(try find("nowhere to be found").isEmpty)
        let result = try run(file, find("Nguyễn Hà"), languages: ["vi-VT"])
        for page in 1...3 {
            #expect(!pageText(result, page).contains("Hà") && pageText(result, page).contains("page \(page)"), "\(pageText(result, page).prefix(60))")
            #expect(Drawn(file.path, page).ink(CGRect(x: 0.1, y: 0.89, width: 0.05, height: 0.03)) > 0.02 && Drawn(result, page).color(0.12, 763 / 842) == [0, 0, 0])
        }
    }

    @Test func whatCannotBeDoneIsRefused() throws {
        let file = samples.text("a.pdf", pages: 1)
        #expect(throws: Failure(.nothingSelected)) { try run(file, []) }
        #expect(throws: Failure(.nothingSelected)) { try run(file, [Redaction(page: 1, boxes: [])]) }
        #expect(throws: Failure(.badRange)) { try run(file, [Redaction(page: 2, boxes: [CGRect(x: 0, y: 0, width: 1, height: 1)])]) }
        let locked = try samples.runner().run(Job(sources: [Source(path: file.path)], action: .setPassword("abc"))).files[0]
        let result = try run(URL(fileURLWithPath: locked), [Redaction(page: 1, boxes: [CGRect(x: 0, y: 0, width: 1, height: 1)])], password: "abc")
        #expect(PDFDocument(url: URL(fileURLWithPath: result))!.isLocked && Drawn(result, password: "abc").color(0.5, 0.5) == [0, 0, 0])
    }
}
