import AppKit
import PageBayCore
import PDFKit
import Testing
@testable import PageBay

/// Pictures moved, turned, added and taken away on the page.
@MainActor
@Suite(.serialized) struct PictureTests {
    let folder = Folder(), shelf = FileShelf()
    private static let engine = Engine(name: "picture-tests")
    private var white: CGImage? { CGContext(data: nil, width: 8, height: 10, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)?.makeImage() }

    /// A page of 400 by 500 with words over the middle of a large blue
    /// picture, and a small red one.
    private func paper() -> URL {
        let file = folder.url.appendingPathComponent("Ảnh.pdf"), context = CGContext(file as CFURL, mediaBox: nil, nil)!
        var box = CGRect(x: 0, y: 0, width: 400, height: 500)
        context.beginPage(mediaBox: &box)
        context.draw(Self.picture(200, 100, [0.2, 0.3, 0.8]), in: CGRect(x: 100, y: 300, width: 200, height: 100))
        context.draw(Self.picture(50, 50, [0.8, 0.1, 0.1]), in: CGRect(x: 40, y: 100, width: 50, height: 50))
        context.textPosition = CGPoint(x: 180, y: 345)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Trong ảnh", attributes: [.font: NSFont(name: "Helvetica", size: 12)!])), context)
        context.endPage()
        context.closePDF()
        return file
    }

    private static func picture(_ width: Int, _ height: Int, _ color: [CGFloat]) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: color[0], green: color[1], blue: color[2], alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    private func refresh(_ canvas: EditCanvas, _ work: TextEditing, _ entry: FileShelf.Entry) {
        work.canvas = canvas
        canvas.show(work.version(of: entry, page: 1), key: AnyHashable(1), isBusy: work.isBusy, writesAnywhere: work.writesAnywhere)
        canvas.onEdit = { work.change($0, on: entry, page: 1) }
        canvas.onPictures = { work.change($0, on: entry, page: 1) }
        canvas.onPicture = { work.picture = $0 }
        canvas.filesOfPictures = { work.files(of: $0) }
    }

    private func seen(_ canvas: EditCanvas, _ work: TextEditing, _ entry: FileShelf.Entry) async {
        await work.settle()
        refresh(canvas, work, entry)
        canvas.image = white
        refresh(canvas, work, entry)
    }

    private func color(_ file: URL, _ x: Double, _ y: Double) throws -> NSColor {
        let page = try #require(PDFDocument(url: file)?.page(at: 0)), image = page.thumbnail(of: NSSize(width: 400, height: 500), for: .cropBox)
        let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        return try #require(bitmap.colorAt(x: Int(x * Double(bitmap.pixelsWide)), y: Int((1 - y) * Double(bitmap.pixelsHigh)))?.usingColorSpace(.sRGB))
    }

    @Test func picturesAreMovedTurnedAddedAndTakenAway() async throws {
        shelf.add([paper()])
        await shelf.settle(shelf.entries.map(\.id))
        let entry = try #require(shelf.ready.first), stage = Stage(shelf: shelf), work = TextEditing(shelf: shelf, stage: stage, engine: Self.engine)
        let canvas = EditCanvas(), hand = MarksTests.Hand(canvas)
        await work.load(entry, page: 1)
        refresh(canvas, work, entry)
        #expect(work.version(of: entry, page: 1)?.pictures.count == 2)

        // Words in a picture are words, beside them it is the picture.
        hand.click(0.5, 0.697)
        #expect(canvas.writer != nil && work.picture == nil)
        canvas.writer?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        hand.click(0.3, 0.77)
        #expect(canvas.writer == nil && work.picture?.pixels == CGSize(width: 200, height: 100) && !work.isBusy)

        // Dragged down, then made half as large by its upper right corner.
        hand.drag(from: (0.3, 0.77), to: (0.35, 0.47))
        await seen(canvas, work, entry)
        var place = try #require(work.picture?.placement)
        #expect(abs(place.center.x - 0.55) < 0.005 && abs(place.center.y - 0.4) < 0.005 && work.changes(of: entry).map(\.count) == [1])
        hand.drag(from: (0.8, 0.5), to: (0.55, 0.4))
        await seen(canvas, work, entry)
        place = try #require(work.picture?.placement)
        #expect(abs(place.size.width - 0.25) < 0.01 && abs(place.size.height - 0.1) < 0.01 && abs(place.center.x - 0.425) < 0.01)

        // A quarter to the left, and moved by the keys.
        canvas.hand.change { $0.angle += 90 }
        await seen(canvas, work, entry)
        place = try #require(work.picture?.placement)
        #expect(abs(place.size.width * 400 - 50) < 1 && abs(place.size.height * 500 - 100) < 1)
        hand.press(NSRightArrowFunctionKey, 124)
        #expect(canvas.hand.held != nil && !work.isBusy)
        await seen(canvas, work, entry)
        #expect(work.changes(of: entry).map(\.count) == [4])

        // Gone, back, and gone for good.
        hand.click(0.16, 0.25)
        #expect(work.picture?.pixels == CGSize(width: 50, height: 50))
        hand.press(NSDeleteCharacter, 51)
        await seen(canvas, work, entry)
        #expect(work.version(of: entry, page: 1)?.pictures.count == 1 && work.picture == nil)
        work.undo()
        refresh(canvas, work, entry)
        #expect(work.version(of: entry, page: 1)?.pictures.count == 2)
        work.redo()
        await seen(canvas, work, entry)

        // One from the clipboard, which is chosen at once.
        let board = NSPasteboard(name: .init("PageBayPictureTests"))
        board.clearContents()
        board.setData(NSBitmapImageRep(cgImage: Self.picture(300, 150, [0.1, 0.7, 0.2])).representation(using: .png, properties: [:]), forType: .png)
        canvas.hand.add(try #require(work.files(of: board)), at: CGPoint(x: 0.7, y: 0.85))
        await seen(canvas, work, entry)
        #expect(work.picture?.pixels == CGSize(width: 300, height: 150) && abs((work.picture?.placement.center.y ?? 0) - 0.85) < 0.01)

        // A document on it is none for the page.
        board.clearContents()
        board.writeObjects([paper() as NSURL])
        #expect(work.files(of: board) == nil)

        // The result is what was seen.
        let queue = WorkQueue(engine: Self.engine, settings: { Settings() }, trash: { _ in })
        queue.add(work.jobs())
        for _ in 0..<600 where !queue.open.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
        guard case .finished(let result) = queue.items[0].state, let file = result.files.first else { Issue.record("\(queue.items[0].state)"); return }
        let green = try color(file, 0.7, 0.85), red = try color(file, 0.16, 0.25), blue = try color(file, place.center.x, place.center.y), empty = try color(file, 0.3, 0.77)
        #expect(green.greenComponent > 0.6 && green.redComponent < 0.4)
        #expect(red.greenComponent > 0.95 && empty.redComponent > 0.95)
        #expect(blue.blueComponent > 0.6 && blue.redComponent < 0.4)
        #expect(PDFDocument(url: file)?.page(at: 0)?.string?.contains("Trong ảnh") == true)
    }
}
