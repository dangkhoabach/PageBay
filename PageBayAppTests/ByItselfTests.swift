import AppIntents
import PageBayCore
import PDFKit
import Testing
@testable import PageBay

/// Work nobody waits for in the window: watched folders and Shortcuts.
@MainActor
@Suite(.serialized) struct ByItselfTests {
    let folder = Folder()
    private static let engine = Engine(name: "by itself")

    // MARK: - Watched folders

    @MainActor
    private final class Watch {
        let folder = Folder(), home = Folder()
        let queue: WorkQueue, store: SettingsStore
        private(set) var watcher: Watcher

        init() {
            let store = SettingsStore(file: home.url.appendingPathComponent("settings.json"))
            self.store = store
            queue = WorkQueue(engine: ByItselfTests.engine, settings: { store.settings })
            watcher = Watcher(queue: queue, store: store, patience: .milliseconds(150))
        }

        /// As after a new start of the app.
        func begin() {
            watcher = Watcher(queue: queue, store: store, patience: .milliseconds(150))
            watcher.start()
        }

        var id: UUID { store.settings.watched[0].id }
        var results: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.url.path + "/PageBay")) ?? []).sorted() }

        func wait(until isTrue: () -> Bool) async throws {
            for _ in 0..<160 where !isTrue() { try await Task.sleep(for: .milliseconds(50)) }
        }

        /// Long enough for a file that should be left alone to be taken.
        func pause() async throws { try await Task.sleep(for: .milliseconds(700)) }
    }

    @Test func onlyNewFilesAreTakenAndTheirOriginalsStay() async throws {
        let watch = Watch(), old = watch.folder.document("Old", pages: 1)
        #expect(watch.watcher.add(watch.folder.url) && !watch.watcher.add(watch.folder.url))
        (watch.store.settings.watched[0].reads, watch.store.settings.watched[0].archives) = (false, true)
        try FileManager.default.createDirectory(at: watch.folder.url.appendingPathComponent("Inside"), withIntermediateDirectories: false)
        try FileManager.default.copyItem(at: old, to: watch.folder.url.appendingPathComponent("Inside/Deep.pdf"))
        try Data("words".utf8).write(to: watch.folder.url.appendingPathComponent("notes.txt"))
        let new = watch.folder.document("Mới", pages: 2), before = try Data(contentsOf: new)
        try await watch.wait { watch.results.count == 1 }
        try await watch.pause()
        #expect(watch.results.map(\.precomposedStringWithCanonicalMapping) == ["Mới.pdf"] && watch.queue.items.count == 1)
        #expect(try Data(contentsOf: new) == before)
        #expect(watch.queue.items.allSatisfy { $0.isByItself })

        // After a restart nothing is done twice, but what came meanwhile is.
        _ = watch.folder.document("Meanwhile", pages: 1)
        watch.begin()
        try await watch.wait { watch.results.count == 2 }
        try await watch.pause()
        #expect(watch.queue.items.count == 2 && watch.results.contains("Meanwhile.pdf"), "\(watch.results)")
    }

    @Test func aFileIsTakenOnceItHasStoppedGrowing() async throws {
        let watch = Watch(), whole = try Data(contentsOf: folder.document("Long", pages: 40)), target = watch.folder.url.appendingPathComponent("Long.pdf")
        watch.watcher.add(watch.folder.url)
        (watch.store.settings.watched[0].reads, watch.store.settings.watched[0].archives) = (false, true)
        FileManager.default.createFile(atPath: target.path, contents: nil)
        let handle = try FileHandle(forWritingTo: target)
        for part in 0..<8 {
            try handle.write(contentsOf: whole[(whole.count * part / 8)..<(whole.count * (part + 1) / 8)])
            #expect(watch.queue.items.isEmpty)
            // Once it even stands still for longer than a copy that is done.
            try await Task.sleep(for: .milliseconds(part == 4 ? 600 : 60))
        }
        try handle.close()
        try await watch.wait { watch.results == ["Long.pdf"] }
        #expect(PDFDocument(url: watch.folder.url.appendingPathComponent("PageBay/Long.pdf"))?.pageCount == 40)
        #expect(watch.queue.items.count == 1)
    }

    @Test func whatComesWhileItIsOffIsLeftAlone() async throws {
        let watch = Watch()
        watch.watcher.add(watch.folder.url)
        (watch.store.settings.watched[0].reads, watch.store.settings.watched[0].archives) = (false, true)
        #expect(watch.watcher.isOn)
        watch.watcher.turn(watch.id, on: false)
        #expect(!watch.watcher.isOn)
        _ = watch.folder.document("Private", pages: 1)
        try await watch.pause()
        watch.watcher.turn(watch.id, on: true)
        _ = watch.folder.document("Scan", pages: 1)
        try await watch.wait { !watch.results.isEmpty }
        try await watch.pause()
        #expect(watch.results == ["Scan.pdf"] && watch.queue.items.count == 1)
        watch.watcher.remove(watch.id)
        _ = watch.folder.document("After", pages: 1)
        try await watch.pause()
        #expect(watch.queue.items.count == 1 && !watch.watcher.isOn)
    }

    @Test func aFolderThatIsGoneSaysSoAndComesBack() async throws {
        let watch = Watch(), away = watch.home.url.appendingPathComponent("away")
        watch.watcher.add(watch.folder.url)
        (watch.store.settings.watched[0].reads, watch.store.settings.watched[0].archives) = (false, true)
        try FileManager.default.moveItem(at: watch.folder.url, to: away)
        try await watch.wait { !watch.watcher.missing.isEmpty }
        #expect(watch.watcher.missing == [watch.id])
        try FileManager.default.moveItem(at: away, to: watch.folder.url)
        _ = watch.folder.document("Back", pages: 1)
        watch.watcher.start()
        #expect(watch.watcher.missing.isEmpty)
        try await watch.wait { !watch.results.isEmpty }
        #expect(watch.results == ["Back.pdf"])
    }

    @Test func theWordsAreReadBeforePicturesLoseAnything() {
        var watched = WatchedFolder(path: "/x"), settings = Settings()
        settings.fixTones = false
        #expect(Watcher.item(for: "a.pdf", in: watched, settings)?.steps == [settings.reading])
        (watched.level, watched.archives) = (.strong, true)
        #expect(Watcher.item(for: "a.pdf", in: watched, settings)?.steps == [settings.reading, .compress(.strong), .archive])
        (watched.reads, watched.level, watched.archives) = (false, nil, false)
        #expect(Watcher.item(for: "a.pdf", in: watched, settings) == nil)
    }

    // MARK: - Shortcuts

    private func file(_ name: String, pages: Int) throws -> IntentFile {
        IntentFile(data: try Data(contentsOf: folder.document(name, pages: pages)), filename: name + ".pdf", type: .pdf)
    }

    @Test func actionsHandFilesOn() async throws {
        let one = try file("One", pages: 3), two = try file("Two", pages: 2)
        let joined = try await ShortcutWork.join([two, one])
        #expect(PDFDocument(data: joined.data)?.pageCount == 5 && joined.filename == "Two.pdf")
        let parts = try await ShortcutWork.split(joined, every: 2)
        #expect(parts.map { PDFDocument(data: $0.data)?.pageCount } == [2, 2, 1] && parts.map(\.filename) == ["Two (1).pdf", "Two (2).pdf", "Two (3).pdf"])

        let locked = try await ShortcutWork.each([one], [.lock(Lock(password: "secret"))])
        #expect(PDFDocument(data: locked[0].data)?.isLocked == true)
        await #expect(throws: ShortcutFailure.self) { try await ShortcutWork.each(locked, [.removePassword], password: "wrong") }
        await #expect(throws: ShortcutFailure.self) { try await ShortcutWork.join(locked) }
        let open = try await ShortcutWork.each(locked, [.removePassword], password: "secret")
        #expect(PDFDocument(data: open[0].data)?.pageCount == 3)

        let numbered = try await ShortcutWork.each([one, two], [.mark([.numbers(.init(format: "No {n}", first: 7))])])
        #expect(numbered.map { PDFDocument(data: $0.data)?.page(at: 1)?.string?.contains("No 8") } == [true, true])
        // Nothing to read: the file itself comes back.
        #expect(try await ShortcutWork.each([one], [.recognise(languages: ["en-US"], fixTones: false)])[0].data == one.data)
        #expect(!ShortcutWork.isRunning)
        let left = try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
        #expect(!left.contains { $0.hasPrefix("PageBay-shortcut-") })
    }

    @Test func everyChoiceIsOneTheCoreKnows() {
        #expect(LevelChoice.allCases.map(\.level) == CompressionLevel.allCases)
        #expect(PositionChoice.allCases.map(\.position) == Mark.Numbers.Position.allCases)
    }

    // MARK: - Text

    @Test func theTextLiesNextToItsDocument() async throws {
        let queue = WorkQueue(engine: Self.engine, settings: { Settings() }), file = folder.document("Contract", pages: 2)
        queue.add([.init(kind: .toText, title: "x", sources: [Source(path: file.path)], steps: [.recognise(languages: ["en-US"], fixTones: false), .extractText])])
        for _ in 0..<200 where !queue.open.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(folder.names == ["Contract.pdf", "Contract.txt"])
        #expect(try String(contentsOf: folder.url.appendingPathComponent("Contract.txt"), encoding: .utf8).contains("Contract page 2"))
    }
}
