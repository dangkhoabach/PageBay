import AppKit
import PageBayCore
import PDFKit
import Testing
@testable import PageBay

/// Reading, and noting on the pages, with the reader itself in a window
/// nobody sees and with the helper inside the built app.
@MainActor
@Suite(.serialized) struct ReadingTests {
    let folder = Folder(), shelf = FileShelf()
    private static let engine = Engine(name: "reading-tests")

    /// The reader with a document of its own, used like by hand.
    @MainActor
    private final class Desk {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        let stage: Stage, work: Reading, reader: ReaderView
        private let box = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 800))

        init(shelf: FileShelf, engine: Engine) {
            stage = Stage(shelf: shelf)
            work = Reading(shelf: shelf, stage: stage, engine: engine)
            reader = ReaderView(work: work, stage: stage)
            window.isReleasedWhenClosed = false
            window.contentView = box
            for view in [reader, reader.overlay] {
                view.frame = box.bounds
                box.addSubview(view)
            }
            work.reader = reader
        }

        /// What SwiftUI does after every change.
        func refresh() throws { reader.show(try #require(work.paper), tool: work.tool, mode: .singlePageContinuous) }

        private func event(_ kind: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1) throws -> NSEvent {
            let page = try #require(reader.document?.page(at: stage.page - 1)), place = reader.convert(reader.convert(point, from: page), to: nil)
            return try #require(NSEvent.mouseEvent(with: kind, location: place, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
        }

        /// By points of the page in front.
        func pull(_ start: CGPoint, _ end: CGPoint? = nil, clicks: Int = 1) throws {
            reader.mouseDown(with: try event(.leftMouseDown, start, clicks: clicks))
            if let end {
                reader.mouseDragged(with: try event(.leftMouseDragged, CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)))
                reader.mouseDragged(with: try event(.leftMouseDragged, end))
            }
            reader.mouseUp(with: try event(.leftMouseUp, end ?? start))
            try refresh()
        }

        func press(_ code: UInt16, _ key: Int = 0x1B) throws {
            let text = String(UnicodeScalar(key)!)
            reader.keyDown(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)))
            try refresh()
        }

        var notes: [Note] { work.paper?.layout.notes ?? [] }
    }

    private func desk(_ files: [URL]) async throws -> Desk {
        shelf.add(files)
        await shelf.settle(shelf.entries.map(\.id))
        let desk = Desk(shelf: shelf, engine: Self.engine)
        await desk.work.load(try #require(desk.stage.entry))
        try #require(desk.work.paper?.original != nil)
        try desk.refresh()
        return desk
    }

    private func result(of jobs: [WorkQueue.Item]) async throws -> URL {
        let queue = WorkQueue(engine: Self.engine, settings: { Settings() }, trash: { try FileManager.default.removeItem(at: $0) })
        queue.add(jobs)
        for _ in 0..<600 where !queue.open.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        guard case .finished(let result) = try #require(queue.items.first).state else { throw Failure(.toolFailed) }
        return try #require(result.files.first)
    }

    /// How dark a spot of a page is when it is drawn.
    private func ink(_ page: PDFPage, at point: CGPoint) -> (red: Double, blue: Double) {
        let context = CGContext(data: nil, width: 300, height: 400, bitsPerComponent: 8, bytesPerRow: 1200, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 400))
        page.draw(with: .cropBox, to: context)
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self), place = (399 - Int(point.y)) * 1200 + Int(point.x) * 4
        return (Double(bytes[place]) / 255, Double(bytes[place + 2]) / 255)
    }

    // MARK: - Notes

    @Test func shapesAreDrawnMovedAndTakenBack() async throws {
        let desk = try await desk([folder.document("One", pages: 3)])
        desk.work.tool = .box
        try desk.pull(CGPoint(x: 50, y: 100), CGPoint(x: 150, y: 200))
        // It stays in hand, and the tool is put away.
        let box = try #require(desk.notes.first)
        #expect(box.kind == .box && desk.work.chosen == box.id && desk.work.tool == .choose)
        #expect(abs(box.frame.minX - 50) < 1 && abs(box.frame.width - 100) < 1 && abs(box.frame.height - 100) < 1)

        // By its edge to another place, then larger by a corner.
        try desk.pull(CGPoint(x: 50, y: 150), CGPoint(x: 70, y: 160))
        #expect(abs(desk.notes[0].frame.minX - 70) < 1 && abs(desk.notes[0].frame.minY - 110) < 1)
        try desk.pull(CGPoint(x: 170, y: 210), CGPoint(x: 220, y: 230))
        #expect(abs(desk.notes[0].frame.width - 150) < 1 && abs(desk.notes[0].frame.height - 120) < 1)

        // The arrow keys, then away with it, and all the way back.
        try desk.press(123, NSLeftArrowFunctionKey)
        #expect(abs(desk.notes[0].frame.minX - 69) < 1)
        try desk.press(51, NSDeleteCharacter)
        #expect(desk.notes.isEmpty && desk.work.chosen == nil && desk.work.paper?.changes == nil)
        for _ in 0..<5 { desk.work.undo() }
        #expect(desk.notes.isEmpty && !desk.work.canUndo && desk.work.canRedo)
        for _ in 0..<2 { desk.work.redo() }
        #expect(abs(desk.notes[0].frame.minX - 70) < 1)

        // A pull of nothing leaves nothing.
        desk.work.tool = .oval
        try desk.pull(CGPoint(x: 20, y: 20), CGPoint(x: 21, y: 21))
        #expect(desk.notes.count == 1)
    }

    @Test func strokesRightAfterEachOtherAreOneDrawing() async throws {
        let desk = try await desk([folder.document("One", pages: 1)])
        desk.work.tool = .pen
        try desk.pull(CGPoint(x: 50, y: 100), CGPoint(x: 150, y: 120))
        try desk.pull(CGPoint(x: 50, y: 140), CGPoint(x: 150, y: 160))
        guard case .ink(let strokes) = try #require(desk.notes.first).kind else { throw Failure(.toolFailed) }
        #expect(desk.notes.count == 1 && strokes.count == 2 && desk.work.tool == .pen)
        desk.work.undo()
        guard case .ink(let left) = try #require(desk.notes.first).kind else { throw Failure(.toolFailed) }
        #expect(left.count == 1)
    }

    /// What is on the page is what goes into the file, and there the words stay
    /// readable under a highlight.
    @Test func whatIsNotedIsInTheFile() async throws {
        let desk = try await desk([folder.document("Một", pages: 2)]), work = desk.work, page = try #require(desk.reader.document?.page(at: 0))
        desk.reader.currentSelection = page.selection(for: CGRect(x: 10, y: 345, width: 120, height: 20))
        desk.reader.markSelection(.highlight)
        work.tool = .text
        try desk.pull(CGPoint(x: 50, y: 200))
        let writer = try #require(desk.window.firstResponder as? ReaderOverlay.Writer)
        writer.insertText("Đã xem", replacementRange: writer.selectedRange())
        #expect(desk.reader.overlay.isWriting && desk.notes.count == 1)
        desk.reader.overlay.commit()
        work.stamp = StampChoice(words: "ĐÃ DUYỆT", ink: StampChoice.green)
        work.tool = .stamp
        try desk.pull(CGPoint(x: 200, y: 100))
        #expect(desk.notes.count == 3 && work.isUnsaved)

        // Drawn with the page: yellow under the words, and white beside them.
        let marked = try #require(desk.notes[0].quads?.first).bounds
        #expect(ink(page, at: CGPoint(x: marked.minX + 1, y: marked.minY + 1.5)).blue < 0.6)
        #expect(ink(page, at: CGPoint(x: marked.minX + 1, y: marked.minY + 1.5)).red > 0.9)
        #expect(ink(page, at: CGPoint(x: 280, y: 380)).blue == 1)

        let file = try await result(of: work.jobs()), saved = try #require(PDFDocument(url: file)), first = try #require(saved.page(at: 0))
        work.markDelivered()
        #expect(!work.isUnsaved && file.lastPathComponent != "Một.pdf")
        #expect(Set(first.annotations.compactMap(\.type)) == ["Highlight", "FreeText", "Stamp"])
        #expect(first.annotations.contains { $0.contents == "Đã xem" })
        for point in [CGPoint(x: marked.minX + 1, y: marked.minY + 1.5), CGPoint(x: 200, y: 100), CGPoint(x: 280, y: 380)] {
            let (here, there) = (ink(page, at: point), ink(first, at: point))
            #expect(abs(here.red - there.red) < 0.06 && abs(here.blue - there.blue) < 0.06, "\(point)")
        }

        // Opened again they can be changed and taken away.
        let again = try await self.desk([file])
        let reopened = Desk(shelf: shelf, engine: Self.engine)
        reopened.stage.show(shelf.entries.last!.id)
        await reopened.work.load(shelf.entries.last!)
        try reopened.refresh()
        #expect(reopened.notes.map(\.words).contains("Đã xem") && reopened.work.paper?.changes == nil)
        let text = try #require(reopened.notes.first { $0.words == "Đã xem" })
        reopened.work.remove([text.id])
        try reopened.refresh()
        #expect(reopened.work.paper?.changes?.removed == [text.id])
        _ = again
        let without = try await result(of: reopened.work.jobs())
        #expect(PDFDocument(url: without)?.page(at: 0)?.annotations.compactMap(\.type).sorted() == ["Highlight", "Stamp"])
    }

    @Test func notesCanBeReadWithoutTheDocument() async throws {
        let desk = try await desk([folder.document("One", pages: 2)])
        let page = try #require(desk.reader.document?.page(at: 1)), words = try #require(page.selection(for: CGRect(x: 10, y: 345, width: 60, height: 20))?.string)
        desk.reader.currentSelection = page.selection(for: CGRect(x: 10, y: 345, width: 60, height: 20))
        desk.reader.markSelection(.underline)
        var note = Note(page: 1, kind: .sticker, frame: CGRect(x: 10, y: 10, width: 20, height: 20))
        note.words = "Ask about this\nand that"
        desk.work.put(note)
        let report = Reading.report(try #require(desk.work.paper), name: "One.pdf")
        #expect(report.hasPrefix("One.pdf\n\n") && report.contains("  Ask about this\n  and that") && report.contains("“\(words.trimmingCharacters(in: .whitespaces))”"))
    }

    @Test func printedWithTheNotesOrWithout() async throws {
        let desk = try await desk([folder.document("One", pages: 1)])
        desk.work.put(Note(page: 1, kind: .box, frame: CGRect(x: 50, y: 50, width: 200, height: 200), ink: [1, 0, 0], fill: [1, 0, 0]))
        try desk.refresh()
        for withNotes in [true, false] {
            let file = folder.url.appendingPathComponent("printed-\(withNotes).pdf"), info = NSPrintInfo()
            info.jobDisposition = .save
            info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = file
            let paper = try #require(desk.work.paper), job = try #require(Printing.operation(for: paper, withNotes: withNotes, info: info))
            (job.showsPrintPanel, job.showsProgressPanel) = (false, false)
            #expect(job.run())
            let page = try #require(PDFDocument(url: file)?.page(at: 0)), box = page.bounds(for: .mediaBox)
            let image = page.thumbnail(of: NSSize(width: 200, height: 200 * box.height / box.width), for: .mediaBox), bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            var red = 0
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 4) { for y in stride(from: 0, to: bitmap.pixelsHigh, by: 4) { if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.redComponent > 0.8, color.blueComponent < 0.3 { red += 1 } } }
            #expect((red > 20) == withNotes)
        }
    }

    // MARK: - The outline

    @Test func entriesOfTheOutlineAreMovedAbout() throws {
        var outline = ["A", "B", "C"].map { OutlineItem(title: $0, page: 1) }
        let ids = outline.map(\.id)
        func plan(_ items: [OutlineItem]) -> String { items.map { $0.title + ($0.kids.isEmpty ? "" : "(" + plan($0.kids) + ")") }.joined() }
        outline.indent(ids[1])
        outline.indent(ids[2])
        #expect(plan(outline) == "A(BC)")
        outline.move(ids[2], by: -1)
        #expect(plan(outline) == "A(CB)")
        outline.move(ids[2], by: -1)
        outline.outdent(ids[1])
        #expect(plan(outline) == "A(C)B")
        outline.outdent(ids[0])
        let isIn = outline.insert(OutlineItem(title: "D", page: 2), after: ids[2])
        #expect(isIn && plan(outline) == "A(CD)B")
        let taken = outline.take(ids[0])
        #expect(taken?.kids.count == 2 && plan(outline) == "B")
    }

    // MARK: - Finding the way

    @Test func wordsAreFoundWithoutTheirAccents() async throws {
        shelf.add([folder.document("Hợp đồng", pages: 45)])
        await shelf.settle(shelf.entries.map(\.id))
        let search = DocumentSearch()
        func find(_ words: String, from page: Int = 1) async throws {
            search.words = words
            search.search(shelf.entries[0], from: page)
            for _ in 0..<200 where search.progress != nil { try await Task.sleep(for: .milliseconds(20)) }
        }
        try await find("hop dong", from: 30)
        #expect(search.matches.count == 45 && search.current?.page == 30 && search.current?.words == "Hợp đồng")
        for _ in 0..<16 { search.step(forward: true) }
        #expect(search.current?.page == 1)
        search.step(forward: false)
        #expect(search.current?.page == 45)
        try await find("hộp đồng")
        #expect(search.matches.isEmpty && search.current == nil)
        try await find("page 4")
        #expect(search.matches.count == 7)
        search.wholeWords = true
        try await find("page 4")
        #expect(search.matches.map(\.page) == [4])
    }

    @Test func readingGoesOnWhereItStopped() async throws {
        let defaults = try #require(UserDefaults(suiteName: "PageBayAppTests.pages"))
        defer { defaults.removePersistentDomain(forName: "PageBayAppTests.pages") }
        let file = folder.document("Long", pages: 9)
        shelf.add([file])
        await shelf.settle(shelf.entries.map(\.id))
        LastPages(defaults: defaults).keep(shelf.entries[0], page: 7)
        #expect(defaults.stringArray(forKey: "lastPages")?.first?.contains("Long") == false)
        let stage = Stage(shelf: shelf), pages = LastPages(defaults: defaults)
        pages.restore(shelf.entries[0], on: stage)
        #expect(stage.page == 7)
        stage.turn(to: 1)
        pages.restore(shelf.entries[0], on: stage)
        #expect(stage.page == 1)
    }

    @Test func sentencesGoOnOverTheEndOfALine() {
        let text = "Điều 1. Phạm vi điều chỉnh\nThông tư này quy định\nviệc nộp thuế. Người nộp thuế\nký tên.\n..........................\n"
        let found = Aloud.sentences(in: text)
        #expect(found.contains { $0.words == "Thông tư này quy định việc nộp thuế." } && found.last?.words == "Người nộp thuế ký tên.")
        // Each is where it says it is.
        #expect(found.allSatisfy { (text as NSString).substring(with: $0.range).split(whereSeparator: \.isWhitespace).joined(separator: " ").hasPrefix(String($0.words.prefix(8))) })
        #expect(Aloud.sentences(in: "\n \n").isEmpty)
    }

    @Test func aScanFromAPhoneBecomesAFile() async throws {
        let made = folder.document("nguồn", pages: 1), place = folder.url.appendingPathComponent("to")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        for name in ["Scan.pdf", "Scan 2.pdf"] {
            let provider = try #require(NSItemProvider(contentsOf: made))
            #expect(await Scans.keep(provider, as: "Scan", in: place)?.lastPathComponent == name)
        }
        #expect(await Scans.keep(NSItemProvider(object: "words" as NSString), as: "Scan", in: place) == nil)
    }
}
