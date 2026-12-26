import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import PageBayCore

struct MakeFormTests {
    private let samples = Samples()

    private func run(_ path: String, _ action: Job.Action) throws -> Outcome { try samples.runner().run(Job(sources: [Source(path: path)], action: action)) }
    private func fields(_ path: String) throws -> [String: FormField] { Dictionary(uniqueKeysWithValues: try #require(try run(path, .form).form).fields.map { ($0.name, $0) }) }
    private func boxes(_ path: String) throws -> [FormBox] { try #require(try run(path, .boxes).boxes) }

    private func blank(rotation: Int = 0) -> String {
        samples.raw("blank.pdf", ["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2>>", "<</Type/Page/Parent 2 0 R/MediaBox[20 10 420 610]/Rotate \(rotation)>>", "<</Type/Page/Parent 2 0 R/MediaBox[0 0 400 600]>>"]).path
    }

    private static let all = [
        FormBox(page: 1, frame: CGRect(x: 0.1, y: 0.9, width: 0.5, height: 0.04), kind: .text, name: "Họ và tên", hint: "Viết chữ in hoa", isRequired: true, values: ["Nguyễn Thị Hường"], hasFrame: true),
        FormBox(page: 1, frame: CGRect(x: 0.1, y: 0.7, width: 0.5, height: 0.15), kind: .paragraph, name: "Địa chỉ", alignment: 1),
        FormBox(page: 1, frame: CGRect(x: 0.1, y: 0.62, width: 0.5, height: 0.04), kind: .cells(12), name: "Số định danh", values: ["001234567890"], hasFrame: true),
        FormBox(page: 1, frame: CGRect(x: 0.1, y: 0.55, width: 0.3, height: 0.04), kind: .date, name: "Ngày sinh"),
        FormBox(page: 1, frame: CGRect(x: 0.1, y: 0.48, width: 0.05, height: 0.04), kind: .check, name: "Đồng ý", values: ["Yes"], hasFrame: true),
        FormBox(page: 1, frame: CGRect(x: 0.1, y: 0.4, width: 0.05, height: 0.04), kind: .radio(value: "Nam"), name: "Giới tính", hasFrame: true),
        FormBox(page: 1, frame: CGRect(x: 0.3, y: 0.4, width: 0.05, height: 0.04), kind: .radio(value: "Nữ"), name: "Giới tính", values: ["Nữ"], hasFrame: true),
        FormBox(page: 1, frame: CGRect(x: 0.1, y: 0.32, width: 0.4, height: 0.04), kind: .choice(allowsOther: true), name: "Tỉnh", options: [.init(value: "hn", title: "Hà Nội"), .init(value: "Đà Nẵng", title: "Đà Nẵng")], values: ["hn"]),
        FormBox(page: 1, frame: CGRect(x: 0.1, y: 0.2, width: 0.4, height: 0.1), kind: .list(allowsSeveral: true), name: "Môn", isLocked: true, options: [.init(value: "Toán", title: "Toán"), .init(value: "Văn", title: "Văn")]),
        FormBox(page: 1, frame: CGRect(x: 0.5, y: 0.05, width: 0.4, height: 0.1), kind: .signature, name: "Chữ ký", hasFrame: true),
    ]

    @Test(arguments: [0, 90, 180, 270]) func everyKindIsWhatItWasMadeAs(rotation: Int) throws {
        let made = try run(blank(rotation: rotation), .setBoxes(Self.all)).files[0], found = try boxes(made)
        #expect(found.count == Self.all.count)
        for (wanted, own) in zip(Self.all, found) {
            #expect(own.name == wanted.name && own.kind == wanted.kind && own.values == wanted.values && own.options == wanted.options && own.page == 1, "\(wanted.name)")
            #expect(own.isRequired == wanted.isRequired && own.isLocked == wanted.isLocked && own.alignment == wanted.alignment && own.hasFrame == wanted.hasFrame && own.fontSize == 0, "\(wanted.name)")
            #expect(abs(own.frame.minX - wanted.frame.minX) < 0.001 && abs(own.frame.minY - wanted.frame.minY) < 0.001 && abs(own.frame.width - wanted.frame.width) < 0.001 && abs(own.frame.height - wanted.frame.height) < 0.001, "\(wanted.name)")
        }
        #expect(found[0].hint == "Viết chữ in hoa" && found[3].hint == "Ngày sinh (dd/mm/yyyy)" && found[2].maximum == 12)
        // It stands upright, as it was drawn for the screen.
        // The system draws text in boxes its own way; laid into the page, one
        // sees the look that is in the file.
        let flat = try run(made, .clean(information: false, flatten: true)).files[0], seen = Drawn(flat), size = rotation % 180 == 0 ? CGSize(width: 400, height: 600) : CGSize(width: 600, height: 400)
        for (index, isFull) in [(0, true), (1, false), (2, true), (4, true), (5, false), (6, true), (7, true)] {
            let frame = Self.all[index].frame.insetBy(dx: 0.004, dy: 0.004)
            #expect((seen.ink(frame) > (index == 5 ? 0.2 : 0.01)) == isFull, "\(Self.all[index].name)")
        }
        let picture = samples.page("screen.pdf", size: size) { context in
            for box in Self.all {
                context.saveGState()
                context.translateBy(x: box.frame.minX * size.width, y: box.frame.minY * size.height)
                FieldPainter.draw(box, on: size, in: context)
                context.restoreGState()
            }
        }
        #expect(difference(URL(fileURLWithPath: flat), picture) < 90)
        // Other programs see a form, and this one can fill it in.
        let widgets = try #require(PDFDocument(url: URL(fileURLWithPath: made))?.page(at: 0)).annotations
        #expect(widgets.count == 10 && widgets[0].fieldName == "Họ và tên" && widgets[0].widgetStringValue == "Nguyễn Thị Hường" && widgets[4].buttonWidgetState == .onState && widgets[9].widgetFieldType == .signature)
        let form = try fields(made), filled = try fields(try run(made, .fill([form["Giới tính"]!.id: ["Nam"], form["Địa chỉ"]!.id: ["Số 1, phố Huế"], form["Ngày sinh"]!.id: ["5/3/1990"]])).files[0])
        #expect(filled["Giới tính"]?.values == ["Nam"] && filled["Địa chỉ"]?.values == ["Số 1, phố Huế"] && filled["Ngày sinh"]?.values == ["5/3/1990"] && filled["Họ và tên"]?.values == ["Nguyễn Thị Hường"])
        #expect(filled["Ngày sinh"]?.text(for: ["5/3/1990"]) == "05/03/1990")
    }

    @Test func aBoxIsMovedRenamedAndTakenAway() throws {
        let made = try run(blank(), .setBoxes(Self.all)).files[0]
        var found = try boxes(made)
        found[0].frame.origin = CGPoint(x: 0.2, y: 0.1)
        found[0].name = "Tên. gọi"
        found[1].page = 2
        found[1].fontSize = 9
        found[2].kind = .text
        found[2].values = ["12"]
        found[6].name = "Phái"
        found[8].isLocked = false
        let changed = try run(made, .setBoxes([found[0], found[1], found[2], found[6], found[8]], removed: [found[4].id, found[9].id])).files[0]
        let after = try boxes(changed), byName = Dictionary(uniqueKeysWithValues: after.map { ($0.name, $0) })
        #expect(Set(after.map(\.name)) == ["Tên gọi", "Địa chỉ", "Số định danh", "Ngày sinh", "Giới tính", "Phái", "Tỉnh", "Môn"])
        #expect(abs(byName["Tên gọi"]!.frame.minX - 0.2) < 0.001 && byName["Tên gọi"]!.values == ["Nguyễn Thị Hường"] && byName["Tên gọi"]!.isRequired)
        #expect(byName["Địa chỉ"]!.page == 2 && byName["Địa chỉ"]!.fontSize == 9 && byName["Địa chỉ"]!.kind == .paragraph)
        #expect(byName["Số định danh"]!.kind == .text && byName["Số định danh"]!.values == ["12"] && byName["Số định danh"]!.maximum == 12)
        #expect(byName["Giới tính"]!.kind == .radio(value: "Nam") && byName["Giới tính"]!.values == [] && byName["Phái"]!.kind == .radio(value: "Nữ") && byName["Phái"]!.values == ["Nữ"])
        #expect(byName["Môn"]!.isLocked == false && byName["Ngày sinh"]!.kind == .date)
        // Nothing of what was taken away is left to see.
        #expect(Drawn(changed).ink(Self.all[4].frame) == 0 && Drawn(changed).ink(Self.all[0].frame) == 0 && Drawn(changed).ink(byName["Tên gọi"]!.frame) > 0.01)
        let none = try run(changed, .setBoxes([], removed: after.map(\.id))).files[0]
        #expect(try boxes(none).isEmpty)
        #expect(PDFDocument(url: URL(fileURLWithPath: none))!.page(at: 0)!.annotations.isEmpty)
    }

    /// Boxes below one another in the file, one with a script nobody here
    /// understands, and a button.
    @Test func whatIsNotUnderstoodStays() throws {
        let file = samples.raw("tree.pdf", [
            "<</Type/Catalog/Pages 2 0 R/AcroForm<</Fields[4 0 R 7 0 R]/DA(/F 11 Tf 1 0 0 rg)/DR<</Font<</F 8 0 R>>>>>>>>",
            "<</Type/Pages/Kids[3 0 R]/Count 1>>",
            "<</Type/Page/Parent 2 0 R/MediaBox[0 0 400 600]/Annots[5 0 R 6 0 R 7 0 R]>>",
            "<</T(person)/FT/Tx/Q 2/Kids[5 0 R 6 0 R]>>",
            "<</Type/Annot/Subtype/Widget/Parent 4 0 R/T(name)/V(An)/Rect[50 500 350 520]/Own(kept)>>",
            "<</Type/Annot/Subtype/Widget/Parent 4 0 R/T(place)/Rect[50 450 350 470]/AA<</K<</S/JavaScript/JS(custom\\(\\))>>>>>>",
            "<</Type/Annot/Subtype/Widget/FT/Btn/Ff 65536/T(send)/Rect[50 100 100 120]>>",
            "<</Type/Font/Subtype/Type1/BaseFont/Times-Bold>>",
        ]).path
        var found = try boxes(file)
        #expect(found.map(\.name) == ["person.name", "person.place"] && found[0].fontSize == 11 && found[0].alignment == 2)
        found[0].name = "Họ tên"
        found[1].name = "person.nơi ở"
        found[1].frame.size.width = 0.5
        let changed = try run(file, .setBoxes(found)).files[0], text = String(decoding: try samples.plain(changed), as: UTF8.self)
        let after = try boxes(changed)
        #expect(after.map(\.name) == ["Họ tên", "person.nơi ở"] && after[0].alignment == 2 && after[0].values == ["An"])
        #expect(text.contains("/Own (kept)") && text.contains("custom") && text.contains("(send)") && text.contains("/F 11 Tf 1 0 0 rg"))
        let first = try boxes(file)[0]
        #expect(try boxes(try run(file, .setBoxes([], removed: [first.id])).files[0]).map(\.name) == ["person.place"])
    }

    @Test func namesComeFromThePageAndDiffer() throws {
        let file = samples.page("label.pdf") { context in
            Samples.write("Họ và tên:", 60, 700, in: context)
            Samples.write("Đã kết hôn", 90, 650, in: context)
        }.path
        let boxes = [FormBox(page: 1, frame: CGRect(x: 0.25, y: 0.825, width: 0.4, height: 0.025), kind: .text), FormBox(page: 1, frame: CGRect(x: 0.11, y: 0.77, width: 0.02, height: 0.015), kind: .check),
                     FormBox(page: 1, frame: CGRect(x: 0.1, y: 0.3, width: 0.2, height: 0.02), kind: .text), FormBox(page: 1, frame: CGRect(x: 0.1, y: 0.2, width: 0.2, height: 0.02), kind: .text, name: "Họ và tên")]
        #expect(try self.boxes(try run(file, .setBoxes(boxes)).files[0]).map(\.name) == ["Họ và tên", "Đã kết hôn", "Field", "Họ và tên 2"])
    }

    @Test func aBoxThatIsNowhereIsRefused() throws {
        let file = blank(), box = FormBox(page: 3, frame: CGRect(x: 0, y: 0, width: 0.1, height: 0.1), kind: .text)
        #expect(throws: Failure(.badRange)) { try run(file, .setBoxes([box])) }
        #expect(throws: Failure(.nothingSelected)) { try run(file, .setBoxes([], removed: ["9 0 R"])) }
        #expect(throws: Failure(.nothingSelected)) { try run(file, .setBoxes([])) }
    }

    // MARK: - Finding places

    @Test func dotsLinesAndSquaresAreFound() throws {
        let file = samples.page("paper.pdf") { context in
            Samples.write("Họ và tên: ……………………………… Ngày sinh: ......./......./..........", 60, 760, in: context)
            Samples.write("Địa chỉ: ................................................................................................", 60, 735, in: context)
            Samples.write("...............................................................................................................", 60, 710, in: context)
            Samples.write("Điện thoại:", 60, 685, in: context)
            context.setLineWidth(0.6)
            context.strokeLineSegments(between: [CGPoint(x: 125, y: 683), CGPoint(x: 300, y: 683)])
            Samples.write("Giới tính:", 60, 655, in: context)
            for (x, word) in [(130.0, "Nam"), (200.0, "Nữ")] {
                context.stroke(CGRect(x: x, y: 653, width: 11, height: 11))
                Samples.write(word, x + 16, 655, in: context)
            }
            Samples.write("Số căn cước:", 60, 625, in: context)
            for cell in 0..<12 { context.stroke(CGRect(x: 140 + Double(cell) * 16, y: 620, width: 16, height: 18)) }
            Samples.table([["TT", "Họ tên", "Quan hệ"], ["1", "", ""], ["2", "", ""]], widths: [40, 220, 160], at: CGPoint(x: 60, y: 600), in: context)
            Samples.write("Hà Nội, ngày … tháng … năm 20…", 300, 480, in: context)
            Samples.write("(Ký, ghi rõ họ tên)", 330, 460, in: context)
        }.path
        let found = try #require(try run(file, .suggestBoxes()).boxes)
        #expect(found.map(\.name) == ["Họ và tên", "Ngày sinh", "Địa chỉ", "Địa chỉ 2", "Điện thoại", "Giới tính", "Giới tính", "Số căn cước", "Họ tên", "Quan hệ", "Họ tên 2", "Quan hệ 2", "Hà Nội, ngày", "tháng", "năm"])
        #expect(found[1].kind == .date && found[5].kind == .radio(value: "Nam") && found[6].kind == .radio(value: "Nữ") && found[7].kind == .cells(12))
        // What is written there stands on the line.
        #expect(found[0].frame.minY * 842 < 760 && found[0].frame.minY * 842 > 752 && found[0].frame.maxY * 842 > 768)
        let filled = try run(file, .setBoxes(found)).files[0]
        #expect(try boxes(filled).count == found.count)
        #expect(try run(filled, .suggestBoxes()).boxes == [])
    }

    @Test func aTextIsNotAForm() throws {
        let file = samples.page("text.pdf") { context in
            Samples.write("MỤC LỤC", 260, 780, "TimesNewRomanPS-BoldMT", in: context)
            for (index, title) in ["Mở đầu", "Nội dung", "Kết luận"].enumerated() { Samples.write("\(index + 1). \(title) ........................................................ \(index * 7 + 3)", 60, 750 - Double(index) * 20, in: context) }
            Samples.write("Các loại quả như cam, quýt, bưởi... được bày bán ở chợ (cả trứng, sữa, …).", 60, 670, in: context)
            Samples.write("CỘNG HÒA XÃ HỘI CHỦ NGHĨA VIỆT NAM", 160, 640, in: context)
            Samples.write("_______________", 235, 630, in: context)
            Samples.table([["TT", "Tên", "Số lượng", "Ghi chú"], ["1", "Bàn", "4", ""], ["2", "Ghế", "8", ""], ["3", "Tủ", "", "đã cũ"]], widths: [40, 160, 100, 120], at: CGPoint(x: 60, y: 600), in: context)
        }.path
        #expect(try run(file, .suggestBoxes()).boxes == [])
    }
}
