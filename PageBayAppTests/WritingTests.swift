import AppKit
import PageBayCore
import PDFKit
import Testing
@testable import PageBay

/// Forms filled in and paragraphs changed on the page, with a mouse and keys
/// and with the helpers inside the built app.
@MainActor
@Suite(.serialized) struct WritingTests {
    let folder = Folder(), shelf = FileShelf()
    private static let engine = Engine(name: "writing-tests")
    private var queue: WorkQueue { WorkQueue(engine: Self.engine, settings: { Settings() }, trash: { try FileManager.default.removeItem(at: $0) }) }

    private func open(_ urls: [URL]) async throws -> [FileShelf.Entry] {
        shelf.add(urls)
        await shelf.settle(shelf.entries.map(\.id))
        try #require(shelf.ready.count == urls.count)
        return shelf.entries
    }

    private func results(of jobs: [WorkQueue.Item]) async throws -> [URL] {
        let queue = queue
        queue.add(jobs)
        for _ in 0..<600 where !queue.open.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        return try queue.items.flatMap { item in
            guard case .finished(let result) = item.state else {
                Issue.record("\(item.state)")
                throw Failure(.toolFailed)
            }
            return result.files
        }
    }

    private var picture: CGImage? { CGContext(data: nil, width: 8, height: 10, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)?.makeImage() }

    // MARK: - Forms

    /// Name, a code of five signs and a tick on page 1, a city and notes on 2.
    private func paper() -> URL {
        let document = PDFDocument(url: folder.document("Đơn", pages: 2))!, file = folder.url.appendingPathComponent("Mẫu.pdf")
        func box(_ name: String, _ kind: PDFAnnotationWidgetSubtype, _ frame: CGRect, page: Int, _ more: (PDFAnnotation) -> Void = { _ in }) {
            let widget = PDFAnnotation(bounds: frame, forType: .widget, withProperties: nil)
            (widget.widgetFieldType, widget.fieldName) = (kind, name)
            more(widget)
            document.page(at: page)!.addAnnotation(widget)
        }
        box("name", .text, CGRect(x: 30, y: 300, width: 200, height: 20), page: 0)
        box("code", .text, CGRect(x: 30, y: 250, width: 100, height: 20), page: 0) { $0.maximumLength = 5 }
        box("agree", .button, CGRect(x: 30, y: 200, width: 15, height: 15), page: 0) { ($0.widgetControlType, $0.buttonWidgetStateString) = (.checkBoxControl, "Yes") }
        box("city", .choice, CGRect(x: 30, y: 300, width: 100, height: 20), page: 1) { ($0.isListChoice, $0.choices) = (false, ["Hà Nội", "Huế"]) }
        box("notes", .text, CGRect(x: 30, y: 100, width: 200, height: 80), page: 1) { $0.isMultiline = true }
        document.write(to: file)
        return file
    }

    /// What `FormView` does each time something changes.
    private func refresh(_ canvas: FormCanvas, _ work: FormFilling, _ stage: Stage, _ entry: FileShelf.Entry) {
        canvas.onChange = { field, spot, values, goesOn in work.set(values, for: field, at: spot.place, of: entry.id, goesOn: goesOn) }
        canvas.onSpot = { spot in
            work.spot = spot
            if let spot { work.show(spot, of: entry) }
        }
        canvas.show(work.form(of: entry)!, key: entry.added, page: stage.page, values: work.entries[entry.id] ?? [:], spot: work.spot)
    }

    @Test func aFormIsFilledInWithMouseAndKeys() async throws {
        let entry = try await open([paper()])[0], stage = Stage(shelf: shelf), work = FormFilling(shelf: shelf, stage: stage, engine: Self.engine)
        #expect(work.state(of: entry) == .reading)
        await work.load(entry)
        let form = try #require(work.form(of: entry)), canvas = FormCanvas(), hand = MarksTests.Hand(canvas)
        #expect(form.fields.map(\.name) == ["name", "code", "agree", "city", "notes"])
        canvas.shape = 0.75
        refresh(canvas, work, stage, entry)
        func value(_ index: Int) -> [String] { work.values(of: form.fields[index], in: entry.id) }

        // A click opens the box, and letters go straight into the model.
        hand.click(0.3, 310.0 / 400)
        let name = try #require(canvas.writer?.text)
        #expect(hand.window.firstResponder === name && work.spot?.field == form.fields[0].id)
        name.insertText("Nguyễn", replacementRange: name.selectedRange())
        name.insertText(" Ánh\nHồng", replacementRange: name.selectedRange())
        #expect(value(0) == ["Nguyễn Ánh Hồng"])
        refresh(canvas, work, stage, entry)
        #expect(canvas.writer?.text === name)

        // Tab to the next one, which takes five signs and no more.
        name.doCommand(by: #selector(NSResponder.insertTab(_:)))
        let code = try #require(canvas.writer?.text)
        #expect(code !== name)
        code.insertText("1234567", replacementRange: code.selectedRange())
        #expect(value(1) == ["12345"] && work.nextEmpty(of: entry)?.field == form.fields[3].id)

        // Space sets the tick, and takes it away.
        code.doCommand(by: #selector(NSResponder.insertTab(_:)))
        #expect(canvas.writer == nil && hand.window.firstResponder === canvas)
        hand.press(32, 49)
        #expect(value(2) == ["Yes"])
        hand.press(32, 49)
        #expect(value(2) == [])
        hand.click(0.12, 207.0 / 400)
        #expect(value(2) == ["Yes"])

        // On to the next page, and past the choice to the notes.
        hand.press(9, 48)
        #expect(stage.page == 2 && work.spot?.field == form.fields[3].id)
        canvas.image = picture
        refresh(canvas, work, stage, entry)
        hand.press(9, 48)
        let notes = try #require(canvas.writer?.text)
        notes.insertText("Dòng một", replacementRange: notes.selectedRange())
        notes.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        notes.insertText("Dòng hai", replacementRange: notes.selectedRange())
        #expect(value(4) == ["Dòng một\nDòng hai"])
        notes.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(canvas.writer == nil && work.spot == nil)

        // Everything typed into one box in one go is one step.
        work.undo()
        #expect(value(4) == [] && value(2) == ["Yes"] && work.spot?.field == form.fields[4].id)
        work.undo()
        #expect(value(2) == [] && stage.page == 1)
        (0..<4).forEach { _ in work.undo() }
        #expect(!work.canUndo && work.entries.isEmpty && !work.isUnsaved)
        (0..<6).forEach { _ in work.redo() }
        #expect(!work.canRedo && value(4) == ["Dòng một\nDòng hai"] && value(1) == ["12345"] && work.isUnsaved)

        work.markDelivered()
        #expect(!work.isUnsaved)
        let file = try await results(of: work.jobs())[0], widgets = (0..<2).flatMap { PDFDocument(url: file)?.page(at: $0)?.annotations ?? [] }
        #expect(widgets.first { $0.fieldName == "name" }?.widgetStringValue == "Nguyễn Ánh Hồng" && widgets.first { $0.fieldName == "agree" }?.buttonWidgetState == .onState)
        work.isFinal = true
        let flat = try #require(PDFDocument(url: try await results(of: work.jobs())[0]))
        #expect(flat.page(at: 0)?.annotations.isEmpty == true && flat.page(at: 0)?.string?.contains("Nguyễn Ánh Hồng") == true)
        work.clear(entry.id)
        #expect(work.jobs().isEmpty && work.canUndo)
    }

    /// Two steps on a file that stays locked in between.
    @Test func aLockedFormStaysLocked() async throws {
        let queue = queue, file = paper(), locked = folder.url.appendingPathComponent("Khoá.pdf")
        queue.add([WorkQueue.Item(kind: .lock, title: "x", sources: [Source(path: file.path)], steps: [.lock(Lock(password: "open sesame"))], destination: .file(locked))])
        for _ in 0..<600 where !queue.open.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        shelf.add([locked])
        await shelf.settle(shelf.entries.map(\.id))
        shelf.unlock(shelf.entries[0].id, with: "open sesame")
        await shelf.settle(shelf.entries.map(\.id))
        let entry = shelf.entries[0], stage = Stage(shelf: shelf), work = FormFilling(shelf: shelf, stage: stage, engine: Self.engine)
        await work.load(entry)
        work.set(["Ánh"], for: try #require(work.form(of: entry)?.fields.first), of: entry.id)
        work.isFinal = true
        let result = try #require(PDFDocument(url: try await results(of: work.jobs())[0]))
        #expect(result.isLocked && result.unlock(withPassword: "open sesame"))
        #expect(result.page(at: 0)?.string?.contains("Ánh") == true)

        // The same for text, whose drafts are locked too.
        let text = TextEditing(shelf: shelf, stage: stage, engine: Self.engine)
        await text.load(entry, page: 2)
        let version = try #require(text.version(of: entry, page: 2)), block = try #require(version.blocks.first)
        #expect(PDFDocument(url: URL(fileURLWithPath: version.source.path))?.isLocked == true)
        text.change(TextEdit(page: 1, block: block.id, before: block.text, runs: [TextRun(text: "Khác hẳn", style: block.runs[0].style)]), on: entry, page: 2)
        await text.settle()
        let changed = try #require(PDFDocument(url: try await results(of: text.jobs())[0]))
        #expect(changed.isLocked && changed.unlock(withPassword: "open sesame"))
        #expect(changed.page(at: 1)?.string?.contains("Khác hẳn") == true)
    }

    // MARK: - Text

    private func refresh(_ canvas: EditCanvas, _ work: TextEditing, _ stage: Stage, _ entry: FileShelf.Entry) {
        let page = stage.page
        work.canvas = canvas
        canvas.show(work.version(of: entry, page: page), key: AnyHashable(page), isBusy: work.isBusy, writesAnywhere: work.writesAnywhere)
        canvas.onEdit = { work.change($0, on: entry, page: page) }
        canvas.onDraft = { work.hasDraft = $0 }
        canvas.onStyle = { (work.style, work.alignment) = ($0, $1) }
    }

    /// Until the page shows the change, as the window does.
    private func seen(_ canvas: EditCanvas, _ work: TextEditing, _ stage: Stage, _ entry: FileShelf.Entry) async {
        await work.settle()
        refresh(canvas, work, stage, entry)
        canvas.image = picture
        refresh(canvas, work, stage, entry)
    }

    private func words(_ file: URL, _ page: Int) -> String {
        (PDFDocument(url: file)?.page(at: page - 1)?.string ?? "").precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    @Test func paragraphsAreChangedMovedAndAddedOnThePage() async throws {
        let entry = try await open([folder.document("Thư", pages: 3)])[0], stage = Stage(shelf: shelf), work = TextEditing(shelf: shelf, stage: stage, engine: Self.engine)
        let canvas = EditCanvas(), hand = MarksTests.Hand(canvas)
        canvas.shape = 0.75
        stage.turn(to: 2)
        await work.load(entry, page: 2)
        refresh(canvas, work, stage, entry)
        let block = try #require(work.version(of: entry, page: 2)?.blocks.first)
        #expect(block.text == "Thư page 2, with a line that is long enough")

        // Opened and left alone, nothing happens.
        hand.click(block.frame.midX, block.frame.midY)
        #expect(canvas.writer != nil && work.style?.size == block.runs[0].style.size && !work.hasDraft)
        hand.press(27, 53)
        canvas.writer?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(canvas.writer == nil && work.style == nil && !work.isBusy)

        // Typing, with one word bold.
        hand.click(block.frame.midX, block.frame.midY)
        let writer = try #require(canvas.writer)
        writer.setSelectedRange((writer.string as NSString).range(of: "page 2"))
        writer.insertText("trang hai", replacementRange: writer.selectedRange())
        #expect(work.hasDraft && work.isUnsaved)
        writer.setSelectedRange((writer.string as NSString).range(of: "hai"))
        canvas.apply { $0.isBold = true }
        #expect(work.style?.isBold == true && writer.words.map(\.text) == ["Thư trang ", "hai", ", with a line that is long enough"])
        writer.steps(back: true)
        #expect(writer.words.count == 1)
        writer.steps(back: false)
        await seen(canvas, work, stage, entry)
        #expect(canvas.writer == nil && !work.hasDraft && work.changes(of: entry).map(\.count) == [1])
        let second = try #require(work.version(of: entry, page: 2)?.blocks.first)
        #expect(second.text == "Thư trang hai, with a line that is long enough" && second.runs.contains { $0.text == "hai" && $0.style.isBold })

        // Dragged down by a fifth of the page.
        hand.drag(from: (second.frame.midX, second.frame.midY), to: (second.frame.midX, second.frame.midY - 0.2))
        await seen(canvas, work, stage, entry)
        let third = try #require(work.version(of: entry, page: 2)?.blocks.first)
        #expect(abs(third.frame.midY - second.frame.midY + 0.2) < 0.01 && third.text == second.text)

        // New text where there was none, only when asked for.
        hand.click(0.2, 0.3)
        #expect(canvas.writer == nil)
        work.writesAnywhere = true
        refresh(canvas, work, stage, entry)
        hand.click(0.2, 0.3)
        let new = try #require(canvas.writer)
        #expect(new.block == nil)
        new.insertText("Ký tên: Hường", replacementRange: new.selectedRange())
        await seen(canvas, work, stage, entry)
        let all = try #require(work.version(of: entry, page: 2)?.blocks)
        let own = try #require(all.first { $0.text == "Ký tên: Hường" })
        #expect(all.count == 2 && abs(own.frame.minX - 0.2) < 0.01 && abs(own.frame.midY - 0.3) < 0.02)

        // Another page, one change; then back and forth.
        stage.turn(to: 3)
        await work.load(entry, page: 3)
        canvas.image = picture
        refresh(canvas, work, stage, entry)
        hand.click(block.frame.midX, block.frame.midY)
        canvas.deleteParagraph()
        await seen(canvas, work, stage, entry)
        #expect(work.version(of: entry, page: 3)?.blocks.isEmpty == true && work.changes(of: entry).map(\.page) == [2, 3])
        work.undo()
        #expect(work.changes(of: entry).map(\.page) == [2] && stage.page == 3)
        work.undo()
        #expect(work.changes(of: entry).map(\.count) == [2] && stage.page == 2)
        work.redo()
        work.redo()
        #expect(!work.canRedo && work.changes(of: entry).map(\.count) == [3, 1])

        // The document gets the same, each round on the one before.
        let jobs = work.jobs()
        #expect(jobs.first?.steps.count == 3)
        work.markDelivered()
        #expect(!work.isUnsaved)
        let file = try await results(of: jobs)[0]
        #expect(words(file, 1).contains("page 1") && words(file, 2).contains("Thư trang hai, with a line that is long enough") && words(file, 2).contains("Ký tên: Hường") && words(file, 3).isEmpty)
    }

    /// A paragraph that grows pushes down what is in its way, and no more.
    @Test func whatStandsBelowMakesRoom() async throws {
        let file = folder.url.appendingPathComponent("Chật.pdf"), context = CGContext(file as CFURL, mediaBox: nil, nil)!
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        context.beginPage(mediaBox: &box)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (y, text) in [(350, "1. First paragraph, one line as wide as the page."), (326, "2. Second paragraph right below it, about as wide."), (302, "3. Third paragraph right below it, about as wide."), (100, "Far below")] { (text as NSString).draw(at: CGPoint(x: 20, y: y)) }
        context.endPage()
        context.closePDF()
        let entry = try await open([file])[0], stage = Stage(shelf: shelf), work = TextEditing(shelf: shelf, stage: stage, engine: Self.engine)
        await work.load(entry, page: 1)
        let before = try #require(work.version(of: entry, page: 1)?.blocks)
        try #require(before.count == 4)
        var runs = before[0].runs
        runs[0].text += " and goes on for so long that it needs three lines in place of the one it had"
        work.change(TextEdit(page: 1, block: before[0].id, before: before[0].text, runs: runs, alignment: before[0].alignment), on: entry, page: 1)
        await work.settle()
        #expect(work.notes(of: entry, page: 1).last?.isCrowded == true && work.room(on: entry, page: 1)?.count == 3)
        work.makeRoom(on: entry, page: 1)
        await work.settle()
        let after = try #require(work.version(of: entry, page: 1)?.blocks)
        #expect(after.map(\.text) == [runs[0].text] + before.dropFirst().map(\.text) && after[3].frame == before[3].frame)
        #expect(after[1].frame.maxY < after[0].frame.minY && after[2].frame.maxY < after[1].frame.minY)
        #expect(work.room(on: entry, page: 1) == nil && work.notes(of: entry, page: 1).last?.isCrowded == false && work.changes(of: entry).map(\.count) == [1])
        // One step for both.
        work.undo()
        #expect(work.changes(of: entry).isEmpty)
        // No room is made off the page.
        #expect(TextEditing.moves(before, from: 0.95, to: 0.2, height: 400) == nil)
    }

    /// Leaving the page, or the app's page, does not lose what was typed.
    /// On every page in one step, and with one step back.
    @Test func wordsAreReplacedInTheWholeDocument() async throws {
        let entry = try await open([folder.document("Lease", pages: 4)])[0], stage = Stage(shelf: shelf), work = TextEditing(shelf: shelf, stage: stage, engine: Self.engine)
        func search(_ words: String) async throws {
            work.wanted = words
            for _ in 0..<200 where work.isSearching { try await Task.sleep(for: .milliseconds(20)) }
        }
        func wait() async throws { for _ in 0..<400 where work.isBusy { try await Task.sleep(for: .milliseconds(20)) } }
        try await search("lease")
        #expect(work.matches.map(\.page) == [1, 2, 3, 4] && work.matches[0].words == "Lease")

        work.replacement = "rental"
        work.replace(work.matches[2])
        try await wait()
        #expect(work.matches.map(\.page) == [1, 2, 4] && work.changes(of: entry).map(\.page) == [3])
        work.replace()
        try await wait()
        #expect(work.matches.isEmpty && work.changes(of: entry).map(\.page) == [1, 2, 3, 4] && work.progress == nil)

        let file = try await results(of: work.jobs())[0], text = PDFDocument(url: file)?.string ?? ""
        #expect(text.components(separatedBy: "Rental page").count == 5 && !text.contains("Lease"), "\(text)")

        work.undo()
        #expect(work.changes(of: entry).map(\.page) == [3] && work.matches.count == 3)
        work.undo()
        #expect(work.changes(of: entry).isEmpty && work.matches.count == 4 && !work.canUndo)
        work.redo()
        work.redo()
        #expect(work.matches.isEmpty && !work.canRedo)
        try await search("")
        #expect(work.matches.isEmpty)
    }

    @Test func whatIsTypedIsKeptWhenOneGoesElsewhere() async throws {
        let entry = try await open([folder.document("Thư", pages: 2)])[0], stage = Stage(shelf: shelf), work = TextEditing(shelf: shelf, stage: stage, engine: Self.engine)
        let canvas = EditCanvas(), hand = MarksTests.Hand(canvas)
        canvas.shape = 0.75
        for page in [1, 2] { await work.load(entry, page: page) }
        refresh(canvas, work, stage, entry)
        let frame = try #require(work.version(of: entry, page: 1)?.blocks.first?.frame)
        hand.click(frame.midX, frame.midY)
        let writer = try #require(canvas.writer)
        writer.insertText("Một ", replacementRange: NSRange(location: 0, length: 0))
        #expect(writer.string.hasPrefix("Một Thư") && work.hasDraft, "\(writer.string)")
        stage.turn(to: 2)
        refresh(canvas, work, stage, entry)
        #expect(canvas.writer == nil && canvas.subviews.isEmpty)
        await seen(canvas, work, stage, entry)
        #expect(work.version(of: entry, page: 1)?.blocks.first?.text.hasPrefix("Một Thư") == true, "\(String(describing: work.version(of: entry, page: 1)?.blocks.first?.text)) \(String(describing: work.failure))")
        hand.click(frame.midX, frame.midY)
        canvas.writer?.insertText("Hai ", replacementRange: NSRange(location: 0, length: 0))
        hand.window.contentView = NSView()
        await work.settle()
        #expect(work.version(of: entry, page: 2)?.blocks.first?.text.hasPrefix("Hai Thư") == true)

        // A click while the page is being made waits for it.
        work.undo()
        #expect(work.changes(of: entry).map(\.page) == [1])
    }
}

extension EditCanvas.Writer {
    func steps(back: Bool) { back ? undoManager?.undo() : undoManager?.redo() }
}
