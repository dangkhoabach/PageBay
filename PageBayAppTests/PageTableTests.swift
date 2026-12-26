import AppKit
import PageBayCore
import Testing
@testable import PageBay

/// A small document in a folder of its own, gone with the test.
@MainActor
final class Folder {
    let url: URL

    init() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("PageBayAppTests-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    /// Each page says "<name> page <number>" and holds enough words to count as text.
    func document(_ name: String, pages: Int) -> URL {
        let file = url.appendingPathComponent(name + ".pdf")
        let context = CGContext(file as CFURL, mediaBox: nil, nil)!
        for number in 1...pages {
            var box = CGRect(x: 0, y: 0, width: 300, height: 400)
            context.beginPage(mediaBox: &box)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            ("\(name) page \(number), with a line that is long enough" as NSString).draw(at: CGPoint(x: 20, y: 350))
            context.endPage()
        }
        context.closePDF()
        return file
    }

    func fax(_ name: String, pages: Int) -> URL {
        let file = url.appendingPathComponent(name + ".tiff"), target = CGImageDestinationCreateWithURL(file as CFURL, "public.tiff" as CFString, pages, nil)!
        for page in 1...pages {
            let context = CGContext(data: nil, width: 40 * page, height: 60, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
            CGImageDestinationAddImage(target, context.makeImage()!, nil)
        }
        CGImageDestinationFinalize(target)
        return file
    }

    var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).map(\.precomposedStringWithCanonicalMapping).sorted() }
}

@MainActor
@Suite struct PageTableTests {
    let folder = Folder()
    let table = PageTable()

    /// "A1" is page 1 of the first file.
    private var order: String {
        table.pages.map { page in (page.file == table.files.first?.id ? "A" : "B") + "\(page.number)" }.joined(separator: " ")
    }

    private func ids(_ places: Int...) -> Set<UUID> { Set(places.map { table.pages[$0].id }) }

    private func fill() async { await table.add([folder.document("One", pages: 4), folder.document("Two", pages: 2)]) }

    @Test func pagesMoveTogetherAndKeepTheirOrder() async {
        await fill()
        #expect(order == "A1 A2 A3 A4 B1 B2")
        table.move(ids(0, 5), before: table.pages[3].id)
        #expect(order == "A2 A3 A1 B2 A4 B1")
        // Dropped on one of the moved pages themselves.
        table.move(ids(1, 2), before: table.pages[1].id)
        #expect(order == "A2 A3 A1 B2 A4 B1")
        table.move(ids(0), before: nil)
        #expect(order == "A3 A1 B2 A4 B1 A2")
    }

    @Test func everyStepCanBeUndoneAndDoneAgain() async {
        await fill()
        table.turn(ids(0))
        table.remove(ids(1, 2))
        table.nudge(ids(0), forward: true)
        #expect(order == "A4 A1 B1 B2")
        table.undo()
        table.undo()
        #expect(order == "A1 A2 A3 A4 B1 B2" && table.pages[0].turn == 90)
        table.undo()
        #expect(table.pages[0].turn == 0)
        table.redo()
        table.redo()
        table.redo()
        #expect(order == "A4 A1 B1 B2" && !table.canRedo)
        table.undo()
        table.turn(ids(0), by: -90)
        #expect(!table.canRedo && table.pages[0].turn == 0)
        for _ in 0..<9 { table.undo() }
        #expect(table.pages.isEmpty && !table.canUndo)
    }

    @Test func nudgingStopsAtBothEnds() async {
        await fill()
        table.nudge(ids(0, 1), forward: false)
        #expect(order == "A1 A2 A3 A4 B1 B2")
        table.nudge(ids(4, 5), forward: true)
        #expect(order == "A1 A2 A3 A4 B1 B2")
        table.nudge(ids(4), forward: true)
        #expect(order == "A1 A2 A3 A4 B2 B1")
        table.nudge(ids(4), forward: false)
        #expect(order == "A1 A2 A3 B2 A4 B1")
    }

    @Test func whatIsChosenStaysChosenUntilItIsGone() async {
        await fill()
        let pages = table.pages.map(\.id)
        table.select([pages[1], pages[3]])
        table.move([pages[3]], before: pages[0])
        #expect(table.chosen.map(\.id) == [pages[3], pages[1]])
        table.remove([pages[3], pages[1]])
        // The next page, so that Delete can go on.
        #expect(table.selection == [pages[2]])
        table.selectAll()
        #expect(table.selection.count == 4)
    }

    @Test func onlyAnOrderOfOnesOwnIsWorthAWarning() async {
        await fill()
        #expect(!table.hasUnsavedOrder)
        table.move(ids(0), before: nil)
        #expect(table.hasUnsavedOrder)
        table.markSaved()
        #expect(!table.hasUnsavedOrder)
        table.turn(ids(0))
        #expect(table.hasUnsavedOrder)
    }

    @Test func filesDroppedBetweenPagesStayThere() async {
        await fill()
        await table.add([folder.document("Three", pages: 1)], before: table.pages[2].id)
        #expect(table.pages.map(\.number) == [1, 2, 1, 3, 4, 1, 2] && table.pages[2].file == table.files[2].id)
    }

    @Test func savingNamesOnlyTheFilesInUse() async throws {
        await fill()
        table.removeFile(table.files[0].id)
        table.turn(ids(1))
        let (sources, action) = table.job(for: table.pages)
        #expect(sources.map(\.path) == [folder.url.appendingPathComponent("Two.pdf").path])
        #expect(action == .assemble(pages: [PagePick(source: 0, page: 1), PagePick(source: 0, page: 2, turn: 90)]))
    }

    @Test func eachDocumentHasItsPartOfTheOutline() async throws {
        await fill()
        guard case .assemble(_, let titles) = table.job(for: table.pages).action else { Issue.record("not put together"); return }
        #expect(titles == ["One", "Two"])
    }

    @Test func aBrokenFileDoesNotKeepTheOthersOut() async throws {
        let broken = folder.url.appendingPathComponent("broken.pdf")
        try Data("%PDF-1.4 nothing".utf8).write(to: broken)
        await table.add([broken, folder.document("One", pages: 2)])
        #expect(table.pages.count == 2)
        #expect(table.problems.map(\.failure.code) == [.damaged])
    }
}
