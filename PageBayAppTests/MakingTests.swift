import AppKit
import PageBayCore
import Testing
@testable import PageBay

/// Making a form by hand on the page, and filling it in afterwards.
@MainActor
@Suite(.serialized) struct MakingTests {
    let folder = Folder(), shelf = FileShelf()
    private static let engine = Engine(name: "making-tests")

    private func open(_ url: URL) async throws -> FileShelf.Entry {
        shelf.add([url])
        for _ in 0..<400 where shelf.isBusy { try await Task.sleep(for: .milliseconds(25)) }
        return try #require(shelf.ready.last)
    }

    private func desk(_ url: URL) async throws -> (making: FormMaking, stage: Stage, entry: FileShelf.Entry) {
        let entry = try await open(url), stage = Stage(shelf: shelf), making = FormMaking(shelf: shelf, stage: stage, engine: Self.engine)
        stage.show(entry.id)
        await making.load(entry)
        try #require(making.isReady)
        return (making, stage, entry)
    }

    private static let size = CGSize(width: 300, height: 400)

    @Test func boxesAreAddedChangedAndTakenBack() async throws {
        let (making, _, _) = try await desk(folder.document("Đơn", pages: 2))
        #expect(making.jobs().isEmpty && !making.isUnsaved)
        making.add(.text, in: CGRect(x: 0.1, y: 0.5, width: 0.5, height: 0.05), of: Self.size)
        making.add(.cells, in: CGRect(x: 0.1, y: 0.3, width: 0.6, height: 0.05), of: Self.size)
        #expect(making.box?.kind == .cells(10) && making.boxes.count == 2 && making.isUnsaved)
        // One word is one step, however many letters it has.
        for name in ["H", "Họ", "Họ tên"] { making.set(\.name, name) }
        making.undo()
        #expect(making.box?.name == "")
        making.redo()
        #expect(making.box?.name == "Họ tên")
        making.remove()
        #expect(making.boxes.count == 1 && making.chosen == nil)
        making.undo()
        making.undo()
        making.undo()
        making.undo()
        #expect(making.boxes.isEmpty && making.jobs().isEmpty)
    }

    @Test func answersToOneQuestionStayTogether() async throws {
        let (making, _, _) = try await desk(folder.document("Đơn", pages: 1))
        for place in [0.1, 0.3, 0.5] { making.add(.radio, in: CGRect(x: place, y: 0.5, width: 0.04, height: 0.03), of: Self.size) }
        #expect(Set(making.boxes.map(\.name)).count == 1 && making.boxes.map(\.kind) == [.radio(value: "1"), .radio(value: "2"), .radio(value: "3")])
        making.set(\.name, "Giới tính")
        #expect(making.boxes.allSatisfy { $0.name == "Giới tính" })
    }

    @Test func aFormThatWasMadeCanBeFilledIn() async throws {
        let (making, _, _) = try await desk(folder.document("Đơn", pages: 1)), queue = WorkQueue(engine: Self.engine, settings: { Settings() }, trash: { _ in })
        making.add(.text, in: CGRect(x: 0.1, y: 0.5, width: 0.5, height: 0.06), of: Self.size)
        making.set(\.name, "Họ tên")
        making.add(.check, in: CGRect(x: 0.1, y: 0.3, width: 0.05, height: 0.04), of: Self.size)
        making.set(\.name, "Đồng ý")
        queue.add(making.jobs())
        making.markDelivered()
        #expect(!making.isUnsaved)
        for _ in 0..<400 where !queue.open.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
        guard case .finished(let result) = queue.items[0].state else { Issue.record("not made"); return }

        let entry = try await open(try #require(result.files.first)), stage = Stage(shelf: shelf), filling = FormFilling(shelf: shelf, stage: stage, engine: Self.engine)
        await filling.load(entry)
        #expect(filling.form(of: entry)?.fields.map(\.name).sorted() == ["Họ tên", "Đồng ý"].sorted())
        // And made into something else once more.
        stage.show(entry.id)
        let again = FormMaking(shelf: shelf, stage: stage, engine: Self.engine)
        await again.load(entry)
        again.chosen = again.boxes.first { $0.name == "Đồng ý" }?.id
        again.remove()
        guard case .setBoxes(let changed, let removed)? = again.jobs().first?.steps.first else { Issue.record("no work"); return }
        #expect(changed.isEmpty && removed.count == 1)
    }

    @Test func aDragPutsABoxAndMovesItInLine() async throws {
        let canvas = MakingCanvas(frame: NSRect(x: 0, y: 0, width: 628, height: 828)), window = NSWindow(contentRect: canvas.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        canvas.shape = 0.75
        canvas.image = CGContext(data: nil, width: 3, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)?.makeImage()
        var added: [CGRect] = [], moved: [CGRect] = []
        canvas.tool = .text
        canvas.onAdd = { added.append($1); #expect($0 == .text && $2 == canvas.size) }
        canvas.onMove = { _, frame, _ in moved.append(frame) }
        func send(_ kind: NSEvent.EventType, _ x: Double, _ y: Double) {
            let paper = canvas.paper, event = NSEvent.mouseEvent(with: kind, location: NSPoint(x: paper.minX + x * paper.width, y: paper.minY + y * paper.height), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            switch kind { case .leftMouseDown: canvas.mouseDown(with: event); case .leftMouseDragged: canvas.mouseDragged(with: event); default: canvas.mouseUp(with: event) }
        }
        send(.leftMouseDown, 0.2, 0.6)
        send(.leftMouseDragged, 0.5, 0.65)
        send(.leftMouseUp, 0.5, 0.65)
        let first = try #require(added.first)
        #expect(abs(first.minX - 0.2) < 0.01 && abs(first.width - 0.3) < 0.01)
        // A click makes one of the usual size.
        send(.leftMouseDown, 0.7, 0.2)
        send(.leftMouseUp, 0.7, 0.2)
        #expect(added.count == 2 && abs(added[1].width * canvas.size.width - 170) < 1)

        canvas.boxes = [FormBox(id: "a", page: 1, frame: CGRect(x: 0.2, y: 0.6, width: 0.3, height: 0.05), kind: .text), FormBox(id: "b", page: 1, frame: CGRect(x: 0.4, y: 0.3, width: 0.3, height: 0.05), kind: .text)]
        send(.leftMouseDown, 0.5, 0.32)
        send(.leftMouseDragged, 0.304, 0.32)
        // The left edges are less than four points apart: they meet.
        #expect(abs((moved.last?.minX ?? 0) - 0.2) < 0.0001)
        send(.leftMouseUp, 0.304, 0.32)
    }
}
