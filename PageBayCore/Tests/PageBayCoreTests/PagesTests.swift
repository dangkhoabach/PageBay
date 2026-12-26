import CoreGraphics
import Foundation
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import PageBayCore

@Suite struct PagesTests {
    let samples = Samples()

    @Test func rangesAreReadTheWayPeopleWriteThem() throws {
        #expect(try PageRanges.parse("1-3, 7; 10-", pageCount: 12) == [[1, 2, 3], [7], [10, 11, 12]])
        #expect(try PageRanges.parse("-3", pageCount: 9) == [[1, 2, 3]])
        #expect(try PageRanges.parse("5–3", pageCount: 9) == [[5, 4, 3]])
        #expect(try PageRanges.every(4, pageCount: 10) == [[1, 2, 3, 4], [5, 6, 7, 8], [9, 10]])
        #expect(PageRanges.text([1, 2, 3, 7, 3]) == "1-3,7,3")
        for wrong in ["0", "13", "a", "3-20", "1-2-3", "-", "-0"] { #expect(throws: Failure(.badRange)) { try PageRanges.parse(wrong, pageCount: 12) } }
        #expect(throws: Failure(.nothingSelected)) { try PageRanges.parse(" , ", pageCount: 12) }
    }

    @Test func mergingKeepsEveryPageInOrder() throws {
        let first = samples.text("một tệp có dấu.pdf", pages: 3), second = samples.text("-b @x.pdf", pages: 2, title: "Beta")
        let picks = (1...3).map { PagePick(source: 0, page: $0) } + (1...2).map { PagePick(source: 1, page: $0) } + [PagePick(source: 0, page: 1)]
        let outcome = try samples.runner().run(Job(sources: [Source(path: first.path), Source(path: second.path)], action: .assemble(pages: picks)))
        let titles = (1...6).map { pageText(outcome.files[0], $0).prefix(12) }
        #expect(titles == ["Alpha page 1", "Alpha page 2", "Alpha page 3", "Beta page 1\n", "Beta page 2\n", "Alpha page 1"].map { $0.prefix(12) })
    }

    @Test func turningAndLeavingOutPagesSurvivesSaving() throws {
        let file = samples.text("a.pdf", pages: 4)
        let picks = [PagePick(source: 0, page: 4, turn: 90), PagePick(source: 0, page: 2), PagePick(source: 0, page: 1, turn: 270)]
        let result = try samples.runner().run(Job(sources: [Source(path: file.path)], action: .assemble(pages: picks))).files[0]
        let document = try #require(PDFDocument(url: URL(fileURLWithPath: result)))
        #expect(document.pageCount == 3)
        #expect((0..<3).map { document.page(at: $0)!.rotation } == [90, 0, 270])
        #expect(pageText(result, 1).hasPrefix("Alpha page 4"))
    }

    @Test func splittingByRangesGivesTheRightFiles() throws {
        let file = samples.text("a.pdf", pages: 5)
        let files = try samples.runner().run(Job(sources: [Source(path: file.path)], action: .split(groups: [[1, 2], [5]]))).files
        #expect(files.map { PDFDocument(url: URL(fileURLWithPath: $0))!.pageCount } == [2, 1])
        #expect(pageText(files[1]).hasPrefix("Alpha page 5"))
    }

    @Test func cuttingEveryFewPagesKeepsTheOrder() throws {
        let file = samples.text("a.pdf", pages: 23)
        let parts = try samples.runner().run(Job(sources: [Source(path: file.path)], action: .split(groups: PageRanges.every(2, pageCount: 23)))).files
        #expect(parts.count == 12)
        #expect(pageText(parts[5]).hasPrefix("Alpha page 11\n") && pageText(parts[5], 2).hasPrefix("Alpha page 12\n") && pageText(parts[11]).hasPrefix("Alpha page 23\n"))
        #expect(PDFDocument(url: URL(fileURLWithPath: parts[11]))?.pageCount == 1)
    }

    @Test func picturesBecomePagesAmongOthers() throws {
        let file = samples.text("a.pdf", pages: 1), photo = samples.photo("photo.jpg", type: .jpeg, width: 400, height: 300)
        let picks = [PagePick(source: 1, page: 1), PagePick(source: 0, page: 1)]
        let result = try samples.runner().run(Job(sources: [Source(path: file.path), Source(path: photo.path)], action: .assemble(pages: picks))).files[0]
        #expect(pageText(result, 2).hasPrefix("Alpha page 1"))
        #expect(PDFDocument(url: URL(fileURLWithPath: result))!.page(at: 0)!.bounds(for: .mediaBox).size == CGSize(width: 595, height: 446.25))
    }

    /// Scanners and fax machines put a whole document into one TIFF.
    @Test func everyPageOfATIFFBecomesAPage() throws {
        let file = samples.url("fax.tiff"), target = try #require(CGImageDestinationCreateWithURL(file as CFURL, UTType.tiff.identifier as CFString, 3, nil))
        for width in [100, 200, 300] {
            let picture = try #require(CGImageSourceCreateWithURL(samples.photo("\(width).png", type: .png, width: width, height: 300) as CFURL, nil))
            CGImageDestinationAddImageFromSource(target, picture, 0, nil)
        }
        #expect(CGImageDestinationFinalize(target))
        #expect(JobRunner.pagesOfPicture(file.path) == 3)
        let photo = samples.photo("p.jpg", type: .jpeg, width: 50, height: 300)
        let whole = try samples.runner().run(Job(sources: [Source(path: file.path), Source(path: photo.path)], action: .picturesToPDF(paper: .picture, margin: 0)))
        #expect(PDFDocument(url: URL(fileURLWithPath: whole.files[0]))?.pageCount == 4)
        let last = try samples.runner().run(Job(sources: [Source(path: file.path)], action: .assemble(pages: [PagePick(source: 0, page: 3)])))
        let box = try #require(PDFDocument(url: URL(fileURLWithPath: last.files[0]))?.page(at: 0)).bounds(for: .cropBox)
        #expect(abs(box.width - box.height) < 1)
    }

    @Test func anUntouchedSourceIsNeverModified() throws {
        let text = samples.text("a.pdf", pages: 2), scan = samples.scan("s.pdf")
        let before = try [text, scan].map { try Data(contentsOf: $0) }
        let actions: [Job.Action] = [.assemble(pages: [PagePick(source: 0, page: 1, turn: 90)]), .split(groups: [[1]]), .compress(.strong),
                                     .clean(information: true, flatten: true), .lock(Lock(password: "abc")), .pagesToPictures(PictureExport(resolution: 72))]
        for source in [text, scan] { for action in actions { _ = try samples.runner().run(Job(sources: [Source(path: source.path)], action: action)) } }
        #expect(try [text, scan].map { try Data(contentsOf: $0) } == before)
    }

    /// The table that says where every object is points beside the page.
    @Test func changingAFileWithAWrongTableLosesNothing() throws {
        let plain = samples.url("plain.pdf"), file = samples.url("wrong.pdf"), whole = samples.scan("s.pdf")
        try QPDF(program: Samples.qpdf!).run([whole.path, "--object-streams=disable", plain.path], in: samples.folder)
        var bytes = try Data(contentsOf: plain)
        // One letter is one byte here, so places in the text are places in the file.
        let text = try #require(String(data: bytes, encoding: .isoLatin1)), found = text.matches(of: /\d+ 0 obj\n<<[^\n]*\/Type \/Page[ >]/)
        let start = text.unicodeScalars.distance(from: text.startIndex, to: try #require(found.first).range.lowerBound)
        let entry = try #require(bytes.range(of: Data(String(format: "%010d 00000 n", start).utf8)))
        bytes.replaceSubrange(entry.lowerBound..<entry.lowerBound + 10, with: Data(String(format: "%010d", start + 7).utf8))
        try bytes.write(to: file)
        let objects = try PDFObjects(of: file, with: QPDF(program: Samples.qpdf!), in: samples.folder), page = objects.pages[0], result = samples.url("result.pdf")
        try objects.write([page: .value(try #require(objects.dictionary(page)))], to: result, with: QPDF(program: Samples.qpdf!), in: samples.folder)
        #expect(difference(whole, result) == 0)
    }

    @Test func aBrokenFileEndsWithAnErrorNotACrash() throws {
        let good = try Data(contentsOf: samples.text("a.pdf", pages: 2))
        let cases: [(String, Data, Set<Failure.Code>)] = [
            ("empty.pdf", Data(), [.notAPDF]), ("text.pdf", Data("hello".utf8), [.notAPDF]),
            ("header.pdf", Data("%PDF-1.7\n".utf8), [.damaged]), ("noise.pdf", Data("%PDF-1.7\n".utf8) + Data((0..<9000).map { UInt8($0 * 7 % 251) }), [.damaged]),
        ]
        for (name, data, codes) in cases {
            try data.write(to: samples.url(name))
            do {
                _ = try samples.runner().run(Job(sources: [Source(path: samples.url(name).path)], action: .compress(.medium)))
                Issue.record("\(name) went through")
            } catch let failure as Failure { #expect(codes.contains(failure.code), "\(name): \(failure)") }
        }
        // Cut off in the middle: either repaired or refused, never a crash.
        try good.prefix(good.count * 2 / 3).write(to: samples.url("cut.pdf"))
        do { _ = try samples.runner().run(Job(sources: [Source(path: samples.url("cut.pdf").path)], action: .split(groups: [[1]]))) } catch { #expect(error is Failure) }
        #expect(throws: Failure(.unreadable)) { try samples.runner().run(Job(sources: [Source(path: "/nowhere.pdf")], action: .compress(.medium))) }
    }

    @Test func noHalfWrittenFileIsLeftBehind() throws {
        try Data("%PDF-1.7\n".utf8).write(to: samples.url("bad.pdf"))
        let work = samples.url("work")
        _ = try? samples.runner().run(Job(sources: [Source(path: samples.url("bad.pdf").path)], action: .compress(.medium)))
        #expect((try? FileManager.default.contentsOfDirectory(atPath: work.path)) ?? [] == [])
        let job = Job(sources: [Source(path: samples.text("a.pdf", pages: 1).path)], action: .lock(Lock(password: "secret")))
        _ = try samples.runner().run(job)
        #expect(try FileManager.default.contentsOfDirectory(atPath: work.appendingPathComponent(job.id.uuidString).path) == ["result.pdf"])
    }

    @Test func emptyPagesAndPagesTwice() throws {
        let file = samples.text("a.pdf", pages: 1), blank = PagePick(source: 0, page: 0, blank: CGSize(width: 420, height: 595))
        let result = try samples.runner().run(Job(sources: [Source(path: file.path)], action: .assemble(pages: [blank, PagePick(source: 0, page: 1), PagePick(source: 0, page: 1), blank]))).files[0]
        let document = try #require(PDFDocument(url: URL(fileURLWithPath: result)))
        #expect(document.pageCount == 4 && document.page(at: 0)!.bounds(for: .mediaBox).size == CGSize(width: 420, height: 595))
        #expect(pageText(result, 1).isEmpty && pageText(result, 2) == pageText(result, 3))
        let alone = try samples.runner().run(Job(sources: [], action: .assemble(pages: [blank]))).files[0]
        #expect(PDFDocument(url: URL(fileURLWithPath: alone))?.pageCount == 1)
    }

    @Test(arguments: [0, 90, 180, 270]) func marginsAreCutAsOneSeesThem(turn: Int) throws {
        let file = samples.page("a.pdf") { $0.fill(CGRect(x: 0, y: 0, width: 595, height: 421)) }
        let turned = try samples.runner().run(Job(sources: [Source(path: file.path)], action: .assemble(pages: [PagePick(source: 0, page: 1, turn: turn)]))).files[0]
        // The left half of the page that is seen, the lower three quarters.
        let result = try samples.runner().run(Job(sources: [Source(path: turned)], action: .assemble(pages: [PagePick(source: 0, page: 1, crop: CGRect(x: 0, y: 0, width: 0.5, height: 0.75))]))).files[0]
        let page = try #require(CGPDFDocument(URL(fileURLWithPath: result) as CFURL)?.page(at: 1)), box = page.getBoxRect(.cropBox)
        let expected = [0: CGRect(x: 0, y: 0, width: 297.5, height: 631.5), 90: CGRect(x: 148.75, y: 0, width: 446.25, height: 421), 180: CGRect(x: 297.5, y: 210.5, width: 297.5, height: 631.5), 270: CGRect(x: 0, y: 421, width: 446.25, height: 421)][turn]!
        #expect(abs(box.minX - expected.minX) < 0.5 && abs(box.minY - expected.minY) < 0.5 && abs(box.width - expected.width) < 0.5 && abs(box.height - expected.height) < 0.5, "\(box)")
    }
}
