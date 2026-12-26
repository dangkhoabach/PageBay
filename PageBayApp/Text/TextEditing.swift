import CoreGraphics
import Foundation
import Observation
import PageBayCore

/// Paragraphs changed on their page, on every file of the shelf.
///
/// Every page that is being changed is a small file of its own. A change is
/// really made in it, so that what one sees is what the result will be, and a
/// step back is the file from before.
@MainActor
@Observable
final class TextEditing: Steps {
    static let shared = TextEditing()

    struct Page: Hashable { let file: UUID, number: Int }
    struct Version {
        let id = UUID()
        let source: Source
        /// Of the upright page, in points.
        let size: CGSize
        let blocks: [TextBlock]
        /// What made it of the one before, and what came of that.
        var edits: [TextEdit] = []
        var note: EditNote?
    }
    private struct History {
        let added: Date
        var versions: [Version]
        var at = 0
        var rounds: [[TextEdit]] { versions[...at].map(\.edits).filter { !$0.isEmpty } }
    }

    private var pages: [Page: History] = [:]
    private var past: [Page] = []
    private var future: [Page] = []
    private var delivered: [UUID: [Int: [[TextEdit]]]] = [:]
    private(set) var failure: (page: Page, code: Failure.Code)?
    private(set) var isBusy = false
    /// Something is being typed that is not on the page yet.
    var hasDraft = false
    /// A click where there is no text begins some.
    var writesAnywhere = false
    /// How the words that are chosen look, while there is somewhere to type.
    var style: TextStyle?
    var alignment = TextBlock.Alignment.left
    @ObservationIgnored weak var canvas: EditCanvas?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private let shelf: FileShelf
    @ObservationIgnored private let stage: Stage
    @ObservationIgnored private let engine: Engine

    init(shelf: FileShelf = .shared, stage: Stage = .shared, engine: Engine = .quick) { (self.shelf, self.stage, self.engine) = (shelf, stage, engine) }

    // MARK: - Pages

    func version(of entry: FileShelf.Entry, page: Int) -> Version? {
        guard let history = pages[Page(file: entry.id, number: page)], history.added == entry.added else { return nil }
        return history.versions[history.at]
    }

    /// Reads the paragraphs of a page, unless that is done.
    func load(_ entry: FileShelf.Entry, page: Int) async {
        if pages.contains(where: { $0.key.file == entry.id && $0.value.added != entry.added }) {
            // Another file is there now.
            pages = pages.filter { $0.key.file != entry.id }
            (past, future) = (past.filter { $0.file != entry.id }, future.filter { $0.file != entry.id })
        }
        let key = Page(file: entry.id, number: page)
        guard pages[key] == nil else { return }
        do {
            let source = try await keep(engine.run(Job(sources: [entry.source], action: .split(groups: [[page]]))), entry)
            let blocks = try await engine.run(Job(sources: [source], action: .paragraphs(page: 1))).paragraphs ?? []
            if pages[key] == nil { pages[key] = History(added: entry.added, versions: [Version(source: source, size: Self.size(of: source), blocks: blocks)]) }
        } catch let error as Failure { failure = (key, error.code) } catch {}
    }

    private static func size(of source: Source) -> CGSize {
        guard let document = CGPDFDocument(URL(fileURLWithPath: source.path) as CFURL), document.isUnlocked || document.unlockWithPassword(source.password ?? ""), let page = document.page(at: 1) else { return CGSize(width: 595, height: 842) }
        let box = page.getBoxRect(.cropBox)
        return page.rotationAngle % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
    }

    /// Out of the job's folder, which is not kept.
    private func keep(_ outcome: Outcome, _ entry: FileShelf.Entry) throws -> Source {
        guard let file = outcome.files.first.map(URL.init(fileURLWithPath:)) else { throw Failure(.toolFailed) }
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: Engine.drafts, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let kept = Engine.drafts.appendingPathComponent(UUID().uuidString + ".pdf")
        try FileManager.default.moveItem(at: file, to: kept)
        return Source(path: kept.path, password: entry.password)
    }

    // MARK: - Changes

    func change(_ edit: TextEdit, on entry: FileShelf.Entry, page: Int) { make(on: entry, page) { _ in [edit] } }

    private func make(on entry: FileShelf.Entry, _ page: Int, _ edits: @escaping (Version) -> [TextEdit]) {
        let key = Page(file: entry.id, number: page), before = work
        (isBusy, failure) = (true, nil)
        work = Task {
            await before?.value
            defer { isBusy = false }
            guard let history = pages[key], history.added == entry.added else { return }
            let now = history.versions[history.at], edits = edits(now)
            do {
                let outcome = try await engine.run(Job(sources: [now.source], action: .edit(edits))), source = try keep(outcome, entry)
                let blocks = try await engine.run(Job(sources: [source], action: .paragraphs(page: 1))).paragraphs ?? []
                forgetFuture()
                var note = outcome.notes?.first
                // The core tells of where the others were before.
                if edits.count > 1 { note?.isCrowded = false }
                pages[key]?.versions.append(Version(source: source, size: Self.size(of: source), blocks: blocks, edits: edits, note: note))
                pages[key]?.at += 1
                past.append(key)
            } catch let error as Failure { failure = (key, error.code) } catch {}
        }
    }

    // MARK: - Making room

    /// What moves so that the last change on this page no longer runs into
    /// what stands below it: only as many paragraphs as it takes.
    func room(on entry: FileShelf.Entry, page: Int) -> [TextEdit]? {
        guard let history = pages[Page(file: entry.id, number: page)], history.at > 0, case let last = history.versions[history.at], last.note?.isCrowded == true,
              let note = last.note, note.grown > 0, last.edits.count == 1, let block = history.versions[history.at - 1].blocks.first(where: { $0.id == note.block }) else { return nil }
        let below = history.versions[history.at - 1].blocks.filter { $0.id != block.id && $0.angle == 0 && $0.frame.maxY < block.frame.midY && $0.frame.minX < block.room.maxX && $0.frame.maxX > block.room.minX }
        guard let moves = Self.moves(below, from: block.frame.minY, to: block.frame.minY - note.grown, height: last.size.height), !moves.isEmpty else { return nil }
        return last.edits + moves
    }

    /// From top to bottom, each as far as the one above it makes it go. A gap
    /// wider than a line takes some of it up. nil when the page is too short,
    /// or something in the way cannot be moved.
    static func moves(_ blocks: [TextBlock], from old: Double, to new: Double, height: Double) -> [TextEdit]? {
        var moves: [TextEdit] = [], was = old, now = new, rest = blocks.sorted { $0.frame.maxY > $1.frame.maxY }[...]
        while let first = rest.first {
            // Those beside each other go together.
            var row = [first], bottom = first.frame.minY
            rest = rest.dropFirst()
            while let next = rest.first, next.frame.maxY > bottom + 0.002 {
                row.append(next)
                bottom = min(bottom, next.frame.minY)
                rest = rest.dropFirst()
            }
            let gap = min(max(0, was - first.frame.maxY), first.leading / height * 0.7), way = first.frame.maxY - (now - gap)
            guard way > 0.0005 else { break }
            guard bottom - way > 0.02, row.allSatisfy({ !$0.isLocked }) else { return nil }
            moves += row.map { TextEdit(page: 1, block: $0.id, before: $0.text, runs: $0.runs, alignment: $0.alignment, shift: CGPoint(x: 0, y: -way)) }
            (was, now) = (bottom, bottom - way)
        }
        return moves
    }

    /// The last change once more, with everything below it moved down.
    func makeRoom(on entry: FileShelf.Entry, page: Int) {
        guard let edits = room(on: entry, page: page) else { return }
        let key = Page(file: entry.id, number: page)
        // One step for both: taken back, both are gone.
        undo()
        guard pages[key]?.at != nil else { return }
        make(on: entry, page) { _ in edits }
    }

    private func forgetFuture() {
        for key in Set(future) {
            guard let history = pages[key] else { continue }
            for version in history.versions[(history.at + 1)...] { try? FileManager.default.removeItem(atPath: version.source.path) }
            pages[key]?.versions = Array(history.versions[...history.at])
        }
        future = []
    }

    /// Puts what is being typed on the page, and waits until it is there.
    func settle() async {
        canvas?.commit()
        await work?.value
    }

    var canUndo: Bool { !past.isEmpty && !isBusy }
    var canRedo: Bool { !future.isEmpty && !isBusy }

    func undo() {
        guard canUndo, let key = past.popLast() else { return }
        future.append(key)
        pages[key]?.at -= 1
        show(key)
    }

    func redo() {
        guard canRedo, let key = future.popLast() else { return }
        past.append(key)
        pages[key]?.at += 1
        show(key)
    }

    private func show(_ key: Page) {
        failure = nil
        if shelf.entries.contains(where: { $0.id == key.file }), stage.entry?.id != key.file || stage.page != key.number { stage.show(key.file, page: key.number) }
    }

    /// Pages with changes, and how many there are.
    func changes(of entry: FileShelf.Entry) -> [(page: Int, count: Int)] {
        pages.filter { $0.key.file == entry.id && $0.value.added == entry.added && $0.value.at > 0 }.map { ($0.key.number, $0.value.at) }.sorted { $0.0 < $1.0 }
    }

    /// What one may want to know of the changes still there on this page.
    func notes(of entry: FileShelf.Entry, page: Int) -> [EditNote] {
        guard let history = pages[Page(file: entry.id, number: page)] else { return [] }
        return history.versions[...history.at].compactMap(\.note)
    }

    // MARK: - The results

    private func edits(of entry: FileShelf.Entry) -> [Int: [[TextEdit]]] {
        pages.filter { $0.key.file == entry.id && $0.value.added == entry.added && $0.value.at > 0 }.reduce(into: [:]) { $0[$1.key.number] = $1.value.rounds }
    }

    var isUnsaved: Bool {
        hasDraft || shelf.entries.contains {
            let edits = edits(of: $0)
            return !edits.isEmpty && edits != delivered[$0.id]
        }
    }

    /// The same changes in the document itself, in rounds: a page's second
    /// change is about the page as the first one left it.
    func jobs() -> [WorkQueue.Item] {
        shelf.ready.compactMap { entry in
            let edits = edits(of: entry), rounds = edits.values.map(\.count).max() ?? 0
            guard rounds > 0 else { return nil }
            let steps = (0..<rounds).map { round in
                Job.Action.edit(edits.sorted { $0.key < $1.key }.flatMap { page, list in
                    (list.indices.contains(round) ? list[round] : []).map { edit in
                        var edit = edit
                        edit.page = page
                        return edit
                    }
                })
            }
            return .init(kind: .edit, title: entry.name, sources: [entry.source], steps: steps)
        }
    }

    func markDelivered() { delivered = Dictionary(uniqueKeysWithValues: shelf.entries.map { ($0.id, edits(of: $0)) }) }
}
