import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import PageBayCore

/// Some read scans: like RecogniseTests, one after the other.
@Suite(.serialized) struct WordTests {
    private let samples = Samples()

    private func convert(_ file: URL, languages: [String] = []) throws -> URL {
        URL(fileURLWithPath: try #require(try samples.runner().run(Job(sources: [Source(path: file.path)], action: .word(languages: languages, fixTones: !languages.isEmpty))).files.first))
    }

    private func part(_ name: String, of file: URL) throws -> String {
        let tool = Process(), pipe = Pipe()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        tool.arguments = ["-p", file.path, name]
        tool.standardOutput = pipe
        try tool.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        tool.waitUntilExit()
        #expect(tool.terminationStatus == 0)
        return String(decoding: data, as: UTF8.self)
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
        let size = try #require(try part("word/styles.xml", of: file).firstMatch(of: /ascii="Times New Roman".*?<w:sz w:val="(\d+)"/)).1
        #expect(abs(Double(size)! / 2 - 13) <= (isScan ? 0.5 : 0))
        let cell = string.range(of: "Đổ bê tông lót"), style = try #require(text.attribute(.paragraphStyle, at: cell.location, effectiveRange: nil) as? NSParagraphStyle)
        let place = try #require(style.textBlocks.first as? NSTextTableBlock)
        #expect(place.startingRow == 2 && place.startingColumn == 1 && place.table.numberOfColumns == 3)
        // No picture of the page is left in the file.
        #expect(try !part("word/document.xml", of: file).contains("<w:drawing"))
    }

    @Test func aHeaderIsWrittenOnceAndPagesFollow() throws {
        let one = samples.text("a.pdf", pages: 3, title: "Trang"), text = try convert(one), words = try part("word/document.xml", of: text)
        for page in 1...3 { #expect(words.contains("Trang page \(page)")) }
        #expect(words.components(separatedBy: "độc lập, tự do, hạnh phúc").count == 4)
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
        #expect(try part("word/document.xml", of: word).contains("<w:drawing"))
        #expect(try part("word/_rels/document.xml.rels", of: word).contains("media/"))
    }

    /// Without a language to read it in.
    @Test func aScanThatIsNotReadIsAPicture() throws {
        #expect(try part("word/document.xml", of: convert(samples.scan("s.pdf"))).contains("<w:drawing"))
    }
}
