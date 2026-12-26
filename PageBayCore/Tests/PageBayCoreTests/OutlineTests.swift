import Foundation
import PDFKit
import Testing
@testable import PageBayCore

/// Outlines and links of files that are put together or taken apart.
struct OutlineTests {
    private let samples = Samples()

    /// Three pages. The first links to the second by a name every file uses,
    /// and to the third directly; the outline names the last two.
    private func file(_ tag: String) -> URL {
        func page(_ number: Int, _ more: String = "") -> String {
            "<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 800]/Resources<</Font<</F 9 0 R>>>>/Contents \(9 + number) 0 R\(more)>>"
        }
        let links = "/Annots[<</Type/Annot/Subtype/Link/Rect[10 10 100 30]/Dest(next)>><</Type/Annot/Subtype/Link/Rect[10 50 100 70]/Dest[5 0 R/Fit]>>"
            + "<</Type/Annot/Subtype/Link/Rect[10 90 100 110]/A<</S/URI/URI(https://example.com)>>>>]"
        return samples.raw("\(tag).pdf", [
            "<</Type/Catalog/Pages 2 0 R/Outlines 6 0 R/Names<</Dests<</Names[(next)[4 0 R/XYZ 0 700 0]]>>>>>>",
            "<</Type/Pages/Kids[3 0 R 4 0 R 5 0 R]/Count 3>>", page(1, links), page(2), page(3),
            "<</Type/Outlines/First 7 0 R/Last 7 0 R/Count 1>>",
            "<</Title(\(tag) two)/Parent 6 0 R/Dest(next)/First 8 0 R/Last 8 0 R/Count 1>>",
            "<</Title(\(tag) three)/Parent 7 0 R/A<</S/GoTo/D[5 0 R/Fit]>>/C[1 0 0]/F 2>>",
            "<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>",
        ] + (1...3).map { Samples.stream("", "BT /F 20 Tf 20 700 Td (\(tag) page \($0)) Tj ET") })
    }

    /// "Title>page" for every entry, the ones below another in brackets.
    private func outline(_ path: String) -> String {
        let document = PDFDocument(url: URL(fileURLWithPath: path))!
        func words(_ item: PDFOutline) -> String {
            (0..<item.numberOfChildren).compactMap { item.child(at: $0) }.map { child in
                let page = child.destination?.page.map { document.index(for: $0) + 1 }
                return "\(child.label ?? "")>\(page.map(String.init) ?? "-")" + (child.numberOfChildren > 0 ? "[\(words(child))]" : "")
            }.joined(separator: ", ")
        }
        return document.outlineRoot.map(words) ?? ""
    }

    private func links(_ path: String, page: Int) -> [String] {
        let document = PDFDocument(url: URL(fileURLWithPath: path))!
        return document.page(at: page - 1)!.annotations.filter { $0.type == "Link" }.map { link in
            link.url?.absoluteString ?? link.destination?.page.map { String(document.index(for: $0) + 1) } ?? "-"
        }
    }

    private func join(_ files: [URL], _ picks: [PagePick], titles: [String?] = []) throws -> String {
        try samples.runner().run(Job(sources: files.map { Source(path: $0.path) }, action: .assemble(pages: picks, titles: titles))).files[0]
    }

    @Test func everyFileKeepsItsOutlineUnderItsName() throws {
        let picks = [0, 1].flatMap { source in (1...3).map { PagePick(source: source, page: $0) } }
        let result = try join([file("A"), file("B")], picks, titles: ["Hợp đồng", "Phụ lục"])
        #expect(outline(result) == "Hợp đồng>1[A two>2[A three>3]], Phụ lục>4[B two>5[B three>6]]")
        #expect(links(result, page: 1) == ["2", "3", "https://example.com"])
        // Both files call their second page "next".
        #expect(links(result, page: 4) == ["5", "6", "https://example.com"])
        #expect(try samples.plain(result).range(of: Data("/F 2".utf8)) != nil)
    }

    @Test func pagesLeftOutTakeTheirEntriesAlong() throws {
        // The part stays when a section below it does, and leads there.
        #expect(outline(try join([file("A")], [PagePick(source: 0, page: 1), PagePick(source: 0, page: 3)])) == "A two>2[A three>2]")
        let result = try join([file("A")], [PagePick(source: 0, page: 1), PagePick(source: 0, page: 2)])
        #expect(outline(result) == "A two>2")
        #expect(try samples.plain(result).range(of: Data("A three".utf8)) == nil)
        #expect(outline(try join([file("A")], [PagePick(source: 0, page: 1)])) == "")
    }

    @Test func aLinkToAPageThatIsGoneGoesToo() throws {
        #expect(links(try join([file("A")], [PagePick(source: 0, page: 1), PagePick(source: 0, page: 3)]), page: 1) == ["2", "https://example.com"])
    }

    @Test func theOrderIsThatOfThePages() throws {
        let picks = [PagePick(source: 1, page: 2), PagePick(source: 0, page: 1), PagePick(source: 1, page: 1), PagePick(source: 0, page: 2)]
        #expect(outline(try join([file("A"), file("B")], picks, titles: ["A", "B"])) == "B>1[B two>1], A>2[A two>4]")
    }

    @Test func partsHaveTheirShareOfTheOutline() throws {
        let file = file("A")
        let halves = try samples.runner().run(Job(sources: [Source(path: file.path)], action: .split(groups: [[1, 2], [3]]))).files
        #expect(halves.map(outline) == ["A two>2", "A two>1[A three>1]"])
        let parts = try samples.runner().run(Job(sources: [Source(path: file.path)], action: .split(groups: [[2, 3], [1]]))).files
        #expect(parts.map(outline) == ["A two>1[A three>2]", ""])
    }

    @Test func aPictureHasNoEntry() throws {
        let photo = samples.photo("p.png", type: .png, width: 300, height: 200)
        let result = try join([file("A"), photo], [PagePick(source: 0, page: 1), PagePick(source: 0, page: 2), PagePick(source: 1, page: 1)], titles: ["A", nil])
        #expect(outline(result) == "A>1[A two>2]")
    }
}
