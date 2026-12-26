import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import PageBayCore

@Suite struct PictureTests {
    let samples = Samples()

    private func pictures(_ path: String, _ page: Int = 1) throws -> [PictureBlock] {
        try #require(try samples.runner().run(Job(sources: [Source(path: path)], action: .pictures(page: page))).pictures)
    }

    private func edit(_ file: URL, _ edits: [PictureEdit]) throws -> String {
        try samples.runner().run(Job(sources: [Source(path: file.path)], action: .editPictures(edits))).files[0]
    }

    private func change(_ block: PictureBlock, page: Int = 1, file: String? = nil, order: PictureEdit.Order = .kept, _ change: (inout PicturePlacement) -> Void = { _ in }) -> PictureEdit {
        var placement = block.placement
        change(&placement)
        return PictureEdit(page: page, picture: block.id, before: block.placement, placement: placement, file: file, order: order)
    }

    /// Red, green, blue and white quarters, from the lower left one to the
    /// right and up, 100 points wide at 100, 100 of a page of 400: below a
    /// black line and over a yellow ground, with a word before and after.
    private static let quarters = "FF0000 00FF00 0000FF FFFFFF"
    private static let image = "/Type/XObject/Subtype/Image/Width 2/Height 2/ColorSpace/DeviceRGB/BitsPerComponent 8/Filter/ASCIIHexDecode"
    private static let pixels = "0000FFFFFFFFFF000000FF00>"

    private func page(_ content: String, name: String = "p.pdf", rotation: Int = 0, form: String? = nil, formFacts: String = "/BBox[0 0 400 400]", pages: Int = 1) -> URL {
        let kids = (0..<pages).map { "\(7 + $0) 0 R" }.joined(separator: " ")
        return samples.raw(name, ["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[\(kids)]/Count \(pages)/MediaBox[0 0 400 400]/Rotate \(rotation)>>",
                                  "<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>", Samples.stream(Self.image, Self.pixels), Samples.stream("/Type/XObject/Subtype/Form/Resources<</Font<</F 3 0 R>>/XObject<</Im 4 0 R>>>>" + formFacts, form ?? ""),
                                  Samples.stream("", content)] + (0..<pages).map { _ in "<</Type/Page/Parent 2 0 R/Contents 6 0 R/Resources<</Font<</F 3 0 R>>/XObject<<\(form == nil ? "/Im 4 0 R" : "/Fm 5 0 R")>>>>>>" })
    }

    private static let plain = "1 1 0 rg 50 50 200 200 re f BT /F 12 Tf 0 g 20 370 Td (Before) Tj ET q 100 0 0 100 100 100 cm /Im Do Q 0 g 90 120 120 10 re f BT /F 12 Tf 20 20 Td (After) Tj ET"
    private let red = [255, 0, 0], green = [0, 255, 0], blue = [0, 0, 255], white = [255, 255, 255], yellow = [255, 255, 0], black = [0, 0, 0]

    @Test(arguments: [0, 90, 180, 270]) func aPictureIsFoundWhereOneSeesIt(rotation: Int) throws {
        let found = try pictures(page(Self.plain, rotation: rotation).path)
        let center = [0: CGPoint(x: 0.375, y: 0.375), 90: CGPoint(x: 0.375, y: 0.625), 180: CGPoint(x: 0.625, y: 0.625), 270: CGPoint(x: 0.625, y: 0.375)][rotation]!
        #expect(found.count == 1 && found[0].placement.isClose(to: PicturePlacement(center: center, size: CGSize(width: 0.25, height: 0.25))), "\(found)")
        #expect(found[0].pixels == CGSize(width: 2, height: 2) && !found[0].fillsPage && !found[0].isLocked)
    }

    /// Wherever it is drawn from, it moves alone and stays between what was
    /// drawn before and after it.
    @Test(arguments: [
        ("plain", plain, nil),
        ("cut", "1 1 0 rg 50 50 200 200 re f q 90 90 120 120 re W n 100 0 0 100 100 100 cm /Im Do Q 0 g 90 120 120 10 re f", nil),
        ("no q", "0.5 0 0 0.5 0 0 cm 2 w 1 1 0 rg 100 100 400 400 re f 200 0 0 200 200 200 cm /Im Do 0.005 0 0 0.005 -1 -1 cm 0 g 180 240 240 20 re f", nil),
        ("inline", "1 1 0 rg 50 50 200 200 re f q 100 0 0 100 100 100 cm BI /W 2 /H 2 /CS /RGB /BPC 8 /F /AHx ID \(pixels) EI Q 0 g 90 120 120 10 re f", nil),
        ("in a drawing", "1 1 0 rg q 1 0 0 1 10 10 cm /Fm Do Q", "40 40 200 200 re f q 100 0 0 100 90 90 cm /Im Do Q 0 g 80 110 120 10 re f"),
        ("too many Q", "Q Q 1 1 0 rg 50 50 200 200 re f Q q 100 0 0 100 100 100 cm /Im Do Q Q 0 g 90 120 120 10 re f", nil),
    ] as [(String, String, String?)]) func itMovesAloneAndKeepsItsLevel(name: String, content: String, form: String?) throws {
        let file = page(content, form: form), block = try pictures(file.path)[0]
        #expect(block.placement.isClose(to: PicturePlacement(center: CGPoint(x: 0.375, y: 0.375), size: CGSize(width: 0.25, height: 0.25))))
        let same = try edit(file, [change(block)])
        #expect(difference(file, URL(fileURLWithPath: same)) == 0)
        // Down to the left, half over the edge of the yellow ground.
        let moved = Drawn(try edit(file, [change(block) { $0.center = CGPoint(x: 0.125, y: 0.375) }]))
        #expect(moved.color(0.02, 0.27) == red && moved.color(0.22, 0.27) == green && moved.color(0.02, 0.45) == blue && moved.color(0.22, 0.45) == white, "\(name)")
        // What it covered shows, and the line is still over it.
        #expect(moved.color(0.3, 0.3) == yellow && moved.color(0.24, 0.3125) == black && moved.color(0.5, 0.3125) == black && moved.color(0.2, 0.3125) == green, "\(name)")
        // Twice in a row comes to the same place.
        let first = try edit(file, [change(block) { $0.center.x = 0.6 }]), second = try edit(URL(fileURLWithPath: first), [change(try pictures(first)[0]) { $0.center.x = 0.125 }])
        #expect(Drawn(second).color(0.02, 0.27) == red && Drawn(second).color(0.3, 0.3) == yellow, "\(name)")
    }

    @Test(arguments: [0, 90]) func itTurnsFlipsAndGrows(rotation: Int) throws {
        let file = page(Self.plain.replacingOccurrences(of: "0 g 90 120 120 10 re f", with: ""), rotation: rotation), block = try pictures(file.path)[0], at = block.placement.center
        func colors(_ result: String, _ x: Double, _ y: Double) -> [[Int]] { let drawn = Drawn(result); return [(-x, -y), (x, -y), (x, y), (-x, y)].map { drawn.color(at.x + $0.0, at.y + $0.1) } }
        let before = colors(file.path, 0.06, 0.06)
        #expect(Set(before).count == 4)
        #expect(colors(try edit(file, [change(block) { $0.angle = 90 }]), 0.06, 0.06) == [before[3], before[0], before[1], before[2]])
        #expect(colors(try edit(file, [change(block) { $0.isFlipped = true }]), 0.06, 0.06) == [before[1], before[0], before[3], before[2]])
        #expect(colors(try edit(file, [change(block) { $0.size = CGSize(width: 0.5, height: 0.1) }]), 0.2, 0.03) == before)
        let turned = try pictures(try edit(file, [change(block) { $0.angle = 30 }]))[0].placement
        #expect(abs(turned.angle - 30) < 0.01 && abs(turned.size.width - 0.25) < 0.001)
    }

    @Test func itGoesToTheFrontAndToTheBack() throws {
        let file = page(Self.plain), block = try pictures(file.path)[0]
        let front = Drawn(try edit(file, [change(block, order: .front)])), back = Drawn(try edit(file, [change(block, order: .back) { $0.center.x = 0.125 }]))
        #expect(front.color(0.3, 0.3125) == red && back.color(0.2, 0.3) == yellow && back.color(0.05, 0.27) == red)
    }

    /// Nothing of it is left in the file either.
    @Test(arguments: [nil, "q 100 0 0 100 100 100 cm /Im Do Q BT /F 12 Tf 20 20 Td (Inside) Tj ET"] as [String?]) func aPictureCanBeTakenAway(form: String?) throws {
        let file = page(form == nil ? Self.plain : "BT /F 12 Tf 20 370 Td (Before) Tj ET /Fm Do", form: form), result = try edit(file, [PictureEdit(page: 1, picture: 0, before: try pictures(file.path)[0].placement, placement: nil)])
        #expect(try pictures(result).isEmpty && pageText(result).contains("Before") && pageText(result).contains(form == nil ? "After" : "Inside"))
        #expect(try samples.plain(result).range(of: Data([0, 0, 255, 255, 255, 255, 255, 0, 0])) == nil)
    }

    @Test func itsPlaceCanBeGivenToAnotherAndNewOnesCome() throws {
        let file = page(Self.plain, pages: 2), block = try pictures(file.path)[0]
        // Wide, and red in the upper left corner once it is upright.
        let photo = samples.photo("p.jpg", type: .jpeg, width: 100, height: 200, orientation: 6)
        let clear = samples.url("c.png"), context = CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 40))
        let target = CGImageDestinationCreateWithURL(clear as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(target, context.makeImage()!, nil)
        CGImageDestinationFinalize(target)
        let result = try edit(file, [change(block, file: photo.path), PictureEdit(page: 2, picture: nil, placement: PicturePlacement(center: CGPoint(x: 0.5, y: 0.375), size: CGSize(width: 0.2, height: 0.1)), file: clear.path)])
        let one = Drawn(result), two = Drawn(result, 2), after = try pictures(result)
        #expect(after.count == 1 && after[0].placement.isClose(to: PicturePlacement(center: block.placement.center, size: CGSize(width: 0.25, height: 0.125))) && after[0].pixels == CGSize(width: 100, height: 200))
        // The corner that was stored in the upper left is in the upper right.
        #expect(zip(one.color(0.48, 0.42), red).allSatisfy { abs($0 - $1) < 30 } && one.color(0.27, 0.42) == white && one.color(0.27, 0.27) == yellow)
        #expect(one.color(0.375, 0.32) == black && two.color(0.48, 0.375) == blue && two.color(0.52, 0.375) == yellow)
        #expect(try pictures(result, 2).count == 2 && pageText(result, 2).contains("After"))
        // The photo's own bytes.
        let own = try Data(contentsOf: photo), scan = own[own.range(of: Data([0xFF, 0xDA]))!.lowerBound...]
        #expect(try samples.plain(result).range(of: scan) != nil)
    }

    @Test func whatOnlyLooksLikeAChangeIsRefused() throws {
        let file = page(Self.plain), block = try pictures(file.path)[0]
        var other = change(block)
        other.before?.center.x += 0.1
        #expect(throws: Failure(.nothingSelected)) { try edit(file, []) }
        #expect(throws: Failure(.badRange, "the page has other pictures now")) { try edit(file, [other]) }
        #expect(throws: Failure(.badRange, "two edits of one picture")) { try edit(file, [change(block), change(block)]) }
        #expect(throws: Failure(.notAnImage)) { try edit(file, [change(block, file: file.path)]) }
        #expect(throws: Failure(.badRange)) { try edit(file, [change(block, page: 2)]) }
    }

    @Test func scansAndHalvesOfPicturesAreTold() throws {
        #expect(try pictures(samples.scan("s.pdf").path).map(\.fillsPage) == [true])
        // Cut by a frame: one sees and gets the left half.
        let half = page("q 100 100 50 100 re W n 100 0 0 100 100 100 cm /Im Do Q"), block = try pictures(half.path)[0]
        #expect(block.placement.isClose(to: PicturePlacement(center: CGPoint(x: 0.3125, y: 0.375), size: CGSize(width: 0.125, height: 0.25))))
        let moved = Drawn(try edit(half, [change(block) { $0.center.x += 0.5 }]))
        #expect(moved.color(0.8, 0.3) == red && moved.ink(CGRect(x: 0.9, y: 0.2, width: 0.1, height: 0.4)) == 0 && moved.ink(CGRect(x: 0, y: 0, width: 0.74, height: 1)) == 0)
    }
}
