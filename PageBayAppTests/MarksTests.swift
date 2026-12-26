import AppKit
import PageBayCore
import Testing
@testable import PageBay

/// The page shown large, used with a mouse and with keys.
@MainActor
@Suite struct MarksTests {
    let folder = Folder()

    /// A page 400 by 500 points large in a window nobody sees.
    @MainActor
    final class Hand {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 428, height: 528), styleMask: [.titled], backing: .buffered, defer: false)
        let canvas: PageCanvas

        init(_ canvas: PageCanvas) {
            self.canvas = canvas
            window.isReleasedWhenClosed = false
            window.contentView = canvas
            canvas.shape = 0.8
            canvas.image = CGContext(data: nil, width: 8, height: 10, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)?.makeImage()
        }

        private func event(_ kind: NSEvent.EventType, _ x: Double, _ y: Double) -> NSEvent {
            let paper = canvas.paper, place = canvas.convert(NSPoint(x: paper.minX + x * paper.width, y: paper.minY + y * paper.height), to: nil)
            return NSEvent.mouseEvent(with: kind, location: place, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }

        func drag(from start: (Double, Double), to end: (Double, Double)) {
            canvas.mouseDown(with: event(.leftMouseDown, start.0, start.1))
            canvas.mouseDragged(with: event(.leftMouseDragged, (start.0 + end.0) / 2, (start.1 + end.1) / 2))
            canvas.mouseDragged(with: event(.leftMouseDragged, end.0, end.1))
            canvas.mouseUp(with: event(.leftMouseUp, end.0, end.1))
        }

        func click(_ x: Double, _ y: Double) {
            canvas.mouseDown(with: event(.leftMouseDown, x, y))
            canvas.mouseUp(with: event(.leftMouseUp, x, y))
        }

        func press(_ key: Int, _ code: UInt16) {
            let text = String(UnicodeScalar(key)!)
            canvas.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                  characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!)
        }
    }

    private func near(_ box: CGRect?, _ x: Double, _ y: Double, _ width: Double, _ height: Double) -> Bool {
        guard let box else { return false }
        return abs(box.minX - x) < 0.004 && abs(box.minY - y) < 0.004 && abs(box.width - width) < 0.004 && abs(box.height - height) < 0.004
    }

    // MARK: - Boxes

    @Test func boxesAreDrawnMovedAndTakenAway() {
        let canvas = BoxCanvas(), hand = Hand(canvas)
        var told: [CGRect] = []
        canvas.onChange = { told = $0 }
        #expect(canvas.paper.size == CGSize(width: 400, height: 500))
        // Up and to the left is as good as down and to the right.
        hand.drag(from: (0.6, 0.5), to: (0.2, 0.7))
        #expect(told.count == 1 && near(told.first, 0.2, 0.5, 0.4, 0.2) && canvas.chosen == 0, "\(told)")
        // Not past the edge of the page, by drawing or by moving.
        hand.drag(from: (0.9, 0.1), to: (1.03, 0.2))
        #expect(told.count == 2 && near(told.last, 0.9, 0.1, 0.1, 0.1), "\(told)")
        hand.drag(from: (0.3, 0.6), to: (0.0, 0.6))
        #expect(told.count == 2 && near(told.first, 0, 0.5, 0.4, 0.2), "\(told)")
        // A click only chooses, or lets go.
        hand.drag(from: (0.95, 0.15), to: (0.95, 0.15))
        #expect(told.count == 2 && canvas.chosen == 1)
        hand.press(NSRightArrowFunctionKey, 124)
        #expect(near(canvas.boxes.last, 0.9, 0.1, 0.1, 0.1))
        hand.press(NSUpArrowFunctionKey, 126)
        #expect(near(canvas.boxes.last, 0.9, 0.102, 0.1, 0.1))
        hand.press(NSDeleteCharacter, 51)
        #expect(told.count == 1 && canvas.chosen == nil)
        hand.drag(from: (0.7, 0.9), to: (0.7, 0.9))
        #expect(told.count == 1 && canvas.chosen == nil)

        // Nothing is drawn on a page that is not there yet.
        canvas.image = nil
        hand.drag(from: (0.5, 0.1), to: (0.7, 0.3))
        #expect(canvas.boxes.count == 1)
    }

    @Test func everyBoxCanBeTakenBack() {
        let work = BlackOut(), file = UUID(), box = CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.05)
        work.set([box], on: 2, of: file)
        #expect(work.add([Redaction(page: 2, boxes: [box]), Redaction(page: 3, boxes: [box, box.offsetBy(dx: 0, dy: 0.2)])], to: file) == 2)
        #expect(work.boxes[file]?[3]?.count == 2 && work.boxes[file]?[2]?.count == 1)
        // Found once more: nothing new, and no step to undo.
        #expect(work.add([Redaction(page: 3, boxes: [box])], to: file) == 0)
        work.undo()
        #expect(work.boxes[file]?.keys.sorted() == [2])
        work.undo()
        #expect(work.boxes[file] == nil && !work.canUndo)
        work.redo()
        work.redo()
        #expect(work.boxes[file]?.keys.sorted() == [2, 3] && !work.canRedo)
        work.set([], on: 2, of: file)
        #expect(work.boxes[file]?.keys.sorted() == [3] && !work.canRedo)
    }

    // MARK: - Marks

    @Test func theSignatureFollowsTheHand() throws {
        let canvas = MarkCanvas(), hand = Hand(canvas)
        canvas.signature = Mark.Picture(path: "x", center: CGPoint(x: 0.5, y: 0.5), width: 0.4)
        canvas.signatureShape = CGSize(width: 200, height: 100)
        var told: Mark.Picture?
        canvas.onMove = { told = $0 }
        // 160 by 80 points in the middle of 400 by 500.
        #expect(canvas.frameOfSignature?.size == CGSize(width: 160, height: 80))
        hand.drag(from: (0.55, 0.52), to: (0.75, 0.22))
        #expect(abs((told?.center.x ?? 0) - 0.7) < 0.004 && abs((told?.center.y ?? 0) - 0.2) < 0.004 && told?.width == 0.4, "\(String(describing: told))")
        // By its lower right corner: the upper left one stays.
        let before = try #require(canvas.frameOfSignature)
        hand.drag(from: (0.9, 0.12), to: (0.7, 0.2))
        let after = try #require(canvas.frameOfSignature)
        #expect(abs(after.minX - before.minX) < 1 && abs(after.maxY - before.maxY) < 1 && abs(after.width - 80) < 1.5, "\(before) \(after)")
        // Never smaller than one can take hold of, and never off the page.
        let low = canvas.share(NSPoint(x: after.maxX, y: after.minY)), high = canvas.share(NSPoint(x: after.minX, y: after.maxY))
        hand.drag(from: (low.x, low.y), to: (high.x, high.y))
        #expect(canvas.signature?.width == MarkCanvas.widths.lowerBound)
        hand.press(NSLeftArrowFunctionKey, 123)
        let place = try #require(canvas.signature?.center)
        hand.press(NSLeftArrowFunctionKey, 123)
        #expect(abs((canvas.signature?.center.x ?? 0) - place.x + 1.0 / 400) < 0.0001)
        hand.drag(from: (place.x, place.y), to: (-3, 9))
        #expect(told?.center == CGPoint(x: 0, y: 1))
        // Beside it, nothing happens.
        hand.drag(from: (0.5, 0.5), to: (0.9, 0.9))
        #expect(told?.center == CGPoint(x: 0, y: 1))
    }

    /// The canvas draws with the numbers of the page it shows.
    @Test func thePageIsShownWithItsMarks() throws {
        let canvas = MarkCanvas(), hand = Hand(canvas)
        func darkness() throws -> Int {
            let bitmap = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
            canvas.cacheDisplay(in: canvas.bounds, to: bitmap)
            var dark = 0
            // The foot of the page, where the number goes.
            for x in 150..<280 { for y in (528 - 60)..<(528 - 20) where (bitmap.colorAt(x: x * bitmap.pixelsWide / 428, y: y * bitmap.pixelsHigh / 528)?.brightnessComponent ?? 1) < 0.5 { dark += 1 } }
            return dark
        }
        canvas.image = NSImage(size: NSSize(width: 8, height: 10), flipped: false) { NSColor.white.setFill(); $0.fill(); return true }.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #expect(try darkness() == 0)
        canvas.painter = try MarkPainter([Mark.numbers(.init(format: "888", skipped: 1))])
        (canvas.page, canvas.count) = (2, 5)
        #expect(try darkness() > 10)
        canvas.page = 1
        #expect(try darkness() == 0)
        withExtendedLifetime(hand) {}
    }

    @Test func onlyWhatIsOnIsDone() async throws {
        let shelf = FileShelf()
        shelf.add([folder.document("One", pages: 3), folder.document("Two", pages: 1)])
        await shelf.settle(shelf.entries.map(\.id))
        let entries = shelf.ready, first = try #require(entries.first?.id)
        #expect(entries.count == 2)
        var settings = MarkSettings()
        func marks(_ page: Int = 2) -> [[Mark]] {
            MarksView.jobs(for: entries, settings, shown: first, page: page).map { if case .mark(let marks) = $0.steps[0] { marks } else { [] } }
        }
        settings.signature.path = "/signature.png"
        #expect(marks().isEmpty)
        // A signature for one page is for the document in front only.
        settings.hasSignature = true
        var signature = settings.signature
        signature.pages = [2]
        #expect(marks() == [[.picture(signature)]])
        settings.signedPages = .last
        #expect(marks().map { marks -> [Int]? in if case .picture(let picture) = marks[0] { picture.pages } else { nil } } == [[3], [1]])
        // Words that are not there yet, and more pages left out than there are.
        (settings.hasSignature, settings.hasWatermark, settings.hasNumbers, settings.numbers.skipped) = (false, true, true, 1)
        #expect(marks() == [[.numbers(settings.numbers)]])
        settings.words.text = "DRAFT"
        #expect(marks().map(\.count) == [2, 1])

        // What is on is not kept, what it looks like is.
        let kept = try JSONDecoder().decode(MarkSettings.self, from: JSONEncoder().encode(settings))
        #expect(!kept.hasWatermark && !kept.hasNumbers && !kept.hasSignature && kept.words.text == "DRAFT" && kept.numbers.skipped == 1)
    }

    @Test func thePageInFrontIsOneThatExists() async throws {
        let shelf = FileShelf(), stage = Stage(shelf: shelf)
        #expect(stage.page == 1 && stage.count == 0)
        shelf.add([folder.document("One", pages: 3), folder.document("Two", pages: 5)])
        await shelf.settle(shelf.entries.map(\.id))
        stage.turn(to: 9)
        #expect(stage.page == 3)
        stage.show(shelf.entries[1].id)
        #expect(stage.page == 1 && stage.count == 5)
        stage.turn(to: 4)
        shelf.remove(shelf.entries[1].id)
        #expect(stage.page == 3 && stage.entry?.name == "One.pdf")
    }
}

/// Signatures made in the app.
@MainActor
@Suite struct SignatureTests {
    let folder = Folder()

    @Test func aDrawnSignatureIsItsInkAndNothingElse() throws {
        let strokes: [SignatureInk.Stroke] = [
            (0...60).map { step in .init(place: CGPoint(x: 60 + Double(step) * 5, y: 100 + sin(Double(step) / 5) * 40), time: Double(step) / 90) },
            [.init(place: CGPoint(x: 200, y: 40), time: 2)],
        ]
        let image = try #require(SignatureInk.picture(of: strokes, ink: [0.09, 0.2, 0.55]))
        #expect(image.width == 1240 && abs(image.height - 440) < 12)
        let bitmap = NSBitmapImageRep(cgImage: image)
        #expect(bitmap.colorAt(x: 2, y: 2)?.alphaComponent == 0)
        // The first point, five points in from the left.
        let start = try #require(bitmap.colorAt(x: 20, y: Int((100.0 - 35) * 4)))
        #expect(start.alphaComponent > 0.95 && start.blueComponent > start.redComponent)
        #expect(SignatureInk.picture(of: [], ink: [0, 0, 0]) == nil)
    }

    /// No font may fall back to another for a letter with two accents.
    @Test(arguments: SignatureInk.fonts) func everyHandKnowsVietnamese(name: String) throws {
        let font = CTFontCreateWithName(name as CFString, 40, nil)
        #expect(CTFontCopyPostScriptName(font) as String == name)
        for letter in "ăâđêôơưĂÂĐÊÔƠƯấầẩẫậắằẳẵặếềểễệốồổỗộớờởỡợứừửữựỹỵ" {
            let units = Array(String(letter).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: units.count)
            #expect(CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count), "\(letter)")
        }
        #expect(SignatureInk.picture(of: "Nguyễn Thị Ánh", font: name, ink: [0, 0, 0]) != nil)
        #expect(SignatureInk.picture(of: " ", font: name, ink: [0, 0, 0]) == nil)
    }

    @Test func onlyTheUserMayReadThem() throws {
        let place = folder.url.appendingPathComponent("signatures"), box = SignatureBox(folder: place)
        #expect(box.files.isEmpty)
        let image = try #require(SignatureInk.picture(of: "Ánh", font: SignatureInk.fonts[0], ink: [0, 0, 0])), file = try #require(box.keep(image))
        #expect(box.files.map(\.lastPathComponent) == [file.lastPathComponent] && box.holds(file.path))
        func rights(_ url: URL) throws -> Int? { try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int }
        #expect(try rights(place) == 0o700 && rights(file) == 0o600)
        // Clear around the ink, so the paper of the page shows.
        #expect(MarkPicture.open(file.path, isCutOut: true)?.width == image.width)
        #expect(SignatureBox(folder: place).files.count == 1)
        box.forget(folder.document("Not one of them", pages: 1))
        #expect(folder.names.contains("Not one of them.pdf"))
        box.forget(file)
        #expect(box.files.isEmpty && !FileManager.default.fileExists(atPath: file.path))
    }
}
