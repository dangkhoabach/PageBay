import AppKit
import PageBayCore
import SwiftUI
import Testing
@testable import PageBay

/// What the views work out for themselves.
@MainActor
@Suite struct InterfaceTests {
    let folder = Folder()

    /// Every command is in the menu bar once, with its shortcut.
    @Test func theMenuBarHoldsEveryCommand() async throws {
        let wanted = ["⌘,", "⌘o", "⌘s", "⌘p", "⌘f", "⌘g", "⌘⇧g", "⌘⌃h", "⌘⌃u", "⌘⌃s", "⌘⌃n", "⌘⌃t", "⌘⌃l", "⌘z", "⌘⇧z", "⌘r", "⌘l", "⌘d", "⌘k", "⌘[", "⌘]", "⌘⌥a", "⌘⇧p", "⌘+", "⌘-"]
        func shortcuts(_ menu: NSMenu) -> [String] {
            menu.items.flatMap { item -> [String] in
                if let below = item.submenu { return shortcuts(below) }
                guard !item.keyEquivalent.isEmpty else { return [] }
                let keys = item.keyEquivalentModifierMask, isCapital = item.keyEquivalent != item.keyEquivalent.lowercased()
                return [(keys.contains(.command) ? "⌘" : "") + (keys.contains(.control) ? "⌃" : "") + (keys.contains(.option) ? "⌥" : "") + (keys.contains(.shift) || isCapital ? "⇧" : "") + item.keyEquivalent.lowercased()]
            }
        }
        var found: [String] = []
        for _ in 0..<100 {
            found = NSApp.mainMenu.map(shortcuts) ?? []
            if wanted.allSatisfy(found.contains) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        for keys in wanted { #expect(found.count { $0 == keys } == 1, "\(keys) in \(found)") }
    }

    // MARK: - Pages

    @Test func pagesAndFilesDroppedOnTheGrid() async throws {
        let table = PageTable(), grid = PageGrid.Coordinator(table: table), board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        await table.add([folder.document("One", pages: 3)])
        let ids = table.pages.map(\.id)

        func drop(_ pages: [UUID]) {
            board.clearContents()
            board.writeObjects(pages.map { id in
                let item = NSPasteboardItem()
                item.setString(id.uuidString, forType: .page)
                return item
            })
        }
        drop([ids[2]])
        #expect(grid.accept(board, at: 0))
        #expect(table.pages.map(\.number) == [3, 1, 2])
        // Past the last page.
        #expect(grid.accept(board, at: 3))
        #expect(table.pages.map(\.number) == [1, 2, 3])
        // From another table, and nothing of use.
        drop([UUID()])
        #expect(!grid.accept(board, at: 0))

        board.clearContents()
        board.writeObjects([folder.document("Two", pages: 1) as NSURL])
        #expect(grid.accept(board, at: 1))
        for _ in 0..<100 where table.pages.count < 4 { try await Task.sleep(for: .milliseconds(20)) }
        let names = table.pages.map { table.file(of: $0)?.name }
        #expect(names == ["One.pdf", "Two.pdf", "One.pdf", "One.pdf"])
    }

    /// The grid itself, in a window nobody sees.
    @Test func keysAndMenuWorkOnTheChosenPages() async throws {
        let table = PageTable()
        await table.add([folder.document("One", pages: 6)])
        let host = NSHostingView(rootView: PageGrid(table: table, width: 96) { PageMenu.make(for: table) })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(120))
            host.layoutSubtreeIfNeeded()
        }
        func find(_ view: NSView) -> PageGrid.Grid? { view as? PageGrid.Grid ?? view.subviews.lazy.compactMap(find).first }
        try await settle()
        let grid = try #require(find(host))
        #expect(grid.numberOfItems(inSection: 0) == 6)

        func press(_ key: Int, _ code: UInt16) throws {
            let text = String(UnicodeScalar(key)!)
            grid.keyDown(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                             context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)))
        }
        // The first page's number, read out with where it is from.
        let cell = try #require(grid.item(at: 0) as? PageCell)
        #expect(cell.view.accessibilityLabel()?.contains("One.pdf") == true)

        table.select([table.pages[1].id, table.pages[2].id])
        try await settle()
        #expect(grid.selectionIndexPaths == [[0, 1], [0, 2]])
        try press(NSDeleteCharacter, 51)
        #expect(table.pages.map(\.number) == [1, 4, 5, 6])
        try await settle()
        #expect(grid.numberOfItems(inSection: 0) == 4)
        table.undo()
        table.select([table.pages[5].id])
        grid.cancelOperation(nil)
        #expect(table.selection.isEmpty)
        try await settle()

        // A click with the other button chooses what is under it.
        let place = grid.convert(NSPoint(x: try #require(grid.layoutAttributesForItem(at: [0, 0])).frame.midX, y: 60), to: nil)
        let click = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: place, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let menu = try #require(grid.menu(for: click))
        #expect(table.selection == [table.pages[0].id])
        #expect(menu.items.count == 4)
        menu.performActionForItem(at: 0)
        #expect(table.pages[0].turn == 90)
    }

    @Test func splittingAWholeFileNeedsNoCopyFirst() async {
        let table = PageTable()
        await table.add([folder.document("One", pages: 3)])
        let groups = [[1, 2], [3]]
        #expect(SplitSheet.item(for: table, groups).steps == [.split(groups: groups)])
        #expect(SplitSheet.item(for: table, groups).partNames == ["1-2", "3"])
        table.turn([table.pages[0].id])
        #expect(SplitSheet.item(for: table, groups).steps.count == 2)
    }

    @Test func picturesAreReadBeforeTheyLoseAnything() async throws {
        let table = PageTable(takesDocuments: false), file = folder.url.appendingPathComponent("a.png")
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: file)
        await table.add([file, folder.document("Not a picture", pages: 1)])
        #expect(table.pages.count == 1 && table.problems.map(\.failure.code) == [.unsupported])

        var settings = Settings()
        (settings.readsPictures, settings.shrinksPictures) = (false, false)
        #expect(PicturesView.steps(for: table, settings) == [.picturesToPDF(paper: settings.paper, margin: settings.margin)])
        (settings.readsPictures, settings.shrinksPictures) = (true, true)
        table.turn([table.pages[0].id])
        let steps = PicturesView.steps(for: table, settings)
        #expect(steps == [.picturesToPDF(paper: settings.paper, margin: settings.margin), .assemble(pages: [PagePick(source: 0, page: 1, turn: 90)]),
                          settings.reading, .compress(settings.pictureLevel)])
    }

    /// The pages of a TIFF are joined whole, then put into the user's order.
    @Test func pagesOfOnePictureCanLieApart() async throws {
        let table = PageTable(takesDocuments: false), fax = folder.fax("fax", pages: 3), photo = folder.fax("photo", pages: 1)
        await table.add([fax, photo])
        #expect(table.pages.map(\.number) == [1, 2, 3, 1])
        var settings = Settings()
        (settings.readsPictures, settings.shrinksPictures) = (false, false)
        #expect(PicturesView.steps(for: table, settings).count == 1)
        table.move([table.pages[3].id], before: table.pages[1].id)
        table.remove([table.pages[2].id])
        #expect(PicturesView.steps(for: table, settings).last == .assemble(pages: [1, 4, 3].map { PagePick(source: 0, page: $0) }))
    }

    @Test func whatCannotBeUsedSaysSo() async throws {
        let letter = folder.url.appendingPathComponent("letter.docx"), empty = folder.url.appendingPathComponent("Empty"), mixed = folder.url.appendingPathComponent("Mixed")
        try Data().write(to: letter)
        for made in [empty, mixed] { try FileManager.default.createDirectory(at: made, withIntermediateDirectories: false) }
        try FileManager.default.moveItem(at: folder.fax("photo", pages: 1), to: mixed.appendingPathComponent("photo.tiff"))
        let table = PageTable()
        await table.add([letter, empty, mixed])
        #expect(table.pages.count == 1 && table.problems.map(\.url) == [letter, empty])
        #expect(table.problems.allSatisfy { $0.failure.code == .unsupported })

        let shelf = FileShelf()
        shelf.refuse(shelf.add([letter]))
        shelf.refuse([letter])
        #expect(shelf.entries.count == 1 && shelf.entries[0].state == .failed(Failure(.unsupported)) && !shelf.isBusy)
    }

    /// Written over, the file would have other pages under the same numbers.
    @Test func aFileOnTheTableIsNotWrittenOver() async throws {
        let table = PageTable(), file = folder.document("One", pages: 3), link = folder.url.appendingPathComponent("link.pdf")
        await table.add([file])
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(table.holds(file) && table.holds(link))
        #expect(!table.holds(folder.document("Two", pages: 1)) && !table.holds(folder.url.appendingPathComponent("New.pdf")))
    }

    @Test func aFileCanBeReadAgainInAnotherLanguage() throws {
        let file = folder.document("One", pages: 1), entry = FileShelf.Entry(url: file, size: 1)
        let english = Job.Action.recognise(languages: ["en-US"], fixTones: true), french = Job.Action.recognise(languages: ["fr-FR"], fixTones: true)
        var item = WorkQueue.Item(kind: .read, title: "", sources: [entry.source], steps: [english])
        #expect(item.counts(for: entry, reading: french))
        (item.state, item.started) = (.finished(.init()), Date())
        #expect(item.counts(for: entry, reading: english) && !item.counts(for: entry, reading: french))
        item.started = entry.added.addingTimeInterval(-1)
        #expect(!item.counts(for: entry, reading: english))
    }

    @Test(arguments: [("5", 5), (" 12 ", 12), ("", 0), ("two", 0), ("-3", -3)]) func pagesInAFile(text: String, count: Int) { #expect(SplitSheet.number(text) == count) }

    // MARK: - Figures

    @Test(arguments: [("5", 5_000_000), ("2,5", 2_500_000), (" 2.5 ", 2_500_000), ("0", nil), ("-1", nil), ("", nil), ("five", nil), ("nan", nil), ("1e9", nil)] as [(String, Int?)])
    func aSizeToStayUnder(text: String, bytes: Int?) { #expect(CompressView.bytes(text) == bytes) }

    @Test func pagesFillUpWhileTheyAreRead() {
        let hasText = [true, false, false, true, false, false]
        #expect(ReadView.sheets(hasText: hasText, read: 0, isWorking: false) == [.hadText, .picture, .picture, .hadText, .picture, .picture])
        #expect(ReadView.sheets(hasText: hasText, read: 1, isWorking: true) == [.hadText, .read, .reading, .hadText, .reading, .picture])
        #expect(ReadView.sheets(hasText: hasText, read: .max, isWorking: false) == [.hadText, .read, .read, .hadText, .read, .read])
    }

    @Test func manyPagesShareABar() {
        #expect(PageWeights.grouped([1, 2, 3], to: 5) == [1, 2, 3])
        #expect(PageWeights.grouped([1, 3, 5, 7], to: 2) == [2, 6])
        let bars = PageWeights.grouped((0..<1000).map(Double.init), to: 173)
        #expect(bars.count == 173)
        #expect(bars == bars.sorted())
    }

    // MARK: - Pictures of pages

    @Test func pagesAreDrawnUprightAndDrawnAnewAfterAChange() async throws {
        let pictures = Thumbnails(), file = folder.document("One", pages: 1), source = Source(path: file.path)
        #expect(try await pictures.open(source).pageCount == 1)
        let first = try #require(await pictures.picture(of: source, page: 1, size: 400))
        #expect(first.width == 300 && first.height == 400)
        #expect(await pictures.picture(of: source, page: 1, size: 400) === first)
        #expect(await pictures.picture(of: source, page: 2, size: 400) == nil)

        // Another document takes its place under the same name.
        try FileManager.default.removeItem(at: file)
        _ = folder.document("One", pages: 3)
        #expect(try await pictures.open(source).pageCount == 3)
        #expect(await pictures.picture(of: source, page: 1, size: 400) !== first)
        // More pages than a document is kept open for.
        for round in 0..<70 { #expect(await pictures.picture(of: source, page: round % 3 + 1, size: 100 + round) != nil) }
    }

    @Test func aFileThatDoesNotOpenTellsWhy() async throws {
        let pictures = Thumbnails(), text = folder.url.appendingPathComponent("text.pdf"), cut = folder.url.appendingPathComponent("cut.pdf")
        try Data("not a document".utf8).write(to: text)
        try Data("%PDF-1.7\nnothing else".utf8).write(to: cut)
        await #expect(throws: Failure(.notAPDF)) { try await pictures.open(Source(path: text.path)) }
        await #expect(throws: Failure(.damaged)) { try await pictures.open(Source(path: cut.path)) }
        await #expect(throws: Failure(.unreadable)) { try await pictures.open(Source(path: "/nowhere.pdf")) }
    }

    // MARK: - Words

    /// With the same things to fill in. The English table holds only what the
    /// key does not say already: the plurals.
    @Test func everyStringIsInVietnamese() throws {
        func table(_ language: String) throws -> [String: String] {
            let folder = try #require(Bundle.main.url(forResource: language, withExtension: "lproj"))
            var words = (NSDictionary(contentsOf: folder.appendingPathComponent("Localizable.strings")) as? [String: String]) ?? [:]
            for (key, value) in (NSDictionary(contentsOf: folder.appendingPathComponent("Localizable.stringsdict")) as? [String: Any]) ?? [:] {
                words[key] = String(describing: value)
            }
            return words
        }
        func places(_ text: String) -> Int { text.replacingOccurrences(of: "%%", with: "").matches(of: /%(\d+\$)?(@|lld|arg)/).count }
        let english = try table("en"), vietnamese = try table("vi")
        #expect(vietnamese.count > 200)
        #expect(Set(english.keys).subtracting(vietnamese.keys).isEmpty)
        for (key, words) in vietnamese {
            #expect(!words.isEmpty, "\(key)")
            if english[key] == nil { #expect(places(key) == places(words), "\(key)") }
        }
    }

    @Test func everythingBuiltWhileRunningHasItsWords() {
        for failure in Failure.Code.allCases { #expect(!"\(failure.message)".isEmpty) }
        for kind in WorkQueue.Kind.allCases { #expect(NSImage(systemSymbolName: kind.symbol, accessibilityDescription: nil) != nil, "\(kind)") }
        for page in AppPage.allCases { #expect(NSImage(systemSymbolName: page.systemImage, accessibilityDescription: nil) != nil, "\(page)") }
    }

    // MARK: - Finder

    @Test func servicesTakeFilesAndNothingElse() {
        let board = NSPasteboard.withUniqueName(), file = folder.document("One", pages: 1)
        defer { board.releaseGlobally() }
        board.clearContents()
        board.writeObjects([file as NSURL, URL(string: "https://example.com/a.pdf")! as NSURL])
        #expect(FinderServices.files(on: board).map(\.lastPathComponent) == ["One.pdf"])
        #expect(FileShelf.documents(in: folder.url).map(\.lastPathComponent) == ["One.pdf"])
    }

    /// Finder looks the entries up by these names.
    @Test func everyServiceHasItsMethod() throws {
        let services = try #require(Bundle.main.object(forInfoDictionaryKey: "NSServices") as? [[String: Any]])
        #expect(services.count == 3)
        for service in services {
            let message = try #require(service["NSMessage"] as? String)
            #expect(FinderServices().responds(to: Selector(message + ":userData:error:")), "\(message)")
        }
    }
}
