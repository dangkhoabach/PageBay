import Foundation
import PageBayCore
import PDFKit
import Testing
@testable import PageBay

/// With the helpers inside the built app, sandbox included.
@MainActor
@Suite(.serialized) struct WorkTests {
    let folder = Folder()
    private static let engine = Engine(name: "tests")

    private func queue(_ change: (inout Settings) -> Void = { _ in }) -> WorkQueue {
        var settings = Settings()
        change(&settings)
        // Not the user's Trash.
        return WorkQueue(engine: Self.engine, settings: { settings }, trash: { try FileManager.default.removeItem(at: $0) })
    }

    private func finish(_ queue: WorkQueue) async throws {
        for _ in 0..<600 where !queue.open.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        try #require(queue.open.isEmpty)
    }

    private func item(_ kind: WorkQueue.Kind, _ urls: [URL], _ steps: Job.Action..., to destination: WorkQueue.Destination = .automatic, parts: [String] = []) -> WorkQueue.Item {
        WorkQueue.Item(kind: kind, title: "x", sources: urls.map { Source(path: $0.path) }, steps: steps, destination: destination, partNames: parts)
    }

    private func files(_ item: WorkQueue.Item) -> [String]? {
        if case .finished(let result) = item.state { result.files.map { $0.lastPathComponent.precomposedStringWithCanonicalMapping } } else { nil }
    }

    @Test func aResultLandsNextToTheOriginalUnderANewName() async throws {
        let queue = queue(), file = folder.document("Hợp đồng", pages: 2), before = try Data(contentsOf: file)
        queue.add([item(.clean, [file], .clean(information: true, flatten: false)), item(.clean, [file], .clean(information: true, flatten: false))])
        try await finish(queue)
        let note = WorkQueue.Kind.clean.note
        #expect(folder.names == ["Hợp đồng (\(note)) 2.pdf", "Hợp đồng (\(note)).pdf", "Hợp đồng.pdf"])
        #expect(try Data(contentsOf: file) == before)
    }

    @Test func aBatchGoesOnAfterOneFileFails() async throws {
        let queue = queue(), broken = folder.url.appendingPathComponent("broken.pdf")
        try Data("not a document".utf8).write(to: broken)
        queue.add([item(.flatten, [broken], .clean(information: false, flatten: true)), item(.flatten, [folder.document("Good", pages: 1)], .clean(information: false, flatten: true))])
        try await finish(queue)
        guard case .failed(let failure) = queue.items[0].state else { Issue.record("the broken file did not fail"); return }
        #expect(failure.code == .notAPDF)
        #expect(files(queue.items[1])?.count == 1)
    }

    /// What qpdf complains about has to come through the sandbox too.
    @Test func aSignatureThatDoesNotHoldIsNotDelivered() async throws {
        let queue = queue(), file = folder.document("Hợp đồng", pages: 1)
        var item = item(.sign, [file], .prepareSignature(SignatureRequest(name: "Ký")))
        item.seal = { _ in }
        queue.add([item])
        try await finish(queue)
        guard case .failed(let failure) = queue.items[0].state else { Issue.record("it was delivered"); return }
        #expect(failure.code == .toolFailed && folder.names == ["Hợp đồng.pdf"])
    }

    @Test func aFileBeyondRepairIsCalledDamaged() async throws {
        let queue = queue(), broken = folder.url.appendingPathComponent("broken.pdf")
        try Data("%PDF-1.7\nnothing else".utf8).write(to: broken)
        queue.add([item(.compress, [broken], .compress(.medium))])
        try await finish(queue)
        guard case .failed(Failure(.damaged)) = queue.items[0].state else { Issue.record("\(queue.items[0].state)"); return }
    }

    @Test func aLockedFileIsAskedForAndThenDone() async throws {
        let queue = queue(), file = folder.document("Secret", pages: 1), locked = folder.url.appendingPathComponent("Locked.pdf")
        queue.add([item(.lock, [file], .lock(Lock(password: "open sesame")), to: .file(locked))])
        try await finish(queue)
        queue.add([item(.unlock, [locked], .removePassword)])
        try await finish(queue)
        guard case .failed(Failure(.needsPassword)) = queue.items[1].state else { Issue.record("no password was asked for"); return }
        queue.retry(queue.items[1].id, password: "open sesame")
        try await finish(queue)
        let open = folder.url.appendingPathComponent(try #require(files(queue.items[1])?.first))
        #expect(PDFDocument(url: open)?.isLocked == false)
        // Its own name for a locked copy goes when the password does.
        queue.add([item(.lock, [file], .lock(Lock(password: "open sesame")))])
        try await finish(queue)
        let copy = folder.url.appendingPathComponent(try #require(files(queue.items[2])?.first))
        queue.add([WorkQueue.Item(kind: .unlock, title: "", sources: [Source(path: copy.path, password: "open sesame")], steps: [.removePassword])])
        try await finish(queue)
        #expect(files(queue.items[3]) == ["Secret (\(WorkQueue.Kind.unlock.note)).pdf"])
    }

    @Test func theOriginalIsReplacedOnlyWhenAskedTo() async throws {
        let queue = queue { $0.replacesOriginals = true }, file = folder.document("Report", pages: 2)
        let before = try Data(contentsOf: file)
        queue.add([item(.clean, [file], .clean(information: true, flatten: false))])
        try await finish(queue)
        #expect(folder.names == ["Report.pdf"])
        #expect(try Data(contentsOf: file) != before)
        // A locked copy is another document: the original stays.
        queue.add([item(.lock, [file], .lock(Lock(password: "abc")))])
        try await finish(queue)
        #expect(folder.names == ["Report (\(WorkQueue.Kind.lock.note)).pdf", "Report.pdf"])
    }

    /// Whatever Settings say about originals: these are other documents.
    @Test func exportsStandBesideTheOriginal() async throws {
        let queue = queue { $0.replacesOriginals = true }, file = folder.document("Bảng giá", pages: 1), before = try Data(contentsOf: file)
        queue.add(ExportFormat.allCases.map { item($0.kind, [file], Settings().export($0)) })
        try await finish(queue)
        #expect(queue.items.compactMap(files).joined().sorted() == ["Bảng giá.docx", "Bảng giá.html", "Bảng giá.md", "Bảng giá.xlsx"])
        #expect(try Data(contentsOf: file) == before)
    }

    @Test func severalResultsGetAFolderOrTheChosenOne() async throws {
        let queue = queue(), file = folder.document("Book", pages: 3), chosen = folder.url.appendingPathComponent("Parts")
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        queue.add([item(.toPictures, [file], .pagesToPictures(PictureExport(format: .png, resolution: 72))),
                   item(.split, [file], .split(groups: [[1], [2, 3]]), to: .folder(chosen), parts: ["1", "2-3"])])
        try await finish(queue)
        let made = folder.url.appendingPathComponent("Book (\(WorkQueue.Kind.toPictures.note))")
        #expect(try FileManager.default.contentsOfDirectory(atPath: made.path).sorted() == ["Book (1).png", "Book (2).png", "Book (3).png"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: chosen.path).sorted() == ["Book (1).pdf", "Book (2-3).pdf"])
    }

    @Test func aFileThePanelAskedAboutIsReplaced() async throws {
        let queue = queue(), old = folder.document("Old", pages: 1)
        queue.add([item(.join, [folder.document("A", pages: 1), folder.document("B", pages: 2)],
                        .assemble(pages: [PagePick(source: 1, page: 2), PagePick(source: 0, page: 1)]), to: .file(old))])
        try await finish(queue)
        #expect(PDFDocument(url: old)?.pageCount == 2)
        #expect(folder.names == ["A.pdf", "B.pdf", "Old.pdf"])
    }

    @Test func aFolderThatMayNotBeChangedLeavesTheOriginalAlone() async throws {
        let file = folder.document("One", pages: 1), before = try Data(contentsOf: file), queue = queue { $0.replacesOriginals = true }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.url.path) }
        queue.add([item(.clean, [file], .clean(information: true, flatten: false))])
        try await finish(queue)
        guard case .failed(let failure) = queue.items[0].state else { Issue.record("\(queue.items[0].state)"); return }
        #expect(failure.code == .cannotWrite)
        #expect(folder.names == ["One.pdf"])
        #expect(try Data(contentsOf: file) == before)
    }

    @Test func stoppingTheRunningJobLeavesNothingAndLetsTheNextRun() async throws {
        let queue = queue(), long = folder.document("Long", pages: 300)
        queue.add([item(.toPictures, [long], .pagesToPictures(PictureExport(format: .png, resolution: 300))),
                   item(.clean, [folder.document("Next", pages: 1)], .clean(information: true, flatten: false))])
        for _ in 0..<400 {
            if case .working(let done, _) = queue.items[0].state, done > 0 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        queue.remove(queue.items[0].id)
        try await finish(queue)
        #expect(queue.items.count == 1 && files(queue.items[0])?.count == 1)
        #expect(!folder.names.contains { $0.hasPrefix("Long (") || $0.hasPrefix(".PageBay") })
    }

    @Test func theShelfTellsWhatAFileIsMadeOf() async throws {
        let shelf = FileShelf(engine: Self.engine)
        shelf.showsSizes = true
        #expect(shelf.add([folder.document("Plain", pages: 3), URL(fileURLWithPath: "/tmp/picture.png")]).map(\.lastPathComponent) == ["picture.png"])
        #expect(shelf.add([folder.url]).isEmpty && shelf.entries.count == 1)
        for _ in 0..<400 where shelf.entries[0].estimates == nil { try await Task.sleep(for: .milliseconds(50)) }
        let facts = try #require(shelf.entries[0].inspection)
        #expect(facts.pages.count == 3 && facts.pages.allSatisfy { $0.hasText && $0.pictures == 0 })
        #expect(shelf.entries[0].estimates?.count == CompressionLevel.allCases.count)
    }

    /// Reading text needs a model the system keeps in a folder outside ours,
    /// which the sandbox has to let through.
    @Test func textIsReadInsideTheSandbox() async throws {
        let pictures = folder.url.appendingPathComponent("scan.pdf")
        let queue = queue(), file = folder.document("Readable words", pages: 1)
        queue.add([item(.toPictures, [file], .pagesToPictures(PictureExport(format: .png, resolution: 150)), to: .folder(folder.url), parts: ["p"])])
        try await finish(queue)
        let picture = folder.url.appendingPathComponent("Readable words (p).png")
        queue.add([item(.fromPictures, [picture], .picturesToPDF(paper: .a4, margin: 0), .recognise(languages: ["en-US"], fixTones: false), to: .file(pictures))])
        try await finish(queue)
        #expect(PDFDocument(url: pictures)?.string?.contains("Readable") == true)
    }
}
