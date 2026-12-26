import CoreText
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import PageBayCore

@Suite struct MarkTests {
    let samples = Samples()

    private func run(_ file: URL, _ marks: Mark..., password: String? = nil) throws -> String {
        try samples.runner().run(Job(sources: [Source(path: file.path, password: password)], action: .mark(marks))).files[0]
    }

    /// Paper with uneven light, a blue stroke across it and a red dot.
    private func signature(_ name: String, clear: Bool = false) -> URL {
        let url = samples.url(name), width = 600, height = 300
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        if !clear {
            for x in 0..<width {
                context.setFillColor(red: 0.92 - 0.25 * Double(x) / 600, green: 0.9 - 0.25 * Double(x) / 600, blue: 0.85 - 0.25 * Double(x) / 600, alpha: 1)
                context.fill(CGRect(x: x, y: 0, width: 1, height: height))
            }
        }
        context.setStrokeColor(red: 0.1, green: 0.15, blue: 0.5, alpha: 1)
        context.setLineWidth(10)
        context.move(to: CGPoint(x: 100, y: 100))
        context.addLine(to: CGPoint(x: 500, y: 200))
        context.strokePath()
        context.setFillColor(red: 0.8, green: 0.1, blue: 0.1, alpha: 1)
        context.fillEllipse(in: CGRect(x: 140, y: 170, width: 24, height: 24))
        let target = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(target, context.makeImage()!, nil)
        CGImageDestinationFinalize(target)
        return url
    }

    @Test func pagesAreNumberedAfterTheCover() throws {
        let file = samples.text("a.pdf", pages: 5), before = try Data(contentsOf: file)
        let result = try run(file, .numbers(.init(format: "Trang {n}/{total}", first: 2, skipped: 1)))
        #expect(!pageText(result, 1).contains("Trang"))
        #expect(pageText(result, 2).contains("Trang 2/5") && pageText(result, 5).contains("Trang 5/5"))
        #expect(pageText(result, 3).contains(Samples.sentences[0]))
        #expect(try Data(contentsOf: file) == before)
    }

    @Test(arguments: Mark.Numbers.Position.allCases) func aNumberIsWhereItShouldBeOnATurnedPage(position: Mark.Numbers.Position) throws {
        let blank = "<</Type/Page/Parent 2 0 R/MediaBox[0 0 700 500]/CropBox[50 50 645 450]/Rotate 90/Contents 4 0 R>>"
        let file = samples.raw("turned.pdf", ["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1>>", blank, Samples.stream("", "q Q")])
        let page = Drawn(try run(file, .numbers(.init(format: "88888", position: position, size: 20))))
        for (row, isTop) in [(0.0, false), (2 / 3.0, true)] {
            for column in 0..<3 {
                let isHere = switch position {
                case .topLeft: isTop && column == 0
                case .topCenter: isTop && column == 1
                case .topRight: isTop && column == 2
                case .bottomLeft: !isTop && column == 0
                case .bottomCenter: !isTop && column == 1
                case .bottomRight: !isTop && column == 2
                }
                #expect((page.ink(CGRect(x: Double(column) / 3, y: row, width: 1 / 3.0, height: 1 / 3.0)) > 0.001) == isHere, "\(row) \(column)")
            }
        }
    }

    @Test func wordsGoAcrossThePageAndTheTextStays() throws {
        let file = samples.text("a.pdf", pages: 2)
        let result = try run(file, .words(.init(text: "BẢN NHÁP", tint: .red, opacity: 0.4)))
        for page in 1...2 { #expect(pageText(result, page).contains(Samples.sentences[2]) && pageText(result, page).contains("NHÁP")) }
        // Along the diagonal, and not beside it.
        let drawn = Drawn(result)
        #expect(drawn.ink(CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)) > 0.1 && drawn.ink(CGRect(x: 0.75, y: 0.1, width: 0.2, height: 0.2)) == 0)
        // A single letter does not cover the page, and a line without words is nothing.
        #expect(Drawn(try run(file, .words(.init(text: "I", size: 0.9)))).ink(CGRect(x: 0, y: 0, width: 1, height: 0.25)) == 0)
        #expect(throws: Failure(.nothingSelected)) { try run(file, .words(.init(text: ""))) }
    }

    @Test func aSignatureLeavesItsPaperBehind() throws {
        let file = samples.text("a.pdf", pages: 3), picture = signature("sign.png")
        let result = try run(file, .picture(.init(path: picture.path, center: CGPoint(x: 0.7, y: 0.2), width: 0.4, isCutOut: true, pages: [3, 9])))
        #expect(difference(file, URL(fileURLWithPath: result), page: 1) == 0 && difference(file, URL(fileURLWithPath: result), page: 3) > 100)
        let drawn = Drawn(result, 3)
        #expect(drawn.color(0.88, 0.12) == [255, 255, 255] && drawn.color(0.52, 0.27) == [255, 255, 255])
        let ink = drawn.color(0.7, 0.2)
        #expect(ink[2] > ink[0] + 30 && ink[0] < 90, "\(ink)")

        // The same with its paper.
        let whole = Drawn(try run(file, .picture(.init(path: picture.path, center: CGPoint(x: 0.7, y: 0.2), width: 0.4))), 1)
        #expect(whole.color(0.88, 0.14) != [255, 255, 255])
        // One that is clear already keeps what it has.
        let clear = try #require(MarkPicture.open(signature("clear.png", clear: true).path, isCutOut: true))
        #expect(clear.width == 600 && clear.height == 300)
        #expect(throws: Failure(.notAnImage)) { try run(file, .picture(.init(path: file.path + "x"))) }
        #expect(throws: Failure(.nothingSelected)) { try run(file, .picture(.init(path: picture.path, pages: [9]))) }
    }

    @Test func aPictureOnEveryPageIsStoredOnce() throws {
        let picture = signature("sign.png").path
        let one = fileSize(URL(fileURLWithPath: try run(samples.text("a.pdf", pages: 1), .picture(.init(path: picture, isCutOut: true)))))
        let many = fileSize(URL(fileURLWithPath: try run(samples.text("b.pdf", pages: 40), .picture(.init(path: picture, isCutOut: true)), .numbers(.init()))))
        #expect(many < one + 120_000, "\(one) \(many)")
    }

    @Test func aLockedFileStaysLocked() throws {
        let locked = try samples.runner().run(Job(sources: [Source(path: samples.text("a.pdf", pages: 1).path)], action: .lock(Lock(password: "abc")))).files[0]
        let result = try run(URL(fileURLWithPath: locked), .numbers(.init(format: "No. {n}")), password: "abc")
        #expect(PDFDocument(url: URL(fileURLWithPath: result))!.isLocked && pageText(result, password: "abc").contains("No. 1"))
    }

    @Test func headersAndFootersFollowTheirPages() throws {
        let file = samples.text("a.pdf", pages: 4)
        let edges = Mark.Edges(texts: [.topLeft: "Hợp đồng 12", .bottomRight: "Trang {n}/{total}", .topRight: " "], pages: .odd, skipped: 0)
        let result = try samples.runner().run(Job(sources: [Source(path: file.path)], action: .mark([.edges(edges)]))).files[0]
        #expect(pageText(result, 1).contains("Hợp đồng 12") && pageText(result, 3).contains("Trang 3/4"))
        #expect(!pageText(result, 2).contains("Hợp đồng 12") && !pageText(result, 4).contains("Trang"))
        #expect(edges.texts(on: 1, of: 4).count == 2)
        let again = try JSONDecoder().decode(Mark.Edges.self, from: JSONEncoder().encode(edges))
        #expect(again == edges)
    }
}
