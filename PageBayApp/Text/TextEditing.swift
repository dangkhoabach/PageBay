import AppKit
import Observation
import PageBayCore
import UniformTypeIdentifiers

/// Paragraphs and pictures changed on their page, on every file of the shelf.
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
        let pictures: [PictureBlock]
        /// What made it of the one before, and what came of that.
        var round = Round()
        var note: EditNote?
    }
    /// One change of a page: of its text or of its pictures.
    struct Round: Equatable {
        var texts: [TextEdit] = []
        var pictures: [PictureEdit] = []
        var isEmpty: Bool { texts.isEmpty && pictures.isEmpty }
    }
    private struct History {
        let added: Date
        var versions: [Version]
        var at = 0
        var rounds: [Round] { versions[...at].map(\.round).filter { !$0.isEmpty } }
    }

    private var pages: [Page: History] = [:]
    /// A step can be about several pages at once.
    private var past: [[Page]] = []
    private var future: [[Page]] = []
    private var delivered: [UUID: [Int: [Round]]] = [:]
    private(set) var failure: (page: Page, code: Failure.Code)?
    private(set) var isBusy = false
    /// Something is being typed that is not on the page yet.
    var hasDraft = false
    /// A click where there is no text begins some.
    var writesAnywhere = false
    /// How the words that are chosen look, while there is somewhere to type.
    var style: TextStyle?
    var alignment = TextBlock.Alignment.left
    /// The one that is chosen on the page.
    var picture: PictureBlock?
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
            func without(_ steps: [[Page]]) -> [[Page]] { steps.map { $0.filter { $0.file != entry.id } }.filter { !$0.isEmpty } }
            (past, future) = (without(past), without(future))
        }
        let key = Page(file: entry.id, number: page)
        guard pages[key] == nil else { return }
        do {
            let source = try await keep(engine.run(Job(sources: [entry.source], action: .split(groups: [[page]]))), entry)
            let version = try await read(source)
            if pages[key] == nil { pages[key] = History(added: entry.added, versions: [version]) }
        } catch let error as Failure { failure = (key, error.code) } catch {}
    }

    private func read(_ source: Source) async throws -> Version {
        let blocks = try await engine.run(Job(sources: [source], action: .paragraphs(page: 1))).paragraphs ?? [], pictures = try await engine.run(Job(sources: [source], action: .pictures(page: 1))).pictures ?? []
        return Version(source: source, size: Self.size(of: source), blocks: blocks, pictures: pictures)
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
    func change(_ edits: [PictureEdit], on entry: FileShelf.Entry, page: Int) { make(on: entry, [page]) { _, _ in Round(pictures: edits) } note: { _, _ in nil } }

    private func make(on entry: FileShelf.Entry, _ page: Int, _ edits: @escaping (Version) -> [TextEdit]) {
        make(on: entry, [page]) { version, _ in Round(texts: edits(version)) } note: { notes, edits in
            var note = notes.first
            // The core tells of where the others were before.
            if edits.count > 1 { note?.isCrowded = false }
            return note
        }
    }

    /// One step, whatever the number of pages it is about.
    private func make(on entry: FileShelf.Entry, _ numbers: [Int], _ change: @escaping (Version, Int) -> Round, note: @escaping ([EditNote], [TextEdit]) -> EditNote?) {
        let before = work
        (isBusy, failure) = (true, nil)
        work = Task {
            await before?.value
            defer { (isBusy, progress) = (false, nil) }
            var step: [Page] = []
            for (done, number) in numbers.enumerated() {
                if numbers.count > 1 { progress = (done, numbers.count) }
                let key = Page(file: entry.id, number: number)
                await load(entry, page: number)
                guard let history = pages[key], history.added == entry.added else { continue }
                let now = history.versions[history.at], round = change(now, number)
                guard !round.isEmpty else { continue }
                do {
                    let outcome = try await engine.run(Job(sources: [now.source], action: round.pictures.isEmpty ? .edit(round.texts) : .editPictures(round.pictures)))
                    var version = try await read(keep(outcome, entry))
                    (version.round, version.note) = (round, note(outcome.notes ?? [], round.texts))
                    if step.isEmpty { forgetFuture() }
                    pages[key]?.versions.append(version)
                    pages[key]?.at += 1
                    step.append(key)
                } catch let error as Failure { failure = (key, error.code) } catch {}
            }
            if !step.isEmpty { past.append(step) }
        }
    }

    // MARK: - Finding and replacing

    var wanted = "" { didSet { if wanted != oldValue { search() } } }
    var replacement = ""
    var wholeWords = false { didSet { if wholeWords != oldValue { search() } } }
    /// Pages done of those a step is about, while there are several.
    private(set) var progress: (done: Int, total: Int)?
    private(set) var isSearching = false
    /// In the document as it came.
    private var found: (added: Date, words: String, wholeWords: Bool, places: [Occurrence])?
    @ObservationIgnored private var searching: Task<Void, Never>?

    /// Looks through the document in front once more.
    func search() {
        searching?.cancel()
        guard let entry = stage.entry, entry.inspection != nil, wanted.contains(where: { !$0.isWhitespace }) else { return (found, isSearching) = (nil, false) }
        if let found, found.added == entry.added, found.words == wanted, found.wholeWords == wholeWords { return isSearching = false }
        let (words, wholeWords) = (wanted, wholeWords)
        isSearching = true
        searching = Task {
            // Not for every letter that is typed.
            guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
            let places = try? await engine.run(Job(sources: [entry.source], action: .occurrences(of: words, wholeWords: wholeWords))).occurrences
            guard !Task.isCancelled else { return }
            (found, isSearching) = ((entry.added, words, wholeWords, places ?? []), false)
        }
    }

    /// Where the words stand now: on changed pages as these are.
    var matches: [Occurrence] {
        guard let found, let entry = stage.entry, found.added == entry.added else { return [] }
        let changed = Dictionary(uniqueKeysWithValues: pages.filter { $0.key.file == entry.id && $0.value.at > 0 }.map { ($0.key.number, $0.value.versions[$0.value.at].blocks) })
        guard !changed.isEmpty else { return found.places }
        return (found.places.filter { changed[$0.page] == nil } + changed.flatMap { $1.occurrences(of: found.words, wholeWords: found.wholeWords, page: $0) }).sorted { ($0.page, $0.block, $0.index) < ($1.page, $1.block, $1.index) }
    }

    /// One of them, or every one: one step back takes them all back.
    func replace(_ only: Occurrence? = nil) {
        guard let entry = stage.entry, let found, found.added == entry.added, !isBusy else { return }
        let numbers = only.map { [$0.page] } ?? Array(Set(matches.filter { !$0.isLocked }.map(\.page))).sorted(), new = replacement
        guard !numbers.isEmpty else { return }
        make(on: entry, numbers) { version, _ in
            Round(texts: version.blocks.compactMap { block in
                guard !block.isLocked, only == nil || only?.block == block.id, let runs = block.replacing(found.words, with: new, wholeWords: found.wholeWords, only: only?.index) else { return nil }
                return TextEdit(page: 1, block: block.id, before: block.text, runs: runs, alignment: block.alignment)
            })
        } note: { notes, _ in notes.first(where: \.isCrowded) ?? notes.first }
    }

    /// Pages where replaced words run into others.
    func crowded(of entry: FileShelf.Entry) -> [Int] {
        pages.filter { $0.key.file == entry.id && $0.value.added == entry.added && $0.value.at > 0 && $0.value.versions[$0.value.at].note?.isCrowded == true }.map(\.key.number).sorted()
    }

    // MARK: - Pictures

    /// The pictures of a pasteboard, copied to where they stay until the end;
    /// nil when it has other files, or none.
    func files(of board: NSPasteboard) -> [String]? {
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            guard urls.allSatisfy({ UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }) else { return nil }
            return urls.compactMap(keep)
        }
        guard let data = board.data(forType: .png) ?? board.data(forType: .tiff) else { return nil }
        return keep(data, board.data(forType: .png) != nil ? "png" : "tiff").map { [$0] }
    }

    func keep(_ picture: URL) -> String? { (try? Data(contentsOf: picture, options: .mappedIfSafe)).flatMap { keep($0, picture.pathExtension) } }

    private func keep(_ data: Data, _ kind: String) -> String? {
        let file = Engine.drafts.appendingPathComponent(UUID().uuidString + "." + kind)
        do {
            try FileManager.default.createDirectory(at: Engine.drafts, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try data.write(to: file)
            return file.path
        } catch { return nil }
    }

    // MARK: - Making room

    /// What moves so that the last change on this page no longer runs into
    /// what stands below it: only as many paragraphs as it takes.
    func room(on entry: FileShelf.Entry, page: Int) -> [TextEdit]? {
        guard let history = pages[Page(file: entry.id, number: page)], history.at > 0, case let last = history.versions[history.at], last.note?.isCrowded == true,
              let note = last.note, note.grown > 0, last.round.texts.count == 1, let block = history.versions[history.at - 1].blocks.first(where: { $0.id == note.block }) else { return nil }
        let below = history.versions[history.at - 1].blocks.filter { $0.id != block.id && $0.angle == 0 && $0.frame.maxY < block.frame.midY && $0.frame.minX < block.room.maxX && $0.frame.maxX > block.room.minX }
        guard let moves = Self.moves(below, from: block.frame.minY, to: block.frame.minY - note.grown, height: last.size.height), !moves.isEmpty else { return nil }
        return last.round.texts + moves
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
        for key in Set(future.joined()) {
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
        guard canUndo, let step = past.popLast() else { return }
        future.append(step)
        for key in step { pages[key]?.at -= 1 }
        show(step)
    }

    func redo() {
        guard canRedo, let step = future.popLast() else { return }
        past.append(step)
        for key in step { pages[key]?.at += 1 }
        show(step)
    }

    private func show(_ step: [Page]) {
        failure = nil
        // One of them may be in front already.
        guard let key = step.first(where: { $0.file == stage.entry?.id && $0.number == stage.page }) ?? step.first else { return }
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

    private func edits(of entry: FileShelf.Entry) -> [Int: [Round]] {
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
            let steps = (0..<rounds).flatMap { round in
                var texts: [TextEdit] = [], pictures: [PictureEdit] = []
                for (page, list) in edits.sorted(by: { $0.key < $1.key }) where list.indices.contains(round) {
                    texts += list[round].texts.map { edit in var edit = edit; edit.page = page; return edit }
                    pictures += list[round].pictures.map { edit in var edit = edit; edit.page = page; return edit }
                }
                return (texts.isEmpty ? [] : [Job.Action.edit(texts)]) + (pictures.isEmpty ? [] : [.editPictures(pictures)])
            }
            return .init(kind: .edit, title: entry.name, sources: [entry.source], steps: steps)
        }
    }

    func markDelivered() { delivered = Dictionary(uniqueKeysWithValues: shelf.entries.map { ($0.id, edits(of: $0)) }) }
}
