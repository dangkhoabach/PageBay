import Foundation
import Observation
import PageBayCore

/// The files the pages Compress, Text, Pictures and Protect work on. They
/// share one shelf: a scan dropped to be read is still there to be compressed.
@MainActor
@Observable
final class FileShelf {
    static let shared = FileShelf()

    enum State: Equatable {
        case reading
        case ready(Inspection)
        case locked(isWrong: Bool)
        case failed(Failure)
    }

    struct Entry: Identifiable, Equatable {
        var id = UUID()
        let url: URL
        let size: Int
        var password: String?
        /// What is being typed for it, not tried yet.
        var typed = ""
        var state = State.reading
        /// What each level would make of the file, once known. Empty when
        /// that could not be found out.
        var estimates: [CompressionLevel: SizeEstimate]?
        let added = Date()

        var name: String { url.lastPathComponent }
        var source: Source { Source(path: url.path, password: password) }
        var inspection: Inspection? { if case .ready(let facts) = state { facts } else { nil } }
    }

    private(set) var entries: [Entry] = []
    @ObservationIgnored private var looks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private let engine: Engine

    init(engine: Engine = .quick) { self.engine = engine }

    /// Trying out the levels takes a while, so only once someone looks.
    var showsSizes = false {
        didSet { if showsSizes, !oldValue { entries.filter { $0.inspection != nil && $0.estimates == nil }.forEach { look(at: $0.id) } } }
    }

    var isBusy: Bool { entries.contains { $0.state == .reading } }
    var ready: [Entry] { entries.filter { $0.inspection != nil } }

    /// PDFs, and the PDFs inside folders. Returns what was left out.
    @discardableResult
    func add(_ urls: [URL]) -> [URL] {
        let found = urls.flatMap { Self.documents(in: $0) }
        for url in found where !entries.contains(where: { $0.url.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path }) {
            let entry = Entry(url: url, size: Self.size(of: url))
            entries.append(entry)
            look(at: entry.id)
        }
        return urls.filter { Self.documents(in: $0).isEmpty }
    }

    /// Shows what was dropped but cannot be worked on, rather than nothing.
    func refuse(_ urls: [URL]) {
        for url in urls where !entries.contains(where: { $0.url.path == url.path }) {
            entries.append(Entry(url: url, size: Self.size(of: url), state: .failed(Failure(.unsupported))))
        }
    }

    func remove(_ id: UUID) {
        looks.removeValue(forKey: id)?.cancel()
        entries.removeAll { $0.id == id }
    }

    func clear() { entries.map(\.id).forEach(remove) }

    func type(_ password: String, for id: UUID) { update(id) { $0.typed = password } }

    func unlock(_ id: UUID, with password: String) {
        update(id) {
            $0.password = password
            $0.typed = ""
            $0.state = .reading
        }
        look(at: id)
    }

    /// The file at this place is another one now.
    func reread(_ url: URL) {
        guard let index = entries.firstIndex(where: { $0.url.path == url.path }) else { return }
        let id = entries[index].id, size = Self.size(of: url)
        entries[index] = Entry(id: id, url: url, size: size, password: entries[index].password)
        look(at: id)
    }

    /// Until every file has been looked at: what a page needs before it can act.
    func settle(_ ids: [UUID]) async {
        for id in ids { await looks[id]?.value }
    }

    private static func size(of url: URL) -> Int {
        // Not a URL's own answer, which it keeps from the first time.
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int ?? 0
    }

    static func isDocument(_ url: URL) -> Bool { url.pathExtension.lowercased() == "pdf" }
    static func documents(in url: URL) -> [URL] { files(in: url, where: isDocument) }

    /// The file itself, or everything of the kind in the folder.
    static func files(in url: URL, where fits: (URL) -> Bool) -> [URL] {
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return fits(url) ? [url] : [] }
        let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        return (files?.compactMap { $0 as? URL } ?? []).filter(fits)
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private func look(at id: UUID) {
        guard let entry = entries.first(where: { $0.id == id }) else { return }
        let source = entry.source
        looks[id]?.cancel()
        looks[id] = Task {
            do {
                if entry.inspection == nil {
                    guard let facts = try await engine.run(Job(sources: [source], action: .inspect)).inspection else { return }
                    update(id) { $0.state = .ready(facts) }
                }
                guard showsSizes else { return }
                let outcome = try await engine.run(Job(sources: [source], action: .estimate(levels: CompressionLevel.allCases)))
                update(id) {
                    $0.estimates = Dictionary(uniqueKeysWithValues: (outcome.estimates ?? []).map { ($0.level, $0) })
                }
            } catch let failure as Failure {
                update(id) {
                    switch failure.code {
                    case .needsPassword: $0.state = .locked(isWrong: false)
                    case .wrongPassword: $0.state = .locked(isWrong: true)
                    // The file itself was read: only its estimate is missing.
                    default: if $0.inspection == nil { $0.state = .failed(failure) } else { $0.estimates = [:] }
                    }
                }
            } catch {}
        }
    }

    private func update(_ id: UUID, _ change: (inout Entry) -> Void) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        change(&entries[index])
    }
}
