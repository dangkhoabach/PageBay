import AppKit
import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import PageBayCore

struct NoteTests {
    private let samples = Samples()

    private func run(_ path: String, _ action: Job.Action) throws -> Outcome { try samples.runner().run(Job(sources: [Source(path: path)], action: action)) }

    /// How a page looks to a program that knows nothing of PageBay.
    private func shot(_ path: String, _ page: Int = 1, notes: Bool = true) -> CGContext {
        let page = PDFDocument(url: URL(fileURLWithPath: path))!.page(at: page - 1)!, box = page.bounds(for: .mediaBox)
        page.displaysAnnotations = notes
        let context = CGContext(data: nil, width: Int(box.width), height: Int(box.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        page.draw(with: .mediaBox, to: context)
        return context
    }

    /// From the lower left.
    private func colour(_ context: CGContext, _ x: Int, _ y: Int) -> [Int] {
        let at = context.data!.assumingMemoryBound(to: UInt8.self) + (context.height - 1 - y) * context.bytesPerRow + x * 4
        return [Int(at[0]), Int(at[1]), Int(at[2])]
    }

    private var everyKind: [Note] {
        let box = CGRect(x: 100, y: 100, width: 80, height: 40)
        return [
            Note(page: 1, kind: .highlight([.init(CGRect(x: 72, y: 700, width: 100, height: 14))]), ink: [1, 0.9, 0.2], words: "Xem lại"),
            Note(page: 1, kind: .underline([.init(CGRect(x: 72, y: 600, width: 100, height: 14))]), ink: [0.8, 0.1, 0.1]),
            Note(page: 1, kind: .strike([.init(CGRect(x: 72, y: 560, width: 100, height: 14))]), ink: [0.8, 0.1, 0.1]),
            Note(page: 1, kind: .sticker, frame: CGRect(x: 300, y: 500, width: 20, height: 20), words: "Hỏi lại bên B\ntrước thứ Sáu"),
            Note(page: 1, kind: .text(font: "Arial", size: 14), frame: CGRect(x: 300, y: 300, width: 150, height: 40), ink: [0, 0, 0.8], words: "Đã kiểm tra"),
            Note(page: 1, kind: .ink([[CGPoint(x: 10, y: 10), CGPoint(x: 50, y: 60), CGPoint(x: 90, y: 20)]]), ink: [0, 0.5, 0], width: 3),
            Note(page: 1, kind: .box, frame: box, ink: [1, 0, 0], fill: [1, 0.8, 0.8], width: 4),
            Note(page: 1, kind: .oval, frame: box.offsetBy(dx: 0, dy: 100), ink: [1, 0, 0], width: 4),
            Note(page: 1, kind: .line(from: CGPoint(x: 200, y: 100), to: CGPoint(x: 260, y: 160), isArrow: true), ink: [0, 0, 1], width: 3),
            Note(page: 1, kind: .stamp(below: "26/12/2026"), frame: CGRect(x: 300, y: 100, width: 160, height: 47), ink: [0.75, 0.1, 0.1], words: "ĐÃ DUYỆT"),
            Note(page: 1, kind: .link(.web("https://example.com/a?b=1")), frame: CGRect(x: 10, y: 800, width: 50, height: 20)),
            Note(page: 1, kind: .link(.page(2, top: 500)), frame: CGRect(x: 70, y: 800, width: 50, height: 20)),
        ]
    }

    @Test func everyKindIsWrittenAndReadBackAsItWas() throws {
        let file = samples.text("a.pdf", pages: 2), result = try run(file.path, .annotate(Annotations(notes: everyKind))).files[0]
        let read = try #require(try run(result, .annotations).annotations).notes
        #expect(read.count == everyKind.count)
        for (old, new) in zip(everyKind, read) {
            #expect(new.kind == old.kind && new.words == old.words && new.page == 1 && !new.isNew, "\(old.kind)")
            #expect(abs(new.bounds.minX - old.bounds.minX) < 0.01 && abs(new.bounds.height - old.bounds.height) < 0.01)
            #expect(abs(new.date!.timeIntervalSinceNow) < 100 && new.author == nil)
        }
        // The words of the page are the same.
        #expect(pageText(result) == pageText(file.path))
        let types = PDFDocument(url: URL(fileURLWithPath: result))!.page(at: 0)!.annotations.map { $0.type ?? "" }
        #expect(types == ["Highlight", "Underline", "StrikeOut", "Text", "FreeText", "Ink", "Square", "Circle", "Line", "Stamp", "Link", "Link"])
    }

    @Test func otherProgramsSeeWhatWasDrawn() throws {
        let file = samples.text("a.pdf", pages: 2), result = try run(file.path, .annotate(Annotations(notes: everyKind))).files[0], shot = shot(result)
        #expect(colour(shot, 160, 712)[2] < 120, "yellow over the paper")
        #expect(colour(shot, 101, 120) == [255, 0, 0] || colour(shot, 102, 120)[1] < 60, "the edge of the box")
        #expect(colour(shot, 140, 120)[1] > 180 && colour(shot, 140, 120)[1] < 230, "its filling")
        #expect(colour(shot, 140, 220)[1] == 255, "the oval has none")
        // Whoever takes the notes off has the page of before.
        #expect(colour(self.shot(result, notes: false), 160, 712)[2] == 255)
    }

    @Test func aHighlightLeavesTheLettersBlack() throws {
        let file = samples.page("a.pdf") { $0.fill(CGRect(x: 100, y: 100, width: 50, height: 50)) }
        let result = try run(file.path, .annotate(Annotations(notes: [Note(page: 1, kind: .highlight([.init(CGRect(x: 90, y: 90, width: 100, height: 70))]), ink: [1, 0.9, 0.2])]))).files[0]
        #expect(colour(shot(result), 125, 125).allSatisfy { $0 < 10 })
    }

    @Test func notesChangeAndGo() throws {
        let file = samples.text("a.pdf", pages: 2), first = try run(file.path, .annotate(Annotations(notes: everyKind))).files[0]
        var read = try #require(try run(first, .annotations).annotations).notes
        read[6].move(by: CGVector(dx: 50, dy: 10))
        read[3].words = "Xong"
        let second = try run(first, .annotate(Annotations(notes: [read[6], read[3]], removed: [read[0].id, read[10].id]))).files[0]
        let last = try #require(try run(second, .annotations).annotations).notes
        #expect(last.count == everyKind.count - 2)
        #expect(last.first { $0.kind == .box }?.frame == CGRect(x: 150, y: 110, width: 80, height: 40))
        #expect(last.first { $0.kind == .sticker }?.words == "Xong")
        #expect(!last.contains { if case .highlight = $0.kind { true } else { false } })
        #expect(colour(shot(second), 160, 712)[2] == 255)
    }

    @Test func notesOfOtherProgramsAreUnderstood() throws {
        let document = PDFDocument(url: samples.text("a.pdf", pages: 1))!, page = document.page(at: 0)!
        let mark = PDFAnnotation(bounds: CGRect(x: 72, y: 700, width: 100, height: 14), forType: .highlight, withProperties: nil)
        mark.color = .green
        mark.contents = "Ghi chú của Preview"
        let circle = PDFAnnotation(bounds: CGRect(x: 100, y: 100, width: 60, height: 60), forType: .circle, withProperties: nil)
        let words = PDFAnnotation(bounds: CGRect(x: 100, y: 300, width: 160, height: 60), forType: .freeText, withProperties: nil)
        words.contents = "Chữ tự do"
        words.font = NSFont(name: "Helvetica", size: 15)
        words.fontColor = .red
        for item in [mark, circle, words] { page.addAnnotation(item) }
        let url = samples.url("other.pdf")
        document.write(to: url)
        let notes = try #require(try run(url.path, .annotations).annotations).notes
        #expect(notes.count == 3)
        #expect(notes[0].words == "Ghi chú của Preview" && notes[0].ink[1] > 0.9)
        guard case .highlight(let quads) = notes[0].kind else { return #expect(Bool(false)) }
        #expect(abs(quads[0].bounds.width - 100) < 1 && abs(quads[0].bounds.minY - 700) < 1)
        #expect(notes[1].kind == .oval)
        guard case .text(_, let size) = notes[2].kind else { return #expect(Bool(false)) }
        #expect(size == 15 && notes[2].words == "Chữ tự do" && notes[2].ink[0] > 0.8 && notes[2].ink[1] < 0.4)
    }

    @Test func answersAndWindowsGoWithTheirNote() throws {
        let file = samples.raw("a.pdf", [
            "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1>>",
            "<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 300]/Annots[4 0 R 5 0 R 6 0 R 7 0 R]>>",
            "<</Type/Annot/Subtype/Text/Rect[10 10 30 30]/Contents(One)/Popup 5 0 R/T(Lan)>>",
            "<</Type/Annot/Subtype/Popup/Rect[40 10 90 60]/Parent 4 0 R>>",
            "<</Type/Annot/Subtype/Text/Rect[10 10 30 30]/Contents(Answer)/IRT 4 0 R>>",
            "<</Type/Annot/Subtype/FileAttachment/Rect[100 10 120 30]/Contents(Other)>>",
        ])
        let notes = try #require(try run(file.path, .annotations).annotations).notes
        #expect(notes.map(\.id) == ["4 0 R", "6 0 R", "7 0 R"] && notes[0].author == "Lan" && notes[2].kind == .other("FileAttachment"))
        let result = try run(file.path, .annotate(Annotations(removed: ["4 0 R"]))).files[0]
        #expect(try #require(try run(result, .annotations).annotations).notes.map(\.words) == ["Other"])
    }

    @Test func turnedPagesGetUprightWords() throws {
        let file = samples.text("a.pdf", pages: 1), turned = try run(file.path, .assemble(pages: [PagePick(source: 0, page: 1, turn: 90)])).files[0]
        let note = Note(page: 1, kind: .stamp(below: ""), frame: CGRect(x: 100, y: 100, width: 40, height: 120), turn: 90, words: "MẬT")
        let result = try run(turned, .annotate(Annotations(notes: [note]))).files[0]
        #expect(try #require(try run(result, .annotations).annotations).notes[0].turn == 90)
        let flat = try run(result, .clean(information: false, flatten: true)).files[0]
        let page = try #require(CGPDFDocument(URL(fileURLWithPath: flat) as CFURL)?.page(at: 1)), letters = PageGlyphs(page).glyphs.filter { "MẬT".contains($0.text) && $0.size > 14 }
        #expect(letters.map(\.text).joined() == "MẬT" && letters.allSatisfy { abs($0.angle) < 1 })
    }

    @Test func theOutlineCanBeChanged() throws {
        let file = samples.raw("o.pdf", [
            "<</Type/Catalog/Pages 2 0 R/Outlines 5 0 R>>", "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2>>",
            "<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 800]>>", "<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 800]>>",
            "<</Type/Outlines/First 6 0 R/Last 7 0 R/Count 2>>",
            "<</Title(One)/Parent 5 0 R/Next 7 0 R/Dest[3 0 R/FitR 0 0 100 300]/C[1 0 0]>>",
            "<</Title(Site)/Parent 5 0 R/Prev 6 0 R/A<</S/URI/URI(https://example.com)>>>>",
        ])
        var outline = try #require(try run(file.path, .annotations).annotations?.outline)
        #expect(outline.map(\.title) == ["One", "Site"] && outline.map(\.page) == [1, nil] && outline[0].top == 300)
        outline[0].title = "Chương I"
        outline[0].kids.append(OutlineItem(title: "Điều 1", page: 2, top: 640))
        let result = try run(file.path, .annotate(Annotations(outline: outline))).files[0]
        let read = try #require(try run(result, .annotations).annotations?.outline)
        #expect(read[0].title == "Chương I" && read[0].top == 300 && read[0].kids.map(\.title) == ["Điều 1"] && read[0].kids[0].page == 2 && read[0].kids[0].top == 640)
        let plain = String(decoding: try samples.plain(result), as: UTF8.self)
        #expect(plain.contains("/FitR") && plain.contains("https://example.com") && plain.contains("/C ["))
        let none = try run(result, .annotate(Annotations(outline: []))).files[0]
        #expect(PDFDocument(url: URL(fileURLWithPath: none))?.outlineRoot == nil)
    }

    @Test func lawsAndContractsGetAnOutline() throws {
        let file = samples.page("law.pdf") { context in
            let bold = "TimesNewRomanPS-BoldMT"
            Samples.write("Chương I", 270, 780, bold, in: context)
            Samples.write("NHỮNG QUY ĐỊNH CHUNG", 215, 760, bold, in: context)
            Samples.write("Điều 1. Phạm vi điều chỉnh", 72, 730, bold, in: context)
            Samples.write("Nghị định này quy định về việc lập và nộp hồ sơ theo mẫu chung của cả nước.", 72, 710, in: context)
            Samples.write("Điều 2. Đối tượng áp dụng", 72, 680, bold, in: context)
            Samples.write("Điều 1 của Nghị định này cũng áp dụng cho các cơ quan khác khi có yêu cầu riêng.", 72, 650, in: context)
            Samples.write("Chương II", 270, 600, bold, in: context)
            Samples.write("TỔ CHỨC THỰC HIỆN", 230, 580, bold, in: context)
            Samples.write("Điều 3. Hiệu lực thi hành", 72, 550, bold, in: context)
        }
        let outline = try #require(try run(file.path, .headings).annotations?.outline)
        #expect(outline.map(\.title) == ["Chương I. NHỮNG QUY ĐỊNH CHUNG", "Chương II. TỔ CHỨC THỰC HIỆN"])
        #expect(outline.map { $0.kids.map(\.title) } == [["Điều 1. Phạm vi điều chỉnh", "Điều 2. Đối tượng áp dụng"], ["Điều 3. Hiệu lực thi hành"]])
        #expect(abs((outline[1].top ?? 0) - 614) < 5)
    }

    @Test func largerWordsAreTitlesWhereNothingIsNamed() throws {
        let file = samples.page("report.pdf") { context in
            Samples.write("Báo cáo thường niên", 72, 780, "ArialMT", 24, in: context)
            for (row, text) in Samples.sentences.enumerated() { Samples.write(text, 72, 740 - Double(row) * 18, in: context) }
            Samples.write("Kết quả kinh doanh", 72, 600, "ArialMT", 17, in: context)
            Samples.write(Samples.sentences[0], 72, 570, in: context)
        }
        let outline = try #require(try run(file.path, .headings).annotations?.outline)
        #expect(outline.map(\.title) == ["Báo cáo thường niên"] && outline[0].kids.map(\.title) == ["Kết quả kinh doanh"])
    }
}
