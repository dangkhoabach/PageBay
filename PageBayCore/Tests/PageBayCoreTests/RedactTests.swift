import CoreText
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

    @Test @MainActor func theRestOfThePageCanStillBeSearched() throws {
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
            let drawn = Drawn(result), size = Recogniser.uprightSize(of: CGPDFDocument(URL(fileURLWithPath: result) as CFURL)!.page(at: 1)!)
            #expect(size == (turn % 180 == 0 ? CGSize(width: 500, height: 400) : CGSize(width: 400, height: 500)))
            #expect(drawn.color(0.12, 0.72) == [0, 0, 0] && drawn.color(0.38, 0.88) == [0, 0, 0])
            for (x, y) in [(0.07, 0.8), (0.43, 0.8), (0.25, 0.66), (0.25, 0.94), (0.9, 0.1)] { #expect(drawn.color(x, y)[1] > 240, "\(turn) \(x) \(y)") }
        }
    }

    @Test @MainActor func everyPlaceOfAWordIsFoundAndCovered() throws {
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

    // MARK: - Pages that stay sharp

    private func outcome(_ file: URL, _ redactions: [Redaction]) throws -> (path: String, sharp: [Int]) {
        let outcome = try samples.runner().run(Job(sources: [Source(path: file.path)], action: .redact(redactions, languages: [], fixTones: false)))
        return (outcome.files[0], try #require(outcome.keptSharp))
    }

    /// In every way a PDF may write it.
    private func holds(_ bytes: Data, _ word: String) -> Bool {
        let plain = Data(word.utf8), wide = word.data(using: .utf16BigEndian)!
        let codes = [plain, wide].flatMap { data in ["%02X", "%02x"].map { form in Data(data.map { String(format: form, $0) }.joined().utf8) } }
        return ([plain, wide, Data(word.reversed().map(String.init).joined().utf8)] + codes).contains { bytes.range(of: $0) != nil }
    }

    /// A page of 400 by 400 points, written in Helvetica as F.
    private func page(_ name: String, _ content: String, resources: String = "", fonts: String = "", facts: String = "", more: [String] = []) -> URL {
        samples.raw(name, ["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 400 400]>>",
                           "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Resources<</Font<</F 5 0 R\(fonts)>>\(resources)>>\(facts)>>", Samples.stream("", content), "<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>"] + more)
    }

    private func box(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> CGRect { CGRect(x: x / 400, y: y / 400, width: width / 400, height: height / 400) }

    @Test func textUnderABoxGoesAndTheRestIsStillText() throws {
        let image = "/Type/XObject/Subtype/Image/Width 4/Height 1/BitsPerComponent 8/ColorSpace/DeviceGray"
        let content = """
            /Span<</ActualText(Open SECRET-1)>>BDC BT /F 20 Tf 20 300 Td [(Open SEC)-20(RET-1) 30 ( after)] TJ ET EMC % SECRET-2
            BT /F 20 Tf 20 240 Td <5345435245542D33> Tj 0 -60 Td (Untouched) Tj ET q 90 0 0 90 290 280 cm /Im Do Q /Fm Do
            q 60 0 0 20 20 100 cm BI /W 6 /H 1 /BPC 8 /CS /G ID SECRET EI Q /SECRET-4 MP
            """
        let file = page("sharp.pdf", content, resources: "/XObject<</Im 6 0 R/Fm 7 0 R>>", facts: "/Annots[8 0 R 9 0 R]", more: [
            Samples.stream(image + "/SMask 10 0 R/Metadata 11 0 R", "SEC1"), Samples.stream("/Type/XObject/Subtype/Form/BBox[0 0 400 400]/Resources<</Font<</F 5 0 R>>>>/PieceInfo<</M<</Private(SECRET-5)>>>>", "BT /F 20 Tf 20 40 Td (SECRET-6 kept) Tj ET"),
            "<</Type/Annot/Subtype/Link/Rect[80 295 120 315]/A<</S/URI/URI(https://SECRET-7)>>>>", "<</Type/Annot/Subtype/Link/Rect[20 175 120 200]/A<</S/URI/URI(https://example.com/kept)>>>>",
            Samples.stream(image, "MAS4"), Samples.stream("/Type/Metadata/Subtype/XML", "SECRET-8"),
        ])
        let boxes = [box(73, 292, 88, 26), box(15, 232, 120, 26), box(286, 270, 70, 110), box(15, 95, 70, 30), box(18, 34, 96, 24)]
        let (result, sharp) = try outcome(file, [Redaction(page: 1, boxes: boxes)]), bytes = try samples.plain(result), before = try samples.plain(file.path)
        #expect(sharp == [1])
        #expect(["SECRET-1", "SECRET-3", "SEC1", "MAS4", "SECRET-6", "SECRET-7"].allSatisfy { holds(before, $0) })
        for word in ["SEC", "RET", "MAS", "Private"] { #expect(!holds(bytes, word), "\(word)") }
        let text = pageText(result), drawn = Drawn(result)
        #expect(["Open", "after", "Untouched", "kept"].allSatisfy(text.contains) && !text.contains("-"), "\(text)")
        #expect(bytes.range(of: Data("example.com/kept".utf8)) != nil)
        for box in boxes { #expect(drawn.color(box.midX, box.midY) == [0, 0, 0] && drawn.color(box.minX + 0.004, box.minY + 0.004) == [0, 0, 0]) }
        // The words beside the boxes have not moved, and the image is still
        // there where it was not covered.
        for (x, y, width, height) in [(20, 175, 120, 30), (18, 292, 52, 26), (371, 285, 8, 80)] {
            let area = box(Double(x), Double(y), Double(width), Double(height))
            #expect(drawn.ink(area) > 0.01 && abs(drawn.ink(area) - Drawn(file.path).ink(area)) < 0.002, "\(x) \(y)")
        }
    }

    /// The letters a font still has would tell what was written.
    @Test func fontsKeepOnlyTheLettersThatAreLeft() throws {
        for font in ["ArialMT", "TimesNewRomanPSMT"] {
            let file = samples.page("\(font).pdf") { context in
                Samples.write("QXZữ secret", 60, 700, font, in: context)
                Samples.write("một hai ba", 60, 600, font, in: context)
            }
            func letters(_ path: String) throws -> (named: Set<String>, drawn: Int) {
                var named: Set<String> = [], drawn = 0
                for part in try samples.plain(path).split(separator: Data("endstream".utf8)) {
                    guard let start = part.range(of: Data("\nstream\n".utf8))?.upperBound else { continue }
                    let data = Data(part[start...])
                    if data.range(of: Data("begincmap".utf8)) != nil { named.formUnion(CMap(data).texts.values) }
                    if let provider = CGDataProvider(data: data as CFData), TrueType(data) != nil, let own = CGFont(provider) {
                        let font = CTFontCreateWithGraphicsFont(own, 1000, nil, nil)
                        drawn += (1..<own.numberOfGlyphs).filter { CTFontCreatePathForGlyph(font, CGGlyph($0), nil) != nil }.count
                    }
                }
                return (named, drawn)
            }
            let (result, sharp) = try outcome(file, [Redaction(page: 1, boxes: [CGRect(x: 0.05, y: 690 / 842, width: 0.5, height: 25 / 842)])])
            let before = try letters(file.path), after = try letters(result)
            #expect(sharp == [1] && before.named.isSuperset(of: ["ữ", "ộ"]) , "\(font) \(before)")
            #expect(!after.named.contains("ữ") && after.named.contains("ộ") && (9...11).contains(after.drawn) && before.drawn > 17, "\(font) \(after)")
            #expect(pageText(result).trimmingCharacters(in: .whitespacesAndNewlines) == "một hai ba")
        }
    }

    /// Pages often name the same font differently.
    @Test func aFontOfTwoPagesKeepsTheLettersOfBoth() throws {
        let file = samples.office("office.pdf", [("Quiz Kept", "Ưu tiên"), ("Vexed jolt", "Phẩm chất")])
        let (result, sharp) = try outcome(file, [Redaction(page: 1, boxes: [CGRect(x: 55 / 595.0, y: 695 / 842, width: 26 / 595, height: 16 / 842), CGRect(x: 55 / 595.0, y: 595 / 842, width: 22 / 595, height: 18 / 842)])])
        #expect(sharp == [1] && pageText(result).contains("Kept") && pageText(result).contains("tiên") && !pageText(result).contains("Q") && !pageText(result).contains("Ư"), "\(sharp) \(pageText(result))")
        #expect(pageText(result, 2) == pageText(file.path, 2) && difference(file, URL(fileURLWithPath: result), page: 2) == 0)
        #expect(fileSize(URL(fileURLWithPath: result)) < 80_000)
        let bytes = try samples.plain(result)
        #expect(bytes.range(of: Data("<01AF>".utf8)) == nil && bytes.range(of: Data("<00EA>".utf8)) != nil)
    }

    /// Bars may be a code: under a box, nothing of them is left.
    @Test func linesAndBarsAreCutAtTheBox() throws {
        let file = page("bars.pdf", "1 w 20 200 m 380 200 l S 131.3131 210 2 50 re f 141.4141 150 3 200 re f 151.5151 220 m 151.5151 230 l S 60 180 20 20 re f")
        let (result, sharp) = try outcome(file, [Redaction(page: 1, boxes: [box(100, 190, 100, 100)])]), content = try samples.plain(result), drawn = Drawn(result, scale: 4)
        #expect(sharp == [1])
        for number in ["131.3", "151.5"] { #expect(content.range(of: Data(number.utf8)) == nil, "\(number)") }
        for (x, y, isInk) in [(60.0, 200.0, true), (300, 200, true), (142.9, 170, true), (142.9, 320, true), (70, 190, true), (90, 230, false), (210, 230, false), (132.3, 300, false)] {
            #expect((drawn.color(x / 400, y / 400)[0] < 128) == isInk, "\(x) \(y)")
        }
    }

    /// What cannot be judged makes the page a picture, as black and as empty.
    @Test(arguments: [
        ("curve", "120 190 m 130 260 160 260 170 190 c f", ""),
        ("shape", "120 190 m 150 280 l 170 190 l 160 185 l h f", ""),
        ("gradient", "/Pattern cs /P scn 100 200 80 80 re f", "/Pattern<</P<</Type/Pattern/PatternType 2/Shading<</ShadingType 2/ColorSpace/DeviceGray/Coords[100 0 200 0]/Function<</FunctionType 2/Domain[0 1]/C0[0]/C1[1]/N 1>>>>>>>>"),
        ("unknown width", "BT /G 20 Tf 120 220 Td (SECRET) Tj ET", "/G<</Type/Font/Subtype/TrueType/BaseFont/Nowhere/FirstChar 65/LastChar 65/Widths[600]/FontDescriptor<</Type/FontDescriptor/FontName/Nowhere/Flags 32>>>>"),
        ("cut out by letters", "q BT /F 40 Tf 7 Tr 120 220 Td (SECRET) Tj ET 100 200 80 80 re f Q", ""),
    ]) func whatIsNotCertainBecomesAPicture(name: String, content: String, resources: String) throws {
        let isFont = resources.hasPrefix("/G"), file = page("\(name).pdf", content + " BT /F 20 Tf 20 40 Td (Below) Tj ET", resources: isFont ? "" : resources, fonts: isFont ? resources : "")
        let (result, sharp) = try outcome(file, [Redaction(page: 1, boxes: [box(110, 210, 120, 80)])])
        #expect(sharp.isEmpty && pageText(result).allSatisfy(\.isWhitespace), "\(name) \(sharp) \(pageText(result))")
        let bytes = try samples.plain(result)
        #expect(Drawn(result).color(0.4, 0.6) == [0, 0, 0] && !holds(bytes, "SECRET"), "\(name)")
    }

    /// An image that another page shows as well stays whole there.
    @Test func otherPagesKeepWhatTheyShare() throws {
        let image = Samples.stream("/Type/XObject/Subtype/Image/Width 4/Height 1/BitsPerComponent 8/ColorSpace/DeviceGray", "\u{1}\u{2}\u{3}\u{4}")
        let file = samples.raw("two.pdf", ["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2/MediaBox[0 0 400 400]/Resources<</XObject<</Im 6 0 R>>/Font<</F 7 0 R>>>>>>",
                                           "<</Type/Page/Parent 2 0 R/Contents 5 0 R>>", "<</Type/Page/Parent 2 0 R/Contents 5 0 R/Rotate 90>>",
                                           Samples.stream("", "q 200 0 0 200 100 100 cm /Im Do Q BT /F 20 Tf 20 40 Td (Words) Tj ET"), image, "<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>"])
        let (result, sharp) = try outcome(file, [Redaction(page: 1, boxes: [box(90, 90, 100, 220)])])
        #expect(sharp == [1] && pageText(result, 1).contains("Words") && difference(file, URL(fileURLWithPath: result), page: 2) == 0)
        // Of a page that is black all over, nothing stays.
        let (all, both) = try outcome(file, [1, 2].map { Redaction(page: $0, boxes: [CGRect(x: 0, y: 0, width: 1, height: 1)]) }), bytes = try samples.plain(all)
        #expect(both == [1, 2] && bytes.range(of: Data([1, 2, 3, 4])) == nil && !holds(bytes, "Words") && (1...2).allSatisfy { Drawn(all, $0).ink(CGRect(x: 0, y: 0, width: 1, height: 1)) > 0.99 })
    }

    @Test func whatCannotBeDoneIsRefused() throws {
        let file = samples.text("a.pdf", pages: 1)
        #expect(throws: Failure(.nothingSelected)) { try run(file, []) }
        #expect(throws: Failure(.nothingSelected)) { try run(file, [Redaction(page: 1, boxes: [])]) }
        #expect(throws: Failure(.badRange)) { try run(file, [Redaction(page: 2, boxes: [CGRect(x: 0, y: 0, width: 1, height: 1)])]) }
        let locked = try samples.runner().run(Job(sources: [Source(path: file.path)], action: .lock(Lock(password: "abc")))).files[0]
        let result = try run(URL(fileURLWithPath: locked), [Redaction(page: 1, boxes: [CGRect(x: 0, y: 0, width: 1, height: 1)])], password: "abc")
        #expect(PDFDocument(url: URL(fileURLWithPath: result))!.isLocked && Drawn(result, password: "abc").color(0.5, 0.5) == [0, 0, 0])
    }
}
