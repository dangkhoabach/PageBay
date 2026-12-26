import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import PageBayCore

struct FormTests {
    private let samples = Samples()

    /// One page with a field of each kind. The page is turned, as many forms
    /// that were scanned are.
    private func form(rotation: Int = 0) -> URL {
        func widget(_ more: String, _ rect: String) -> String { "<</Type/Annot/Subtype/Widget/P 3 0 R/F 4/Rect[\(rect)]\(more)>>" }
        let looks = { (on: String) in "/AP<</N<</\(on) 14 0 R/Off 15 0 R>>>>/AS/Off" }
        return samples.raw("form.pdf", [
            "<</Type/Catalog/Pages 2 0 R/AcroForm<</Fields[4 0 R 5 0 R 6 0 R 7 0 R 10 0 R 11 0 R 12 0 R]/CO[12 0 R]/DA(/F 12 Tf 0 g)/DR<</Font<</F 13 0 R>>>>>>>>",
            "<</Type/Pages/Kids[3 0 R]/Count 1>>",
            "<</Type/Page/Parent 2 0 R/MediaBox[0 0 400 600]/Rotate \(rotation)/Annots[4 0 R 5 0 R 6 0 R 8 0 R 9 0 R 10 0 R 11 0 R 12 0 R]>>",
            widget("/FT/Tx/T(name)/TU(Your name)/Ff 2", "50 500 350 520"),
            widget("/FT/Tx/T(code)/MaxLen 6/Ff 16777216", "50 450 200 470"),
            widget("/FT/Btn/T(agree)\(looks("Yes"))", "50 400 65 415"),
            "<</FT/Btn/Ff 32768/T(sex)/Kids[8 0 R 9 0 R]>>",
            widget("/Parent 7 0 R\(looks("m"))", "50 350 65 365"),
            widget("/Parent 7 0 R\(looks("f"))", "100 350 115 365"),
            widget("/FT/Ch/Ff 131072/T(city)/Opt[[(hn)(Ha Noi)][(dn)(Da Nang)]]", "50 300 200 320"),
            widget("/FT/Tx/T(locked)/Ff 1/V(fixed)", "50 250 200 270"),
            widget("/FT/Tx/T(sum)", "50 200 200 220"),
            "<</Type/Font/Subtype/Type1/BaseFont/Times-Roman>>",
            Samples.stream("/Type/XObject/Subtype/Form/BBox[0 0 15 15]", "0 0 15 15 re f"),
            Samples.stream("/Type/XObject/Subtype/Form/BBox[0 0 15 15]", ""),
        ])
    }

    private func read(_ path: String) throws -> Form {
        try #require(try samples.runner().run(Job(sources: [Source(path: path)], action: .form)).form)
    }

    private func fill(_ file: URL, _ values: [String: [String]]) throws -> String {
        let fields = try read(file.path).fields, byName = Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.id) })
        return try samples.runner().run(Job(sources: [Source(path: file.path)], action: .fill(Dictionary(uniqueKeysWithValues: values.map { (byName[$0.key]!, $0.value) })))).files[0]
    }

    @Test func everyFieldIsFound() throws {
        let form = try read(form().path), byName = Dictionary(uniqueKeysWithValues: form.fields.map { ($0.name, $0) })
        #expect(form.fields.map(\.name) == ["name", "code", "agree", "sex", "city", "locked", "sum"])
        #expect(form.hasCalculations && !form.isForeign)
        #expect(byName["name"]?.hint == "Your name" && byName["name"]?.isRequired == true)
        #expect(byName["code"]?.kind == .text(isMultiline: false, isPassword: false, cells: 6))
        #expect(byName["agree"]?.kind == .check && byName["agree"]?.values == [])
        #expect(byName["sex"]?.kind == .radio && byName["sex"]?.places.map(\.value) == ["m", "f"])
        #expect(byName["city"]?.options.map(\.title) == ["Ha Noi", "Da Nang"])
        #expect(byName["locked"]?.isLocked == true && byName["locked"]?.values == ["fixed"])
        let box = try #require(byName["name"]?.places.first?.box)
        #expect(abs(box.minX - 0.125) < 0.001 && abs(box.maxY - 520.0 / 600) < 0.001)
    }

    /// macOS writes boxes without a list of them.
    @Test func aFormWithoutItsListGetsOne() throws {
        let document = PDFDocument(), file = samples.folder.appendingPathComponent("bare.pdf")
        document.insert(PDFPage(), at: 0)
        for (index, name) in ["one", "two"].enumerated() {
            let widget = PDFAnnotation(bounds: CGRect(x: 30, y: 300 - index * 40, width: 200, height: 20), forType: .widget, withProperties: nil)
            (widget.widgetFieldType, widget.fieldName) = (.text, name)
            document.page(at: 0)!.addAnnotation(widget)
        }
        document.write(to: file)
        #expect(try read(file.path).fields.map(\.name) == ["one", "two"])
        let filled = try fill(file, ["two": ["Hải Phòng"]])
        // The catalog lives only as long as its document.
        let written = try #require(CGPDFDocument(URL(fileURLWithPath: filled) as CFURL))
        var facts: CGPDFDictionaryRef?, list: CGPDFArrayRef?
        #expect(CGPDFDictionaryGetDictionary(try #require(written.catalog), "AcroForm", &facts) && CGPDFDictionaryGetArray(facts!, "Fields", &list) && CGPDFArrayGetCount(list!) == 2)
        #expect(try read(filled).fields.map(\.values) == [[], ["Hải Phòng"]])
    }

    @Test(arguments: [0, 90, 180, 270]) func whatIsFilledInIsInTheFileAndInSight(rotation: Int) throws {
        let file = form(rotation: rotation)
        let result = try fill(file, ["name": ["Nguyễn Thị Hường"], "code": ["012345"], "agree": ["Yes"], "sex": ["f"], "city": ["dn"]])
        let form = try read(result), byName = Dictionary(uniqueKeysWithValues: form.fields.map { ($0.name, $0) })
        #expect(byName["name"]?.values == ["Nguyễn Thị Hường"] && byName["code"]?.values == ["012345"] && byName["agree"]?.values == ["Yes"])
        #expect(byName["sex"]?.values == ["f"] && byName["city"]?.values == ["dn"] && byName["sum"]?.values == [])
        // Other programs read the same, and see it without drawing it anew.
        let document = try #require(PDFDocument(url: URL(fileURLWithPath: result))), widgets = document.page(at: 0)!.annotations
        #expect(widgets.first { $0.fieldName == "name" }?.widgetStringValue == "Nguyễn Thị Hường")
        #expect(widgets.first { $0.fieldName == "agree" }?.buttonWidgetState == .onState)
        let before = Drawn(file.path), after = Drawn(result)
        for name in ["name", "code", "agree", "city"] {
            let box = try #require(byName[name]?.places.first?.box).insetBy(dx: 0.002, dy: 0.002)
            #expect(after.ink(box) > before.ink(box) + 0.01, "\(name)")
        }
        let sex = try #require(byName["sex"]?.places.map { after.ink($0.box) })
        #expect(sex[0] == 0 && sex[1] > 0.5)
    }

    @Test func anEmptyValueClearsTheField() throws {
        let filled = URL(fileURLWithPath: try fill(form(), ["name": ["An"], "agree": ["Yes"], "sex": ["m"]]))
        let result = try fill(filled, ["name": [], "agree": [], "sex": []]), form = try read(result)
        #expect(form.fields.filter { !["locked"].contains($0.name) }.allSatisfy { $0.values.isEmpty })
        let box = try #require(form.fields.first?.places.first?.box).insetBy(dx: 0.002, dy: 0.002)
        #expect(Drawn(result).ink(box) == 0)
    }

    @Test func aFilledFormCanBeMadeFinal() throws {
        let filled = try fill(form(), ["name": ["Lê Văn An"]]), box = try #require(try read(filled).fields.first?.places.first?.box)
        let final = try samples.runner().run(Job(sources: [Source(path: filled)], action: .clean(information: false, flatten: true))).files[0]
        #expect(try read(final).fields.isEmpty)
        #expect(PDFDocument(url: URL(fileURLWithPath: final))?.page(at: 0)?.annotations.isEmpty == true)
        #expect(Drawn(final).ink(box) > 0.01)
    }

    @Test func textThatIsTooLongEndsWhereTheFieldDoes() throws {
        #expect(try read(try fill(form(), ["code": ["0123456789"]])).fields.first { $0.name == "code" }?.values == ["012345"])
    }

    @Test func aFieldOfAnotherFileIsRefused() throws {
        let file = form()
        #expect(throws: Failure(.nothingSelected)) { try samples.runner().run(Job(sources: [Source(path: file.path)], action: .fill(["999 0 R": ["x"]]))) }
        #expect(try read(samples.text("t.pdf", pages: 1).path) == Form())
    }

    // MARK: - Sums

    /// Boxes with what they do by themselves; all but the first few are worked
    /// out, in this order.
    private func sums(_ boxes: [(name: String, value: String, calculation: String?, format: String?)]) -> URL {
        func script(_ key: String, _ text: String?) -> String { text.map { "/\(key)<</S/JavaScript/JS<\(Data($0.utf8).map { String(format: "%02x", $0) }.joined())>>>" } ?? "" }
        let numbers = boxes.indices.map { "\($0 + 4) 0 R" }, worked = boxes.indices.filter { boxes[$0].calculation != nil }.map { numbers[$0] }
        return samples.raw("sums.pdf", [
            "<</Type/Catalog/Pages 2 0 R/AcroForm<</Fields[\(numbers.joined(separator: " "))]/CO[\(worked.joined(separator: " "))]/DA(/Helv 12 Tf 0 g)>>>>",
            "<</Type/Pages/Kids[3 0 R]/Count 1>>",
            "<</Type/Page/Parent 2 0 R/MediaBox[0 0 400 600]/Annots[\(numbers.joined(separator: " "))]>>",
        ] + boxes.enumerated().map { "<</Type/Annot/Subtype/Widget/FT/Tx/F 4/P 3 0 R/T(\($1.name))/V(\($1.value))/Rect[50 \(560 - $0 * 30) 250 \(580 - $0 * 30)]/AA<<\(script("C", $1.calculation))\(script("F", $1.format))>>>>" })
    }

    @Test func sumsAreWorkedOut() throws {
        let file = sums([("price", "", nil, #"AFNumber_Format(0, 2, 0, 0, " \u20ab", false);"#), ("count", "", nil, nil), ("row.a", "", nil, nil), ("row.b", "", nil, nil),
                         ("total", "", #"AFSimple_Calculate("PRD", new Array ("price", "count"));"#, #"AFNumber_Format(0, 2, 0, 0, " \u20ab", false);"#),
                         ("rows", "", #"AFSimple_Calculate("SUM", "row")"#, nil), ("mean", "", #"AFSimple_Calculate('AVG', ['row.a', 'row.b']);"#, nil),
                         ("tax", "", #"/** BVCALC total * (count + 1) / 10 - row\.a EVCALC **/ event.value = AFMakeNumber(getField("total").value);"#, nil)])
        let form = try read(file.path), id = Dictionary(uniqueKeysWithValues: form.fields.map { ($0.name, $0.id) })
        #expect(!form.hasCalculations && form.fields.map(\.isCalculated) == [false, false, false, false, true, true, true, true])
        let worked = form.worked([id["price"]!: ["1.250.000"], id["count"]!: ["3"], id["row.a"]!: ["2,5"]])
        #expect(worked == [id["total"]!: ["3750000"], id["rows"]!: ["2.5"], id["mean"]!: ["1.25"], id["tax"]!: ["1499997.5"]])
        #expect(form.worked([:]).values.allSatisfy { $0 == [] })
        // In the file as well, and shown as the form wants it.
        let result = try fill(file, ["price": ["1.250.000"], "count": ["3"]]), filled = try read(result)
        let total = try #require(filled.fields.first { $0.name == "total" })
        #expect(total.values == ["3750000"] && total.text(for: total.values) == "3.750.000 ₫" && filled.fields.first { $0.name == "rows" }?.values == [])
        #expect(Drawn(result).ink(total.places[0].box) > 0.01)
        let cleared = filled.worked(Dictionary(uniqueKeysWithValues: filled.fields.prefix(2).map { ($0.id, []) }))
        #expect(cleared[total.id] == [])
    }

    @Test(arguments: [
        #"event.value = parseInt(getField("a").value) * 2;"#, #"AFSimple_Calculate("SUM", new Array("a")); app.alert(1);"#, #"AFSimple_Calculate("SUM", new Array("missing"));"#, #"AFSimple_Calculate("SUM", names());"#,
        #"/** BVCALC a + EVCALC **/ event.value = 1;"#, #"/** BVCALC a EVCALC **/ event.value = 1; app.alert(1);"#,
    ]) func otherScriptsAreLeftAlone(script: String) throws {
        let form = try read(sums([("a", "1", nil, nil), ("b", "7", script, nil)]).path)
        #expect(form.hasCalculations && form.worked([form.fields[0].id: ["5"]]).isEmpty && !form.fields[1].isCalculated)
    }

    @Test func dividingByNothingLeavesTheFieldEmpty() throws {
        let form = try read(sums([("a", "1", nil, nil), ("b", "", nil, nil), ("c", "", "event.value = AFMakeNumber(getField(\"a\").value)/AFMakeNumber(getField(\"b\").value)", nil)]).path)
        #expect(form.worked([form.fields[0].id: ["5"]]) == [form.fields[2].id: []] && form.worked([form.fields[1].id: ["4"]]) == [form.fields[2].id: ["0.25"]])
    }

    @Test(arguments: [
        ("AFNumber_Format(2, 0, 0, 0, \"$\", true)", "-1234.5", "-$1,234.50"), ("AFNumber_Format(2, 0, 2, 0, \"\", true)", "-1234.5", "(1,234.50)"), ("AFNumber_Format(1, 3, 0, 0, \"\", true)", "1234,25", "1234,3"),
        ("AFNumber_Format(2, 4, 0, 0, \"\", true)", "1234567", "1'234'567.00"), ("AFNumber_Format(2, 0, 0, 0, \"\", true)", "1.005", "1.01"), ("AFNumber_Format(2, 0, 0, 0, \"\", true)", "abc", "abc"),
        ("AFPercent_Format(1, 2)", "0.256", "25,6%"), ("AFDate_FormatEx(\"dd/mm/yyyy\")", "5-3-90", "05/03/1990"), ("AFDate_FormatEx(\"d mmmm yyyy\")", "2026-12-31", "31 December 2026"), ("AFDate_FormatEx(\"dd/mm/yyyy\")", "31/2/2026", "31/2/2026"),
        ("AFDate_FormatEx(\"dd/mm/yyyy\")", "năm 1990", "năm 1990"), ("AFDate_Format(2)", "3/5/2026", "03/05/26"), ("AFSpecial_Format(2)", "0123456789", "(012) 345-6789"), ("AFSpecial_Format(3)", "123456789", "123-45-6789"), ("custom()", "5", "5"),
    ]) func valuesAreShownAsTheFormWants(format: String, value: String, shown: String) throws {
        let field = try read(sums([("a", "", nil, format)]).path).fields[0]
        #expect(field.text(for: [value]) == shown)
    }
}
