import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import PageBayCore

struct EditTests {
    private let samples = Samples()

    /// A page with a heading, a paragraph over some lines and a line below.
    private func page(_ name: String = "p.pdf", rotation: Int = 0) -> URL {
        let url = samples.page(name) { context in
            func write(_ text: String, _ y: Double, _ font: String = "TimesNewRomanPSMT", _ size: Double = 13) { Samples.write(text, 72, y, font, size, in: context) }
            write("ĐIỀU KHOẢN CHUNG", 760, "TimesNewRomanPS-BoldMT", 16)
            write("Bên A giao cho bên B thực hiện toàn bộ khối lượng công việc theo hồ sơ thiết kế", 720)
            write("đã được phê duyệt, bảo đảm chất lượng, an toàn và đúng tiến độ hai bên đã thống", 704)
            write("nhất trong hợp đồng này.", 688)
            write("Hợp đồng có hiệu lực kể từ ngày ký.", 640)
        }
        guard rotation != 0, let document = PDFDocument(url: url) else { return url }
        document.page(at: 0)!.rotation = rotation
        let turned = samples.url("turned-" + name)
        document.write(to: turned)
        return turned
    }

    private func blocks(_ path: String) throws -> [TextBlock] {
        try #require(try samples.runner().run(Job(sources: [Source(path: path)], action: .paragraphs(page: 1))).paragraphs)
    }

    private func edit(_ file: URL, _ edits: [TextEdit]) throws -> (path: String, notes: [EditNote]) {
        let outcome = try samples.runner().run(Job(sources: [Source(path: file.path)], action: .edit(edits)))
        return (outcome.files[0], outcome.notes ?? [])
    }

    private func change(_ block: TextBlock, _ old: String, _ new: String) -> TextEdit {
        TextEdit(page: 1, block: block.id, before: block.text, runs: block.runs.map { TextRun(text: $0.text.replacingOccurrences(of: old, with: new), style: $0.style) }, alignment: block.alignment)
    }

    @Test func linesBecomeParagraphs() throws {
        let blocks = try blocks(page().path)
        #expect(blocks.map(\.text) == ["ĐIỀU KHOẢN CHUNG", "Bên A giao cho bên B thực hiện toàn bộ khối lượng công việc theo hồ sơ thiết kế đã được phê duyệt, bảo đảm chất lượng, an toàn và đúng tiến độ hai bên đã thống nhất trong hợp đồng này.",
                                       "Hợp đồng có hiệu lực kể từ ngày ký."])
        #expect(blocks[0].runs.allSatisfy(\.style.isBold) && blocks[0].runs[0].style.size == 16 && !blocks[1].runs[0].style.isBold)
        #expect(blocks.allSatisfy { !$0.isHidden && !$0.isLocked && $0.runs[0].style.face.family == "Times New Roman" })
    }

    @Test(arguments: [0, 90, 180, 270]) func aChangedWordIsReadAgainAndTheRestStays(rotation: Int) throws {
        let file = page(rotation: rotation), blocks = try blocks(file.path)
        // Letters the document's own subset of the font does not have.
        let result = try edit(file, [change(blocks[1], "toàn bộ khối lượng công việc", "một phần kỹ thuật xây dựng quý ba")])
        let after = try self.blocks(result.path)
        #expect(after.map(\.text) == [blocks[0].text, blocks[1].text.replacingOccurrences(of: "toàn bộ khối lượng công việc", with: "một phần kỹ thuật xây dựng quý ba"), blocks[2].text])
        #expect(after[0].frame == blocks[0].frame && after[2].frame == blocks[2].frame)
        #expect(result.notes.allSatisfy { !$0.isCrowded && $0.stoodIn.isEmpty })
        let read = pageText(result.path).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(read.contains("kỹ thuật xây dựng quý ba") && !read.contains("khối lượng công việc"), "\(read)")
        // The old words are gone from the file, not just out of sight.
        #expect(PDFDocument(url: URL(fileURLWithPath: result.path))?.findString("khối lượng", withOptions: []).isEmpty == true)
        for block in [blocks[0], blocks[2]] { #expect(abs(Drawn(file.path).ink(block.frame) - Drawn(result.path).ink(block.frame)) < 0.002) }
    }

    /// At its start, its end and wherever a line begins or ends.
    @Test func wordsCanBePutAnywhere() throws {
        let file = page(), block = try blocks(file.path)[1], text = block.text, style = block.runs[0].style
        let places = Set([0, 1, text.count] + ["kế đã", "thống nhất"].flatMap { words -> [Int] in
            let start = text.distance(from: text.startIndex, to: text.range(of: words)!.lowerBound), space = start + words.firstIndex(of: " ")!.utf16Offset(in: words)
            return [space, space + 1]
        })
        for place in places.sorted() {
            for (word, gone) in [("Mới ", 0), ("", 3), ("ấy", 1)] {
                let start = text.index(text.startIndex, offsetBy: place), end = text.index(start, offsetBy: gone, limitedBy: text.endIndex) ?? text.endIndex
                let new = text.replacingCharacters(in: start..<end, with: word)
                guard new != text else { continue }
                let edit = TextEdit(page: 1, block: 1, before: text, runs: [TextRun(text: new, style: style)], alignment: block.alignment)
                let after = try blocks(self.edit(file, [edit]).path).map { $0.text.filter { !$0.isWhitespace } }.joined()
                #expect(after.contains(new.filter { !$0.isWhitespace }), "\(place) \(word) \(gone)")
            }
        }
    }

    @Test func textCanBeTakenAwayMovedAndAdded() throws {
        let file = page(), blocks = try blocks(file.path)
        let result = try edit(file, [
            TextEdit(page: 1, block: blocks[0].id, before: blocks[0].text, runs: []),
            TextEdit(page: 1, block: blocks[2].id, before: blocks[2].text, runs: blocks[2].runs, shift: CGPoint(x: 0.1, y: -0.2)),
            TextEdit(page: 1, block: nil, runs: [TextRun(text: "Phụ lục kèm theo", style: TextStyle(font: "Arial", size: 11, isItalic: true))], shift: CGPoint(x: 0.2, y: 0.3), width: 0.4),
        ])
        let after = try self.blocks(result.path)
        #expect(after.map(\.text) == [blocks[1].text, blocks[2].text, "Phụ lục kèm theo"])
        #expect(abs(after[1].frame.minX - blocks[2].frame.minX - 0.1) < 0.002 && abs(after[1].frame.minY - blocks[2].frame.minY + 0.2) < 0.002)
        #expect(after[2].runs[0].style.isItalic && after[2].runs[0].style.face.family == "Arial" && after[2].runs[0].style.size == 11)
        #expect(abs(after[2].frame.minX - 0.2) < 0.01 && abs(after[2].frame.maxY - 0.3) < 0.02)
        #expect(Drawn(result.path).ink(blocks[0].frame) == 0)
    }

    @Test func aNewLookIsKept() throws {
        let file = page(), block = try blocks(file.path)[2]
        var style = block.runs[0].style
        (style.isBold, style.isUnderlined, style.size, style.ink) = (true, true, 15, [0.8, 0, 0])
        let after = try blocks(try edit(file, [TextEdit(page: 1, block: block.id, before: block.text, runs: [TextRun(text: block.text, style: style)], alignment: .left)]).path)[2].runs
        #expect(after.count == 1 && after[0].style.isBold && after[0].style.isUnderlined && after[0].style.size == 15, "\(after)")
        #expect(zip(after[0].style.ink, [0.8, 0, 0]).allSatisfy { abs($0 - $1) < 0.01 })
    }

    /// All of its letters are in the page's own font.
    @Test func anotherColourReachesEveryLetter() throws {
        let file = page(), block = try blocks(file.path)[0]
        var run = block.runs[0]
        run.style.ink = [0, 0, 0.9]
        let result = try edit(file, [TextEdit(page: 1, block: block.id, before: block.text, runs: [run], alignment: block.alignment)]), after = try blocks(result.path)[0]
        #expect(after.runs.count == 1 && after.runs[0].style.ink == [0, 0, 0.9] && abs(after.frame.width - block.frame.width) < 0.001)
    }

    @Test func aPageCanBeChangedAgainAndAgain() throws {
        var file = page(), text = try blocks(file.path)[2].text
        for (old, new) in [("hiệu lực", "giá trị sử dụng"), ("ngày ký", "tháng quý"), ("Hợp đồng", "Bản phụ lục kỹ thuật"), ("tháng", "buổi chiều")] {
            let block = try blocks(file.path)[2]
            #expect(block.text == text)
            text = text.replacingOccurrences(of: old, with: new)
            file = URL(fileURLWithPath: try edit(file, [change(block, old, new)]).path)
        }
        #expect(try blocks(file.path).map(\.text).last == text)
        #expect(pageText(file.path).contains(text) && pageText(file.path).contains("ĐIỀU KHOẢN CHUNG"))
    }

    @Test func textThatRunsIntoTheNextIsToldOf() throws {
        let file = page(), block = try blocks(file.path)[1]
        let long = block.text + " " + String(repeating: "Bổ sung thêm nhiều nội dung khác nhau. ", count: 12)
        let result = try edit(file, [TextEdit(page: 1, block: block.id, before: block.text, runs: [TextRun(text: long, style: block.runs[0].style)], alignment: block.alignment)])
        #expect(result.notes.contains { $0.block == block.id && $0.isCrowded })
    }

    @Test func aFileThatChangedMeanwhileIsRefused() throws {
        let file = page(), block = try blocks(file.path)[2]
        var stale = change(block, "ngày", "hôm")
        stale.before = "Another text"
        #expect(throws: Failure.self) { try edit(file, [stale]) }
        #expect(throws: Failure(.nothingSelected)) { try edit(file, []) }
    }

    /// The text of fonts from before Unicode.
    @Test func oldVietnameseFontsAreRead() throws {
        let tcvn = try #require(LegacyVietnamese(font: ".VnTime")), capitals = try #require(LegacyVietnamese(font: ".VnTimeH")), vni = try #require(LegacyVietnamese(font: "VNI-Times"))
        #expect("Céng hoµ".map { tcvn.letter(String($0)) }.joined() == "Cộng hoà")
        #expect("céng hoµ".map { capitals.letter(String($0)) }.joined() == "CỘNG HOÀ")
        #expect(tcvn.sign(for: "ộ") == "é" && tcvn.sign(for: "漢") == nil)
        #expect(vni.joined("o", "ä") == "ộ" && vni.joined("k", "ä") == nil && vni.letter("ñ") == "đ")
        #expect(LegacyVietnamese(font: "Times New Roman") == nil)
    }

    /// A fault of macOS that would spoil the title of every Vietnamese decision.
    @Test func boldCapitalsAreFoundAgain() throws {
        let words = "QUYẾT ĐỊNH CỦA CHỦ TỊCH", file = samples.page("a.pdf") { Samples.write(words, 72, 700, "TimesNewRomanPS-BoldMT", 14, in: $0) }
        let blocks = try #require(try samples.runner().run(Job(sources: [Source(path: file.path)], action: .paragraphs(page: 1))).paragraphs)
        #expect(blocks[0].text == words)
        #expect(MacFault.mended(pageText(file.path)) == words)
        #expect(MacFault.mended("VN, BN, TNHH NAM ĐÀN, THN NHNH, NGHN ĐNNH, KHÁNH, ANH NHÌN") == "VN, BN, TNHH NAM ĐÀN, THỊ NHNH, NGHỊ ĐỊNH, KHÁNH, ANH NHÌN")
        let edit = TextEdit(page: 1, block: nil, runs: [TextRun(text: words, style: TextStyle(isBold: true))], shift: CGPoint(x: 0.1, y: 0.5), width: 0.8)
        let result = try samples.runner().run(Job(sources: [Source(path: samples.text("b.pdf", pages: 1).path)], action: .edit([edit]))).files[0]
        #expect(pageText(result).contains(words), "\(pageText(result))")
    }

    @Test func wordsAreFoundAndReplacedInTheirParagraphs() throws {
        let file = page(), outcome = try samples.runner().run(Job(sources: [Source(path: file.path)], action: .occurrences(of: "hop dong", wholeWords: false)))
        let found = try #require(outcome.occurrences), blocks = try blocks(file.path)
        #expect(found.map(\.block) == [1, 2] && found.map(\.words) == ["hợp đồng", "Hợp đồng"] && found.allSatisfy { $0.page == 1 && $0.index == 0 && !$0.isLocked })
        #expect(found[0].before == "độ hai bên đã thống nhất trong ")

        // Across the end of a line, in capitals, and one of several.
        #expect(blocks[1].replacing("hai bên đã thống nhất", with: "các bên cùng chọn", wholeWords: false)?.map(\.text).joined().contains("tiến độ các bên cùng chọn trong hợp đồng") == true)
        #expect(blocks[0].replacing("điều khoản", with: "nội dung", wholeWords: true)?.map(\.text) == ["NỘI DUNG CHUNG"])
        #expect(blocks[1].replacing("bên", with: "phía", wholeWords: true, only: 1)?.map(\.text).joined().hasPrefix("Bên A giao cho phía B thực") == true)
        #expect(blocks[1].replacing("bên", with: "phía", wholeWords: true)?.map(\.text).joined().hasPrefix("Phía A giao cho phía B thực") == true)
        #expect(blocks[2].replacing("bên", with: "phía", wholeWords: true) == nil && blocks[2].replacing("ngày", with: "ngày", wholeWords: true) == nil)

        let edits = blocks.compactMap { block in block.replacing("hop dong", with: "thoả thuận", wholeWords: true).map { TextEdit(page: 1, block: block.id, before: block.text, runs: $0, alignment: block.alignment) } }
        let after = try self.blocks(edit(file, edits).path).map(\.text)
        #expect(after[1].hasSuffix("nhất trong thoả thuận này.") && after[2] == "Thoả thuận có hiệu lực kể từ ngày ký.")
    }

    /// Over several looks: the new words take the first of them, and nothing
    /// around them changes.
    @Test func replacedWordsLookLikeTheOldOnes() throws {
        let bold = TextStyle(isBold: true), plain = TextStyle()
        let block = TextBlock(id: 0, frame: .zero, room: .zero, angle: 0, alignment: .left, leading: 14, indent: 0, runs: [TextRun(text: "Bên ", style: bold), TextRun(text: "A nhận tiền của ", style: plain), TextRun(text: "Bên A", style: bold)], isHidden: false, isLocked: false)
        #expect(block.replacing("Bên A", with: "Công ty X", wholeWords: false) == [TextRun(text: "Công ty X", style: bold), TextRun(text: " nhận tiền của ", style: plain), TextRun(text: "Công ty X", style: bold)])
        #expect(block.replacing("Bên A", with: "", wholeWords: false, only: 1) == [TextRun(text: "Bên ", style: bold), TextRun(text: "A nhận tiền của ", style: plain)])
    }
}
