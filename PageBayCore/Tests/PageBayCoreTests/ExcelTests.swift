import CoreGraphics
import Foundation
import Testing
@testable import PageBayCore

struct ExcelTests {
    private let samples = Samples()

    private func convert(_ file: URL) throws -> URL {
        URL(fileURLWithPath: try #require(try samples.runner().run(Job(sources: [Source(path: file.path)], action: .excel(languages: [], fixTones: false))).files.first))
    }

    /// What each cell says, by its name. Every part has to be good XML.
    private func cells(_ file: URL, sheet: Int = 1) throws -> [String: String] {
        for part in ["xl/workbook.xml", "xl/styles.xml", "[[]Content_Types].xml", "_rels/.rels", "xl/_rels/workbook.xml.rels"] { _ = try XMLDocument(xmlString: Samples.part(part, of: file)) }
        let page = try XMLDocument(xmlString: Samples.part("xl/worksheets/sheet\(sheet).xml", of: file))
        return try page.nodes(forXPath: "//*[local-name()='c']").reduce(into: [:]) { cells, node in
            guard let name = (node as? XMLElement)?.attribute(forName: "r")?.stringValue, let words = node.stringValue, !words.isEmpty else { return }
            cells[name] = words
        }
    }

    @Test func aTableOverThreePagesIsOneSheet() throws {
        let file = try convert(samples.longTable("long.pdf")), cells = try cells(file)
        #expect(try Samples.part("xl/workbook.xml", of: file).components(separatedBy: "<sheet ").count == 2)
        #expect(cells["A1"] == "STT" && cells["C1"] == "Số tiền" && cells["A85"] == "84" && cells["A86"] == nil)
        // An amount is one, and a code keeps its noughts.
        #expect(cells["C2"] == "1250000.5" && cells["B2"] == "001" && cells["C85"] == "84250000.5", "\(cells["C2"] ?? "") \(cells["B2"] ?? "")")
        #expect(try Samples.part("xl/styles.xml", of: file).contains("formatCode=\"#,##0.00\""))
    }

    @Test func joinedCellsStayJoinedAndWordsAreNoFormula() throws {
        let file = try convert(samples.page("joined.pdf") { context in
            Samples.write("Bảng 1: Kết quả / quý 1", 72, 760, in: context)
            context.setLineWidth(0.7)
            for y in [740.0, 716, 692] { context.strokeLineSegments(between: [CGPoint(x: 72, y: y), CGPoint(x: 372, y: y)]) }
            for x in [72.0, 372] { context.strokeLineSegments(between: [CGPoint(x: x, y: 740), CGPoint(x: x, y: 692)]) }
            context.strokeLineSegments(between: [CGPoint(x: 222, y: 716), CGPoint(x: 222, y: 692)])
            Samples.write("Cả năm <A & B>", 80, 724, in: context)
            Samples.write("=1+1", 80, 700, in: context)
            Samples.write("-5", 230, 700, in: context)
        }), cells = try cells(file), page = try Samples.part("xl/worksheets/sheet1.xml", of: file)
        #expect(cells["A1"] == "Cả năm <A & B>" && cells["A2"] == "=1+1" && cells["B2"] == "-5", "\(cells)")
        #expect(page.contains("<mergeCell ref=\"A1:B1\"/>") && !page.contains("<f>"))
        #expect(try Samples.part("xl/workbook.xml", of: file).contains("name=\"Bảng 1 Kết quả quý 1\""))
    }

    @Test func aSheetIsCalledLikeTheHeadingOverIt() throws {
        let file = try convert(samples.page("heads.pdf") { context in
            Samples.write("2. Tiêm phòng cho trâu, bò, ngựa và các loài khác", 72, 760, "TimesNewRomanPS-BoldMT", in: context)
            Samples.write("Đơn vị tính: đồng", 72, 744, "TimesNewRomanPS-ItalicMT", in: context)
            Samples.table([["STT", "Tên", "Số"], ["1", "Xi lanh", "20"], ["2", "Kim tiêm", "30"]], widths: [50, 150, 200], at: CGPoint(x: 72, y: 730), in: context)
        })
        #expect(try Samples.part("xl/workbook.xml", of: file).contains("name=\"2. Tiêm phòng cho trâu, bò,\""))
    }

    /// Nothing is drawn around the cells.
    @Test func columnsWithoutLinesAreATable() throws {
        let rows = [["Item", "Count", "Price"], ["Paper", "12", "1,250.50"], ["Ink", "3", "310.25"], ["Glue", "40", "2,000.00"]]
        let cells = try cells(convert(samples.page("plain.pdf") { context in
            for (row, words) in rows.enumerated() { for (column, word) in words.enumerated() { Samples.write(word, [72, 250, 400][column], 700 - Double(row) * 20, in: context) } }
        }))
        #expect(cells["A2"] == "Paper" && cells["B2"] == "12" && cells["C2"] == "1250.5" && cells["C4"] == "2000", "\(cells)")
    }

    @Test func aPageWithoutATableGivesItsLines() throws {
        let cells = try cells(convert(samples.text("a.pdf", pages: 1)))
        #expect(cells["A1"]?.contains("Alpha page 1") == true)
        #expect(try samples.runner().run(Job(sources: [Source(path: samples.scan("s.pdf").path)], action: .excel(languages: [], fixTones: false))).files.isEmpty)
    }

    @Test func numbersAreReadTheWayTheDocumentWritesThem() {
        let comma = SheetNumbers(["1.234.567,89", "12,5"], isVietnamese: false), point = SheetNumbers(["1,234,567.89", "0.5"], isVietnamese: true)
        #expect(comma.read("1.234") == .init(value: 1234, format: "#,##0") && point.read("1.234") == .init(value: 1.234, format: "0.000"))
        #expect(comma.read("1.234.567,89") == .init(value: 1_234_567.89, format: "#,##0.00") && point.read("1,234,567.89")?.value == 1_234_567.89)
        #expect(comma.read("12,5%")?.value == 0.125 && comma.read("12,5%")?.format == "0.0%")
        #expect(comma.read("(1.500)") == .init(value: -1500, format: "#,##0_);(#,##0)") && comma.read("−7")?.value == -7 && comma.read("1.500 đ") == .init(value: 1500, format: "#,##0\" đ\""))
        #expect(comma.read("0") == .init(value: 0) && comma.read("15") == .init(value: 15) && comma.read("(500)", takesBrackets: true)?.value == -500)
        for words in ["007", "0912 345 678", "079123456789", "123456789012", "(1)", "1.2.3", "12.34", "1.234,", "5 - 10", "+84 912", "IV", "", "-", "1/2", "12ab", "٣٤"] { #expect(comma.read(words) == nil, "\(words)") }
    }

    @Test func datesNeedAnOrder() {
        let day = SheetNumbers(["25/12/2026"], isVietnamese: false), month = SheetNumbers(["12/25/2026"], isVietnamese: false), none = SheetNumbers(["01/02/2026"], isVietnamese: false)
        #expect(day.read("01/02/2026") == .init(value: 46054, format: "dd/mm/yyyy") && month.read("01/02/2026") == .init(value: 46024, format: "mm/dd/yyyy") && none.read("01/02/2026") == nil)
        #expect(SheetNumbers([], isVietnamese: true).read("1-2-2026") == .init(value: 46054, format: "d\\-m\\-yyyy") && none.read("2026-02-01")?.value == 46054)
        #expect(day.read("31/02/2026") == nil && day.read("01/02/0026") == nil)
    }
}
