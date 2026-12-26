import AppKit
import Observation
import PageBayCore

/// Everything PageBay has been asked to do, in order, and what came of it.
@MainActor
@Observable
final class WorkQueue {
    static let shared = WorkQueue()

    enum Kind: String, CaseIterable {
        case join, split, compress, read, toText, toWord, toExcel, toWeb, toMarkdown, fromPictures, toPictures, fill, makeForm, edit, mark, note, redact, sign, lock, unlock, clean, describe, flatten, archive

        /// Only these make a better version of the same document, which may
        /// take the original's place when the user has said so.
        var mayReplaceOriginal: Bool { [.compress, .read, .note, .unlock, .clean, .describe, .flatten].contains(self) }
    }

    enum Destination: Equatable {
        /// Named after the original, in the folder from Settings.
        case automatic
        /// Picked in a save panel, which has already asked about replacing.
        case file(URL)
        /// Several files, in a folder the user picked.
        case folder(URL)
        /// Under the original's own name, in a folder that is made for it.
        case results(URL)
    }

    enum State {
        case waiting
        case working(done: Int, total: Int)
        case finished(Result)
        case failed(Failure)
    }

    struct Result {
        /// Where the results are now; empty when no new file was needed.
        var files: [URL] = []
        var compression: CompressionResult?
        var recognition: RecognitionResult?
        /// Pages with something blacked out that had to become pictures.
        var pictured: [Int]?
        /// Files made, also when they lie in one folder.
        var count = 0
    }

    struct Item: Identifiable {
        let id = UUID()
        let kind: Kind
        /// Name of the document or of the result, for the list.
        let title: String
        var sources: [Source]
        /// Each step after the first works on the file the one before made.
        let steps: [Job.Action]
        /// Signs the file the steps made. The helper never sees the key.
        var seal: (@Sendable (URL) throws -> Void)?
        var destination = Destination.automatic
        /// Endings of the results' names when there are several.
        var partNames: [String] = []
        /// Of the result, for the list, where it is known beforehand.
        var pageCount = 0
        var state = State.waiting
        /// Nobody is waiting for it: it came from a watched folder.
        var isByItself = false
        /// When it came to its turn.
        var started: Date?

        var isOpen: Bool {
            switch state { case .waiting, .working: true; default: false }
        }
    }

    private(set) var items: [Item] = []
    private var running: (id: UUID, task: Task<Void, Never>)?
    /// Called when the last open item is done.
    @ObservationIgnored var onEmpty: (([Item]) -> Void)?
    /// Called with an original that has given way to its better version.
    @ObservationIgnored var onReplaced: ((URL) -> Void)?
    @ObservationIgnored private var sinceEmpty: Set<UUID> = []
    @ObservationIgnored private let engine: Engine
    @ObservationIgnored private let settings: () -> Settings

    @ObservationIgnored private let trash: (URL) throws -> Void

    init(engine: Engine = .work, settings: @escaping () -> Settings = { SettingsStore.shared.settings },
         trash: @escaping (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) {
        self.engine = engine
        self.settings = settings
        self.trash = trash
    }

    var open: [Item] { items.filter(\.isOpen) }
    var done: [Item] { items.filter { !$0.isOpen }.reversed() }

    /// The newest work of a kind on a file, for the page it was asked for on.
    func latest(_ kinds: Set<Kind>, on url: URL) -> Item? {
        items.last { kinds.contains($0.kind) && $0.sources.first?.path == url.path }
    }

    func add(_ new: [Item]) {
        items += new
        startNext()
    }

    func remove(_ id: UUID) {
        if running?.id == id { running?.task.cancel() }
        items.removeAll { $0.id == id }
    }

    func clearDone() { items.removeAll { !$0.isOpen } }

    /// Once more, with a password if the first try lacked one.
    func retry(_ id: UUID, password: String? = nil) {
        guard let index = items.firstIndex(where: { $0.id == id }), !items[index].isOpen else { return }
        if let password { items[index].sources[0].password = password }
        items[index].state = .waiting
        startNext()
    }

    private func startNext() {
        guard running == nil else { return }
        guard let item = items.first(where: { if case .waiting = $0.state { true } else { false } }) else {
            let finished = items.filter { sinceEmpty.contains($0.id) }
            sinceEmpty = []
            if !finished.isEmpty { onEmpty?(finished) }
            return
        }
        sinceEmpty.insert(item.id)
        set(item.id, .working(done: 0, total: 0))
        if let index = items.firstIndex(where: { $0.id == item.id }) { items[index].started = Date() }
        running = (item.id, Task {
            let state: State
            do { state = .finished(try await perform(item)) } catch {
                state = .failed(error as? Failure ?? Failure(.toolFailed, "\((error as NSError).domain) \((error as NSError).code)"))
            }
            running = nil
            // Gone from the list when the user stopped it.
            set(item.id, state)
            startNext()
        })
    }

    private func set(_ id: UUID, _ state: State) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].state = state
    }

    private func perform(_ item: Item) async throws -> Result {
        var sources = item.sources, result = Result(), files: [String] = [], folders: [URL] = []
        defer { folders.forEach { try? FileManager.default.removeItem(at: $0) } }
        for step in item.steps {
            let outcome = try await engine.run(Job(sources: sources, action: step)) { [weak self] in
                self?.set(item.id, .working(done: $0, total: $1))
            }
            result.compression = outcome.compression ?? result.compression
            result.recognition = outcome.recognition ?? result.recognition
            if case .redact(let places, _, _) = step, let sharp = outcome.keptSharp { result.pictured = Set(places.map(\.page)).subtracting(sharp).sorted() }
            // A step with nothing to do leaves the file of the one before.
            guard let first = outcome.files.first else { continue }
            files = outcome.files
            folders.append(URL(fileURLWithPath: first).deletingLastPathComponent())
            // A locked document stays locked in between.
            sources = [Source(path: first, password: item.sources.first?.password)]
        }
        if let seal = item.seal, let file = files.first {
            // macOS may ask the user for the key, and waits for the answer.
            try await Task.detached { try seal(URL(fileURLWithPath: file)) }.value
            guard try await engine.run(Job(sources: sources, action: .signatures)).signatures?.last?.state == .intact else { throw Failure(.toolFailed, "the new signature does not hold") }
        }
        try Task.checkCancellation()
        result.count = files.count
        if !files.isEmpty { result.files = try deliver(files.map { URL(fileURLWithPath: $0) }, for: item) }
        return result
    }

    // MARK: - Putting results in place

    private func deliver(_ files: [URL], for item: Item) throws -> [URL] {
        let original = URL(fileURLWithPath: item.sources[0].path)
        var base = original.deletingPathExtension().lastPathComponent
        // "Report (locked)" without its password is not "(locked) (unlocked)".
        let locked = " (\(Kind.lock.note))"
        if item.kind == .unlock, base.hasSuffix(locked), base.count > locked.count { base.removeLast(locked.count) }
        let ending = files[0].pathExtension

        switch item.destination {
        case .file(let target):
            // The panel has asked; the old file stays until the new one is there.
            if FileManager.default.fileExists(atPath: target.path) {
                let waiting = target.deletingLastPathComponent().appendingPathComponent(".PageBay-\(UUID().uuidString)")
                try Delivery.move(files[0], to: waiting)
                do { _ = try FileManager.default.replaceItemAt(target, withItemAt: waiting) } catch {
                    try? FileManager.default.removeItem(at: waiting)
                    throw Failure(.cannotWrite)
                }
            } else {
                try Delivery.move(files[0], to: target)
            }
            return [target]

        case .folder(let folder):
            return try move(files, base: base, parts: item.partNames, to: folder)

        case .results(let folder):
            guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { throw Failure(.cannotWrite) }
            let target = Delivery.freeName(for: base, note: nil, ending: ending, in: folder)
            try Delivery.move(files[0], to: target)
            return [target]

        case .automatic:
            let folder = settings().folder.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? original.deletingLastPathComponent()
            if files.count > 1 {
                let made = Delivery.freeName(for: base, note: item.kind.note, ending: "", in: folder)
                guard (try? FileManager.default.createDirectory(at: made, withIntermediateDirectories: false)) != nil else { throw Failure(.cannotWrite) }
                _ = try move(files, base: base, parts: item.partNames, to: made)
                return [made]
            }
            if settings().replacesOriginals, item.kind.mayReplaceOriginal { return [try replace(original, with: files[0])] }
            // Its ending tells a text apart from the document already.
            let target = Delivery.freeName(for: base, note: [.toText, .toWord, .toExcel, .toWeb, .toMarkdown].contains(item.kind) ? nil : item.kind.note, ending: ending, in: folder)
            try Delivery.move(files[0], to: target)
            return [target]
        }
    }

    private func move(_ files: [URL], base: String, parts: [String], to folder: URL) throws -> [URL] {
        try files.enumerated().map { index, file in
            let part = parts.indices.contains(index) ? parts[index] : String(index + 1)
            let target = Delivery.freeName(for: base, note: part, ending: file.pathExtension, in: folder)
            try Delivery.move(file, to: target)
            return target
        }
    }

    /// The new file is complete and beside the original before that one goes
    /// to the Trash, where it can be brought back from.
    private func replace(_ original: URL, with file: URL) throws -> URL {
        let waiting = original.deletingLastPathComponent().appendingPathComponent(".PageBay-\(UUID().uuidString)")
        try Delivery.move(file, to: waiting)
        do { try trash(original) } catch {
            // No Trash on this disk: keep both rather than lose the original.
            let target = Delivery.freeName(for: original.deletingPathExtension().lastPathComponent, note: nil, ending: original.pathExtension,
                                           in: original.deletingLastPathComponent())
            try Delivery.move(waiting, to: target)
            return target
        }
        try Delivery.move(waiting, to: original)
        onReplaced?(original)
        return original
    }
}
