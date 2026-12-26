import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import PageBayCore

/// Some read scans: like RecogniseTests, one after the other.
@Suite(.serialized) @MainActor struct WordTests {
    private let samples = Samples()

    private func convert(_ file: URL, languages: [String] = []) throws -> URL {
        URL(fileURLWithPath: try #require(try samples.runner().run(Job(sources: [Source(path: file.path)], action: .word(languages: languages, fixTones: !languages.isEmpty))).files.first))
    }

    private func paper(isScan: Bool) -> URL {
        samples.page("paper.pdf", isScan: isScan) { context in
            Samples.write("QUY CHẾ LÀM VIỆC", 220, 770, "TimesNewRomanPS-BoldMT", 14, in: context)
            Samples.write("Bên A giao cho bên B thực hiện toàn bộ khối lượng công việc theo hồ sơ thiết", 72, 730, in: context)
            Samples.write("kế đã được phê duyệt, bảo đảm chất lượng, an toàn và đúng tiến độ hai bên", 72, 714, in: context)
            Samples.write("đã thống nhất.", 72, 698, in: context)
            Samples.table([["STT", "Nội dung công việc", "Đơn vị"], ["1", "Đào đất móng", "m3"], ["2", "Đổ bê tông lót", "m3"]], widths: [40, 260, 100], at: CGPoint(x: 72, y: 670), in: context)
            Samples.write("Hai bên cam kết thực hiện đúng các điều khoản đã ghi.", 72, 560, "TimesNewRomanPS-ItalicMT", in: context)
        }
    }

    /// What a word processor makes of it.
    @Test(arguments: [false, true]) func aPaperBecomesParagraphsAndATable(isScan: Bool) throws {
        let file = try convert(paper(isScan: isScan), languages: isScan ? ["vi-VT", "en-US"] : [])
        let text = try NSAttributedString(url: file, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil), string = text.string as NSString
        #expect(text.string.contains("Bên A giao cho bên B thực hiện toàn bộ khối lượng công việc theo hồ sơ thiết kế đã được phê duyệt, bảo đảm chất lượng, an toàn và đúng tiến độ hai bên đã thống nhất."), "\(text.string)")
        func font(_ words: String) -> NSFont? {
            let range = string.range(of: words)
            return range.location == NSNotFound ? nil : text.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
        }
        let title = try #require(font("QUY CHẾ")), body = try #require(font("Bên A")), last = try #require(font("Hai bên cam"))
        #expect(title.fontDescriptor.symbolicTraits.contains(.bold) && !body.fontDescriptor.symbolicTraits.contains(.bold) && last.fontDescriptor.symbolicTraits.contains(.italic))
        let size = try #require(try Samples.part("word/styles.xml", of: file).firstMatch(of: /ascii="Times New Roman".*?<w:sz w:val="(\d+)"/)).1
        #expect(abs(Double(size)! / 2 - 13) <= (isScan ? 0.5 : 0))
        let cell = string.range(of: "Đổ bê tông lót"), style = try #require(text.attribute(.paragraphStyle, at: cell.location, effectiveRange: nil) as? NSParagraphStyle)
        let place = try #require(style.textBlocks.first as? NSTextTableBlock)
        #expect(place.startingRow == 2 && place.startingColumn == 1 && place.table.numberOfColumns == 3)
        // No picture of the page is left in the file.
        #expect(try !Samples.part("word/document.xml", of: file).contains("<w:drawing"))
    }

    @Test func aHeaderIsWrittenOnceAndPagesFollow() throws {
        let one = samples.text("a.pdf", pages: 3, title: "Trang"), text = try convert(one), words = try Samples.part("word/document.xml", of: text)
        for page in 1...3 { #expect(words.contains("Trang page \(page)")) }
        #expect(words.components(separatedBy: "độc lập, tự do, hạnh phúc").count == 4)
    }

    /// Its two sides are cells of one row, however close they stand.
    @Test func aLetterheadStandsInTwoColumns() throws {
        let file = samples.page("letter.pdf") { context in
            Samples.write("BỘ VĂN HÓA, THỂ THAO VÀ DU LỊCH", 40, 770, "TimesNewRomanPS-BoldMT", 12, in: context)
            Samples.write("CỘNG HÒA XÃ HỘI CHỦ NGHĨA VIỆT NAM", 269, 770, "TimesNewRomanPS-BoldMT", 12, in: context)
            Samples.write("Độc lập - Tự do - Hạnh phúc", 314, 754, "TimesNewRomanPS-BoldMT", 13, in: context)
            Samples.write("Số: 29/2026/TT-BVHTTDL", 75, 728, in: context)
            Samples.write("Hà Nội, ngày 09 tháng 12 năm 2026", 295, 728, "TimesNewRomanPS-ItalicMT", in: context)
            Samples.write("Căn cứ Nghị định số 298/2026/NĐ-CP ngày 27 tháng 7 năm 2026 của Chính phủ;", 72, 680, in: context)
        }
        let text = try NSAttributedString(url: convert(file), options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil)
        func column(_ words: String) -> Int? {
            let place = (text.string as NSString).range(of: words).location
            return place == NSNotFound ? nil : ((text.attribute(.paragraphStyle, at: place, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks.first as? NSTextTableBlock)?.startingColumn
        }
        #expect(["BỘ VĂN HÓA", "Số: 29"].allSatisfy { column($0) == 0 } && ["CỘNG HÒA", "Độc lập", "Hà Nội"].allSatisfy { column($0) == 1 } && column("Căn cứ") == nil, "\(text.string)")
    }

    /// An upright page and then wide ones, over which a table goes on.
    @Test func aRowThatThePageCutIsOneAgain() throws {
        let file = samples.url("wide.pdf"), context = CGContext(file as CFURL, mediaBox: nil, nil)!
        for page in 0..<4 {
            var box = page == 0 ? CGRect(x: 0, y: 0, width: 595, height: 842) : CGRect(x: 0, y: 0, width: 842, height: 595)
            context.beginPage(mediaBox: &box)
            if page == 0 { Samples.write("Ban hành kèm theo Thông tư này danh mục hàng hóa.", 72, 700, in: context) }
            if page > 1 { Samples.write("\(page)", 420, 565, in: context) }
            let rows = [[], [["STT", "Mô tả hàng hóa"], ["1", "Được thiết kế để hoạt động ở mức gia tốc nhỏ hơn"]], [["", "hoặc bằng 15 g và có một trong các thông số sau."], ["2", "Con quay hồi chuyển."]], [["3", "Máy theo dõi sao."]]][page]
            if !rows.isEmpty { Samples.table(rows, widths: [60, 330], height: 200, at: CGPoint(x: 90, y: 530), in: context) }
            context.endPage()
        }
        context.closePDF()
        let word = try convert(file), body = try Samples.part("word/document.xml", of: word), header = try Samples.part("word/header1.xml", of: word)
        #expect(body.contains("hoạt động ở mức gia tốc nhỏ hơn hoặc bằng 15 g và có một"))
        #expect(body.components(separatedBy: "<w:tr>").count == 5 && !body.contains("<w:cantSplit/>"))
        #expect(header.contains(" PAGE ") && body.components(separatedBy: "<w:titlePg/>").count == 3)
        // Measured on the pages that have it, not from the top of a taller one.
        for distance in body.matches(of: /w:header="(\d+)"/) { #expect(Int(distance.1)! < 800) }
    }

    @Test(.timeLimit(.minutes(1))) func aPageWithoutASizeEndsToo() throws {
        let file = samples.raw("empty.pdf", ["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R 6 0 R]/Count 2>>", "<</Type/Page/Parent 2 0 R/MediaBox[0 0 0 0]/Contents 4 0 R/Resources<</Font<</F 5 0 R>>>>>>",
                                             Samples.stream("", "BT /F 12 Tf 72 700 Td (Hello there) Tj ET"), "<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>", "<</Type/Page/Parent 2 0 R/MediaBox[0 0 595 842]/Contents 4 0 R/Resources<</Font<</F 5 0 R>>>>>>"])
        #expect(try Samples.part("word/document.xml", of: convert(file)).contains("Hello there"))
    }

    /// The text begins higher than any margin, below a header on other pages.
    @Test func wordsAtTheEdgeOfThePaperAreNoTrouble() throws {
        let words = (1...4).map { Samples.stream("", "BT /F 12 Tf 72 \($0 == 1 ? 830 : 826) Td (\($0 == 1 ? "Beginning" : "A header over all")) Tj 0 -14 Td (Words of page \($0)) Tj ET") }
        let file = samples.raw("edge.pdf", ["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R 4 0 R 5 0 R 6 0 R]/Count 4/MediaBox[0 0 595 842]/Resources<</Font<</F 11 0 R>>>>>>"]
            + (0..<4).map { "<</Type/Page/Parent 2 0 R/Contents \(7 + $0) 0 R>>" } + words + ["<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>"])
        #expect(try Samples.part("word/document.xml", of: convert(file)).contains("Words of page 1"))
    }

    /// Letters below each other are no line of a table, the sides of cells are.
    @Test func aShortStrokeAloneIsNoLine() throws {
        let file = samples.page("strokes.pdf", isScan: true) { context in
            context.setLineWidth(1)
            context.strokeLineSegments(between: [CGPoint(x: 500, y: 700), CGPoint(x: 500, y: 718)])
            Samples.table([["1", "2"], ["3", "4"]], widths: [100, 100], at: CGPoint(x: 72, y: 500), in: context)
        }
        let page = CGPDFDocument(file as CFURL)!.page(at: 1)!, picture = try #require(ScanPicture(page, size: CGSize(width: 595, height: 842), transform: .identity))
        let uprights = picture.rules.filter { abs($0.start.x - $0.end.x) < 1 }.map { Int($0.start.x.rounded()) }
        #expect(uprights.count == 3 && !uprights.contains { $0 > 400 }, "\(uprights)")
    }

    @Test func signsWithAMeaningInXMLAreKept() throws {
        let file = samples.page("signs.pdf") { Samples.write("A < B & C > D \"quoted\" & 'so'", 72, 700, in: $0) }
        let text = try NSAttributedString(url: convert(file), options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil).string
        #expect(text.contains("A < B & C > D \"quoted\" & 'so'"), "\(text)")
    }

    @Test func aPictureStays() throws {
        let picture = Samples.picture(resolution: 100, colour: true, title: "x")
        let file = samples.page("picture.pdf") { context in
            Samples.write("Hình ảnh hiện trường công trình", 72, 760, in: context)
            context.draw(picture, in: CGRect(x: 72, y: 400, width: 200, height: 280))
        }
        let word = try convert(file)
        #expect(try Samples.part("word/document.xml", of: word).contains("<w:drawing"))
        #expect(try Samples.part("word/_rels/document.xml.rels", of: word).contains("media/"))
    }

    /// Without a language to read it in.
    @Test func aScanThatIsNotReadIsAPicture() throws {
        #expect(try Samples.part("word/document.xml", of: convert(samples.scan("s.pdf"))).contains("<w:drawing"))
    }

    /// What people put on a page is on that of the Word file too, but not
    /// notes that open on a click.
    @Test func notesAreSeenWhereTheyWere() throws {
        func look(_ words: String) -> String { Samples.stream("/Type/XObject/Subtype/Form/BBox[0 0 100 40]/Resources<</Font<</F 5 0 R>>>>", words) }
        let file = samples.raw("notes.pdf", ["<</Type/Catalog/Pages 2 0 R/AcroForm<</Fields[11 0 R 14 0 R]/DR<</Font<</F 5 0 R>>>>>>>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 595 842]>>",
            "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Resources<</Font<</F 5 0 R>>>>/Annots[6 0 R 7 0 R 9 0 R 11 0 R 13 0 R 14 0 R]>>",
            Samples.stream("", "BT /F 12 Tf 72 700 Td (Plain words and marked words here) Tj ET"), "<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>",
            "<</Type/Annot/Subtype/Highlight/Rect[70 695 135 712]/QuadPoints[70 712 135 712 70 695 135 695]/C[1 1 0]>>",
            "<</Type/Annot/Subtype/Stamp/Rect[300 500 400 540]/AP<</N 8 0 R>>>>", look("1 0 0 rg 0 0 100 40 re f"),
            "<</Type/Annot/Subtype/FreeText/Rect[72 600 172 640]/AP<</N 10 0 R>>>>", look("BT /F 12 Tf 2 20 Td (Written over) Tj ET"),
            "<</Type/Annot/Subtype/Widget/FT/Tx/T(a)/V(Filled in)/Rect[72 400 172 440]/AP<</N 12 0 R>>>>", look("BT /F 12 Tf 2 20 Td (Filled in) Tj ET"),
            "<</Type/Annot/Subtype/Text/Rect[500 780 520 800]/Contents(A remark)/AP<</N 8 0 R>>>>",
            "<</Type/Annot/Subtype/Stamp/F 2/Rect[300 300 400 340]/AP<</N 8 0 R>>>>"])
        let words = try Samples.part("word/document.xml", of: convert(file))
        #expect(words.contains("Written over") && words.contains("Filled in") && !words.contains("A remark"))
        #expect(words.matches(of: /<w:shd w:val="clear" w:color="auto" w:fill="FFFF00"\/><\/w:rPr><w:t xml:space="preserve">([^<]*)/).map(\.1) == ["Plain words"], "\(words)")
        // The stamp alone, 300 points from the left and 302 from the top.
        let places = words.matches(of: /relativeFrom="page"><wp:posOffset>(\d+)/).map { Int($0.1)! / 12700 }
        #expect(places == [300, 302], "\(places)")
    }

    /// Lines end where they did, also in another program.
    @Test func linesBreakWhereTheyDid() throws {
        let words = try Samples.part("word/document.xml", of: convert(paper(isScan: false))), body = try #require(words.firstMatch(of: /<w:p><w:pPr>((?:(?!<\/w:pPr>).)*)<\/w:pPr>(?:(?!<\/w:p>).)*Bên A giao/)).1
        #expect(body.contains(/w:line="320" w:lineRule="(atLeast|exact)"/), "\(body)")
        #expect(body.contains("w:right=") || words.contains("<w:spacing w:val="), "\(body)")
    }

    /// One table however many pages it goes over, with its head said once.
    @Test func aTableOverThreePagesIsOne() throws {
        let words = try Samples.part("word/document.xml", of: convert(samples.longTable("long.pdf")))
        #expect(words.components(separatedBy: "<w:tbl>").count == 2 && words.components(separatedBy: "Số tiền").count == 2 && words.contains("<w:tblHeader/>"))
    }

    /// A sheet that was scanned with nothing on it keeps its page.
    @Test func aPageThatIsAPictureStaysAPage() throws {
        let words = try Samples.part("word/document.xml", of: convert(samples.scan("s.pdf", pages: 3)))
        #expect(words.components(separatedBy: "<w:pageBreakBefore/>").count == 3 && words.components(separatedBy: "<wp:anchor").count == 4)
    }
}
