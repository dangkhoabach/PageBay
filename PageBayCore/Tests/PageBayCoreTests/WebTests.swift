import CoreGraphics
import Foundation
import Testing
@testable import PageBayCore

struct WebTests {
    private let samples = Samples()

    private func convert(_ file: URL, _ action: Job.Action) throws -> String {
        try String(contentsOfFile: #require(try samples.runner().run(Job(sources: [Source(path: file.path)], action: action)).files.first), encoding: .utf8)
    }

    private func paper(_ picture: CGImage? = nil) -> URL {
        samples.page("paper.pdf") { context in
            Samples.write("QUY CHẾ LÀM VIỆC", 220, 770, "TimesNewRomanPS-BoldMT", 16, in: context)
            Samples.write("Bên A giao cho bên B thực hiện toàn bộ khối lượng công việc theo hồ sơ thiết", 72, 730, in: context)
            Samples.write("kế đã được phê duyệt <script>alert(1)</script> & *xong*.", 72, 714, in: context)
            Samples.write("1. Việc thứ nhất;", 90, 690, in: context)
            Samples.write("2. Việc thứ hai.", 90, 674, in: context)
            Samples.table([["STT", "Nội dung"], ["1", "Đào | lấp"]], widths: [40, 260], at: CGPoint(x: 72, y: 650), in: context)
            Samples.write("Hai bên cam kết thực hiện.", 72, 560, "TimesNewRomanPS-ItalicMT", in: context)
            if let picture { context.draw(picture, in: CGRect(x: 72, y: 300, width: 160, height: 200)) }
        }
    }

    /// The document may be gone before its title is read.
    @Test func theTitleOfTheDocumentIsKept() throws {
        let file = samples.url("titled.pdf"), context = try #require(CGContext(file as CFURL, mediaBox: nil, [kCGPDFContextTitle: "Kế hoạch 2027"] as CFDictionary))
        context.beginPDFPage(nil)
        Samples.write("Mở đầu", 72, 700, in: context)
        context.endPDFPage()
        context.closePDF()
        #expect((0..<200).allSatisfy { _ in OpenedPDF(url: file, pageCount: 1, protection: nil).title == "Kế hoạch 2027" })
        #expect(try convert(file, .web(languages: [], fixTones: false)).contains("<title>Kế hoạch 2027</title>"))
    }

    @Test func aPageForABrowserHoldsAll() throws {
        let page = try convert(paper(Samples.picture(resolution: 100, colour: true, title: "x")), .web(languages: [], fixTones: false))
        #expect(page.contains("<html lang=\"vi\">") && page.contains("<title>QUY CHẾ LÀM VIỆC</title>") && page.contains(/<h1[^>]*>QUY CHẾ LÀM VIỆC<\/h1>/))
        #expect(page.contains("theo hồ sơ thiết kế đã được phê duyệt &lt;script&gt;alert(1)&lt;/script&gt; &amp; *xong*.</p>") && !page.contains("<script"))
        #expect(page.contains("<ol><li>Việc thứ nhất;</li><li>Việc thứ hai.</li></ol>") && page.contains("<td>Đào | lấp</td>") && page.contains("<em>Hai bên cam kết thực hiện.</em>"))
        #expect(page.contains("<img src=\"data:image/") && !page.contains(/(src|href)="http/))
        // Outside its head it is good XML but for what stands alone.
        let body = page[page.range(of: "<body>")!.lowerBound..<page.range(of: "</html>")!.lowerBound].replacing(/<(img|br|hr)([^>]*)>/) { "<\($0.1)\($0.2)/>" }
        #expect((try? XMLDocument(xmlString: String(body))) != nil)
    }

    @Test func markdownKeepsWhatThingsAre() throws {
        let text = try convert(paper(), .markdown(languages: [], fixTones: false))
        #expect(text.hasPrefix("# QUY CHẾ LÀM VIỆC\n\nBên A giao"))
        #expect(text.contains("&lt;script\\>alert(1)&lt;/script\\> & \\*xong\\*.") && text.contains("\n\n1. Việc thứ nhất;\n2. Việc thứ hai.\n\n"))
        #expect(text.contains("| STT | Nội dung |\n| --- | --- |\n| 1 | Đào \\| lấp |") && text.hasSuffix("_Hai bên cam kết thực hiện._\n"), "\(text)")
    }

    @Test func aPageWithoutWordsMakesNoMarkdown() throws {
        let scan = samples.scan("s.pdf")
        #expect(try samples.runner().run(Job(sources: [Source(path: scan.path)], action: .markdown(languages: [], fixTones: false))).files.isEmpty)
        #expect(try convert(scan, .web(languages: [], fixTones: false)).contains("<img src=\"data:image/"))
    }
}
