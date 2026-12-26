import Foundation
import PDFKit
import Testing
@testable import PageBayCore

@Suite struct CompressTests {
    let samples = Samples()

    private func compress(_ file: URL, _ level: CompressionLevel) throws -> Outcome {
        try samples.runner().run(Job(sources: [Source(path: file.path)], action: .compress(level)))
    }

    @Test func eachLevelIsSmallerThanTheOneBefore() throws {
        let file = samples.scan("s.pdf", pages: 2, resolution: 300)
        let sizes = try [CompressionLevel.light, .medium, .strong].map { try compress(file, $0).compression!.after }
        #expect(sizes[0] < fileSize(file) && sizes[1] < sizes[0] && sizes[2] < sizes[1])
        let black = try compress(file, .blackAndWhite)
        #expect(black.compression!.after < fileSize(file) / 4)
        // Black ink on white paper, and not the other way round.
        let result = PDFDocument(url: URL(fileURLWithPath: black.files[0]))!
        defer { withExtendedLifetime(result) {} }
        let light = result.page(at: 0)!.thumbnail(of: CGSize(width: 100, height: 141), for: .cropBox)
        let bitmap = NSBitmapImageRep(data: light.tiffRepresentation!)!
        #expect((0..<bitmap.pixelsWide).filter { bitmap.colorAt(x: $0, y: bitmap.pixelsHigh - 10)!.brightnessComponent > 0.9 }.count == bitmap.pixelsWide)
    }

    @Test func theResultIsNeverLargerThanTheSource() throws {
        let file = samples.scan("s.pdf")
        let strong = try compress(file, .strong), again = try compress(URL(fileURLWithPath: strong.files[0]), .light)
        #expect(again.compression!.after <= strong.compression!.after)
        #expect(again.files.isEmpty == (again.compression!.level == nil))
        for level in CompressionLevel.allCases {
            let text = samples.text("t.pdf", pages: 1), result = try compress(text, level).compression!
            #expect(result.after <= result.before)
        }
    }

    @Test func aTextPageIsNeverTurnedIntoAPicture() throws {
        let file = samples.text("a.pdf", pages: 2)
        for level in CompressionLevel.allCases {
            guard let result = try compress(file, level).files.first else { continue }
            #expect(pageText(result, 2) == pageText(file.path, 2))
            #expect(difference(file, URL(fileURLWithPath: result)) == 0)
        }
    }

    /// A file without a picture gets smaller by what it can do without.
    @Test func fontsLoseTheLettersNobodyUses() throws {
        let file = samples.office("office.pdf", [("Fine words 123", "Độc lập - Tự do - Hạnh phúc"), ("Second page", "Cộng hòa xã hội chủ nghĩa Việt Nam")]), again = try samples.plain(file.path)
        #expect(again.count > 700_000)
        for level in CompressionLevel.allCases {
            let outcome = try compress(file, level), result = outcome.files[0]
            #expect(outcome.compression!.after < 60_000, "\(outcome.compression!)")
            for page in 1...2 { #expect(pageText(result, page) == pageText(file.path, page) && difference(file, URL(fileURLWithPath: result), page: page) == 0) }
        }
        let estimate = try samples.runner().run(Job(sources: [Source(path: file.path)], action: .estimate(levels: [.medium]))).estimates![0].bytes
        #expect(abs(estimate - (try compress(file, .medium)).compression!.after) < 2000)
    }

    /// Files put together from others have the same things again and again.
    @Test func whatIsThereTwiceIsKeptOnce() throws {
        var seed: UInt32 = 7
        let noise = (0..<60_000).map { _ in seed = seed &* 1_664_525 &+ 1_013_904_223; return String(format: "%02X", seed >> 24) }.joined() + ">"
        let image = "/Type/XObject/Subtype/Image/Width 200/Height 100/ColorSpace/DeviceRGB/BitsPerComponent 8/Filter/ASCIIHexDecode"
        let pages = (0..<4).flatMap { index in ["<</Type/Page/Parent 2 0 R/Contents \(4 + index * 4) 0 R/Resources<</XObject<</Im \(5 + index * 4) 0 R>>>>>>", Samples.stream("", "q \(100 + index) 0 0 100 50 50 cm /Im Do Q"),
                                                Samples.stream(image + "/SMask \(6 + index * 4) 0 R", noise), Samples.stream("/Type/XObject/Subtype/Image/Width 1/Height 1/ColorSpace/DeviceGray/BitsPerComponent 8/Filter/ASCIIHexDecode", index == 3 ? "80>" : "FF>")] }
        let file = samples.raw("twins.pdf", ["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R 7 0 R 11 0 R 15 0 R]/Count 4/MediaBox[0 0 400 400]>>"] + pages)
        let space = try Workspace(folder: samples.url("space"), qpdf: QPDF(program: Samples.qpdf!)), opened = try space.open(Source(path: file.path), as: "source")
        let tidy = try space.tidied(opened, fileSize(file))
        // The last one has another mask.
        #expect((120_000..<130_000).contains(fileSize(tidy.url)), "\(fileSize(tidy.url)) of \(fileSize(file))")
        for page in 1...4 { #expect(difference(file, tidy.url, page: page) == 0) }
    }

    /// Room for a signature is mostly zeros. The rest of it stays.
    @Test func signaturesLoseTheirPaddingOnly() throws {
        let signature = "3082000A" + "0102030405060708090A"
        let file = samples.raw("signed.pdf", ["<</Type/Catalog/Pages 2 0 R/AcroForm<</Fields[4 0 R]/SigFlags 3>>>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 400 400]>>", "<</Type/Page/Parent 2 0 R/Annots[4 0 R]>>",
                                              "<</Type/Annot/Subtype/Widget/FT/Sig/T(Signature)/Rect[0 0 0 0]/P 3 0 R/V 5 0 R>>", "<</Type/Sig/Filter/Adobe.PPKLite/SubFilter/adbe.pkcs7.detached/ByteRange[0 10 20 30]/Contents<\(signature)\(String(repeating: "0", count: 40_000))>>>"])
        let outcome = try compress(file, .light), bytes = String(decoding: try samples.plain(outcome.files[0]), as: UTF8.self).lowercased()
        #expect(outcome.compression!.after < 3000 && bytes.contains("<\(signature.lowercased())>") && bytes.contains("/byterange"), "\(outcome.compression!)")
    }

    /// A drawing on large paper: 24 million pixels, nearly all of them white.
    @Test func aVeryLargePageTurnsBlackAndWhite() throws {
        let file = samples.url("large.pdf"), context = try #require(CGContext(file as CFURL, mediaBox: nil, nil))
        let pixels = CGContext(data: nil, width: 6000, height: 4000, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        pixels.setFillColor(gray: 1, alpha: 1)
        pixels.fill(CGRect(x: 0, y: 0, width: 6000, height: 4000))
        pixels.setFillColor(gray: 0, alpha: 1)
        pixels.fill(CGRect(x: 5000, y: 200, width: 400, height: 100))
        var box = CGRect(x: 0, y: 0, width: 2160, height: 1440)
        context.beginPage(mediaBox: &box)
        context.draw(pixels.makeImage()!, in: box)
        context.endPage()
        context.closePDF()
        #expect(try compress(file, .blackAndWhite).compression != nil)
    }

    @Test func aRedStampStaysRed() throws {
        let result = try compress(samples.scan("s.pdf", colour: true), .strong).files[0]
        let page = PDFDocument(url: URL(fileURLWithPath: result))!.page(at: 0)!
        let bitmap = NSBitmapImageRep(data: page.thumbnail(of: CGSize(width: 595, height: 842), for: .cropBox).tiffRepresentation!)!
        var red = 0
        for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) { for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
            if let c = bitmap.colorAt(x: x, y: y), c.redComponent > c.greenComponent + 0.3 { red += 1 }
        } }
        #expect(red > 50)
    }

    @Test func theEstimateIsCloseToTheRealSize() throws {
        for (name, pages) in [("short.pdf", 3), ("long.pdf", 20)] {
            let file = samples.scan(name, pages: pages, resolution: 150)
            let estimates = try samples.runner().run(Job(sources: [Source(path: file.path)], action: .estimate(levels: [.medium, .strong]))).estimates!
            #expect(estimates[0].isExact == (pages == 3))
            #expect(estimates[0].pictures.count == pages && estimates[1].pictures.reduce(0, +) < estimates[0].pictures.reduce(0, +))
            for estimate in estimates {
                let real = try compress(file, estimate.level).compression!.after
                #expect(abs(Double(estimate.bytes - real)) < Double(real) * 0.15, "\(name) \(estimate) \(real)")
            }
        }
    }

    @Test func aTargetSizeIsMetOrRefusedWithTheShortfall() throws {
        let file = samples.scan("s.pdf", pages: 3, resolution: 300), runner = samples.runner()
        func fit(_ bytes: Int) throws -> Outcome { try runner.run(Job(sources: [Source(path: file.path)], action: .compressToFit(bytes: bytes))) }
        let medium = try compress(file, .medium).compression!.after
        let met = try fit(medium + 1000)
        #expect(met.compression!.after <= medium + 1000 && met.compression!.level == .medium)
        let missed = try fit(1000)
        #expect(missed.compression!.after > 1000 && missed.compression!.level == .strong && missed.files.count == 1)
        let roomy = try fit(fileSize(file))
        #expect(roomy.files.isEmpty && roomy.compression!.level == nil)
    }
}
