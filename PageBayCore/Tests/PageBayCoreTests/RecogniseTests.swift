import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import PageBayCore

/// Serialized: two first recognitions at once upset the system's model store.
/// On the main thread, as in the helper, here and wherever a test recognises
/// text: the system does part of that work on Swift's own threads and waits for
/// it. A Mac with few cores has few of them, and tests that wait there take all.
@Suite(.serialized) @MainActor struct RecogniseTests {
    let samples = Samples()

    private func recognise(_ file: URL, password: String? = nil) throws -> Outcome {
        try samples.runner().run(Job(sources: [Source(path: file.path, password: password)], action: .recognise(languages: ["vi-VT", "en-US"], fixTones: true)))
    }

    @Test func vietnameseTextIsFoundAfterRecognition() throws {
        let file = samples.scan("s.pdf", pages: 2)
        let outcome = try recognise(file), text = pageText(outcome.files[0], 2)
        #expect(outcome.recognition == RecognitionResult(recognised: 2, alreadyText: 0, empty: 0))
        for phrase in ["Trang số 2", "độc lập, tự do, hạnh phúc", "nghiệm thu khối lượng", "thống nhất các điều khoản", "original document"] {
            #expect(text.contains(phrase), "\(phrase) is not in: \(text)")
        }
        #expect(text == text.precomposedStringWithCanonicalMapping)
        #expect(difference(file, URL(fileURLWithPath: outcome.files[0]), page: 2) <= 2)
    }

    @Test(arguments: [90, 180, 270]) func textLiesOnTheWordsOfATurnedPage(rotation: Int) throws {
        let file = samples.scan("s.pdf", rotation: rotation)
        let result = try #require(try recognise(file).files.first)
        let document = try #require(PDFDocument(url: URL(fileURLWithPath: result)))
        #expect(document.page(at: 0)!.rotation == rotation)
        // The second sentence is drawn at y = 700 of 842, from x = 60.
        let found = try #require(document.findString("nghiệm thu", withOptions: []).first)
        let box = found.bounds(for: found.pages[0])
        #expect(CGRect(x: 40, y: 680, width: 300, height: 45).contains(CGPoint(x: box.midX, y: box.midY)), "\(box)")
    }

    /// A scan cropped in Preview keeps the paper around it, out of sight.
    @Test(arguments: [0, 90]) func aCroppedPageLooksTheSame(rotation: Int) throws {
        let whole = samples.scan("s.pdf", rotation: rotation), file = samples.url("cropped.pdf")
        let document = try #require(PDFDocument(url: whole))
        document.page(at: 0)!.setBounds(CGRect(x: 40, y: 560, width: 420, height: 240), for: .cropBox)
        #expect(document.write(to: file))
        let result = URL(fileURLWithPath: try #require(try recognise(file).files.first))
        #expect(difference(file, result) <= 2)
        let read = try #require(PDFDocument(url: result)), found = try #require(read.findString("nghiệm thu", withOptions: []).first)
        let box = found.bounds(for: found.pages[0])
        #expect(CGRect(x: 40, y: 680, width: 300, height: 45).contains(CGPoint(x: box.midX, y: box.midY)), "\(box)")
    }

    @Test func aFewWordsOnThePageStayInSight() throws {
        let file = samples.url("few.pdf"), context = try #require(CGContext(file as CFURL, mediaBox: nil, nil))
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        context.beginPage(mediaBox: &box)
        // Never put back, as careless programs leave it.
        context.saveGState()
        context.translateBy(x: 30, y: 30)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Hello World", attributes: [.font: CTFontCreateWithName("Times New Roman" as CFString, 40, nil)])), context)
        context.endPage()
        context.closePDF()
        let outcome = try recognise(file)
        #expect(outcome.recognition?.recognised == 1)
        #expect(difference(file, URL(fileURLWithPath: outcome.files[0])) <= 2)
    }

    @Test func pagesThatAlreadyHaveTextAreSkipped() throws {
        let text = samples.text("t.pdf", pages: 1), scan = samples.scan("s.pdf")
        let mixed = try samples.runner().run(Job(sources: [Source(path: text.path), Source(path: scan.path)],
                                                 action: .assemble(pages: [PagePick(source: 0, page: 1), PagePick(source: 1, page: 1)]))).files[0]
        let outcome = try recognise(URL(fileURLWithPath: mixed))
        #expect(outcome.recognition == RecognitionResult(recognised: 1, alreadyText: 1, empty: 0))
        #expect(pageText(outcome.files[0], 1) == pageText(mixed, 1))
        #expect(try recognise(text).files.isEmpty)
    }

    /// The first look leaves out numbers that stand alone and dots to write on.
    @Test(arguments: [0, 1]) func nothingIsPassedOver(quarters: Int) throws {
        let size = quarters == 0 ? CGSize(width: 595, height: 842) : CGSize(width: 842, height: 595)
        let rows = [["STT", "Tên trường", "Kiểu", "Bắt buộc"], ["1", "Mã định danh", "STRING", "x"], ["2", "Số điện thoại", "NUMBER", ""], ["3", "Địa chỉ thường trú", "STRING", "x"]]
        let file = samples.page("table.pdf", isScan: true, size: size) { context in
            if quarters == 1 {
                context.translateBy(x: 842, y: 0)
                context.rotate(by: .pi / 2)
            }
            Samples.write("Danh mục thông tin cần kê khai của người nộp hồ sơ theo quy định", 60, 520, in: context)
            Samples.table(rows, widths: [40, 180, 100, 80], at: CGPoint(x: 60, y: 480), in: context)
            Samples.write("Họ và tên người khai: " + String(repeating: ".", count: 80), 60, 340, in: context)
        }
        let text = pageText(try #require(try recognise(file).files.first)), words = text.split(whereSeparator: \.isWhitespace)
        #expect(["1", "2", "3"].allSatisfy { words.contains($0[...]) }, "\(text)")
        // The recogniser of macOS 26 overlooks one of the two on the turned page.
        let crosses = words.count { $0 == "x" || $0 == "X" }
        if #available(macOS 27, *) { #expect(crosses == 2, "\(text)") } else { #expect((quarters == 0 ? 2...2 : 1...2).contains(crosses), "\(text)") }
        #expect((60...100).contains(text.count { $0 == "." }), "\(text)")
    }

    /// Scanners put words read as if they were English behind the picture.
    @Test func wordsMisreadByAScannerAreReplaced() throws {
        let file = samples.page("misread.pdf", isScan: true) { context in for (index, line) in Samples.sentences.enumerated() { Samples.write(line, 60, 760 - Double(index) * 30, in: context) } }
        let layer = [Samples.sentences.enumerated().map { index, line in
            TextLine(text: line.folding(options: .diacriticInsensitive, locale: nil).replacingOccurrences(of: "đ", with: "d"), box: CGRect(x: 60 / 595.0, y: (756 - Double(index) * 30) / 842, width: 0.6, height: 0.02))
        }]
        let words = samples.url("layer.pdf"), misread = samples.url("both.pdf")
        try TextLayer.write(layer, sizes: [CGSize(width: 595, height: 842)], to: words)
        try QPDF(program: #require(Samples.qpdf)).run([file.path, "--overlay", words.path, "--", misread.path], in: samples.folder)
        #expect(pageText(misread.path).contains("nghiem thu"))
        let outcome = try recognise(misread), text = pageText(try #require(outcome.files.first))
        #expect(outcome.recognition?.recognised == 1)
        #expect(text.contains("nghiệm thu") && !text.contains("nghiem thu"), "\(text)")
        #expect(difference(file, URL(fileURLWithPath: outcome.files[0])) <= 2)
    }

    @Test func otherLanguagesAreNotTakenForMisread() {
        #expect(Recogniser.looksMisread("Quy dinh nay quy dinh ve viec quan ly cua co quan nha nuoc trong hoat dong"))
        for text in ["Quy định này quy định về việc quản lý của cơ quan nhà nước", "The contract is signed by both parties and takes effect today", "Der Vertrag tritt am Tag der Unterzeichnung in Kraft"] { #expect(!Recogniser.looksMisread(text)) }
    }

    @Test func aProtectedScanStaysProtected() throws {
        let locked = try samples.runner().run(Job(sources: [Source(path: samples.scan("s.pdf").path)], action: .lock(Lock(password: "open me")))).files[0]
        #expect(throws: Failure(.needsPassword)) { try recognise(URL(fileURLWithPath: locked)) }
        let result = try recognise(URL(fileURLWithPath: locked), password: "open me").files[0]
        #expect(PDFDocument(url: URL(fileURLWithPath: result))!.isLocked)
        #expect(pageText(result, password: "open me").contains("nghiệm thu"))
    }
}

@Suite struct ToneFixerTests {
    let fixer: ToneFixer
    init() throws { fixer = try ToneFixer(table: Samples.tones) }

    @Test func lostTonesComeBackFromTheContext() {
        #expect(fixer.fix(["Sửa đôi, bô sung một sô điêu của Thông tư", "vê việc tô chức thực hiện"])
            == ["Sửa đổi, bổ sung một số điều của Thông tư", "về việc tổ chức thực hiện"])
        #expect(fixer.fix(["TÔ CHỨC THỰC HIỆN"]) == ["TỔ CHỨC THỰC HIỆN"])
    }

    @Test func otherChangesNeedTheRecognisersOwnDoubt() {
        #expect(fixer.fix(["Uy ban nhân dân cấp tỉnh"]) == ["Uy ban nhân dân cấp tỉnh"])
        #expect(fixer.fix(["Uy ban nhân dân cấp tỉnh"], alternatives: [["Uy ban nhân dân cấp tỉnh", "Ủy ban nhân dân cấp tinh"]]) == ["Ủy ban nhân dân cấp tỉnh"])
    }

    @Test func aToneThatWasReadIsNeverTakenAway() {
        #expect(fixer.fix(["Nguyễn tắc hoạt động"], alternatives: [["Nguyễn tắc hoạt động", "Nguyên tắc hoạt động"]]) == ["Nguyễn tắc hoạt động"])
    }

    @Test func everydayTextIsNotReadAsALaw() {
        for line in ["Phở bò Hà Nội ngon nhất vào buổi sáng mùa đông", "Bà rang cà phê bằng chảo gang", "Con mèo nằm ngủ trên mái nhà", "Hai anh em đi học về rất vui"] {
            #expect(fixer.fix([line]) == [line])
        }
    }

    @Test func lettersNumbersAndForeignWordsStay() {
        for line in ["Invoice 2026/ABC-12, total 1.250.000 VND", "Nguyễn Văn An, 12/03/1990", "", "  ", "a b c", "email@example.com"] {
            #expect(fixer.fix([line]) == [line])
        }
        let sentences = Samples.sentences
        #expect(fixer.fix(sentences) == sentences)
    }
}
