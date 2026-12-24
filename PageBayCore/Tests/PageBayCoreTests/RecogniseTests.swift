import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import PageBayCore

/// Serialized: two first recognitions at once upset the system's model store.
@Suite(.serialized) struct RecogniseTests {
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

    @Test func aProtectedScanStaysProtected() throws {
        let locked = try samples.runner().run(Job(sources: [Source(path: samples.scan("s.pdf").path)], action: .setPassword("open me"))).files[0]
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
