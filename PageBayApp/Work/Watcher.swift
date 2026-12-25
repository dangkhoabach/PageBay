import AppKit
import Observation
import PageBayCore

/// Works on PDFs as they arrive in the folders the user has chosen. Files
/// that were there before are left alone, and so is everything further down.
@MainActor
@Observable
final class Watcher {
    static let shared = Watcher()

    /// A PDF by its name and the time it was made: saved again after an edit
    /// it is the same one, and another under the same name is not.
    private typealias Seen = [String: Double]

    @ObservationIgnored private let queue: WorkQueue
    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private let file: URL
    @ObservationIgnored private let patience: Duration
    @ObservationIgnored private var seen: [UUID: Seen] = [:]
    @ObservationIgnored private var watches: [UUID: (path: String, source: any DispatchSourceFileSystemObject)] = [:]
    /// Files that may still be growing, and since when they look like this.
    @ObservationIgnored private var growing: [UUID: [String: (facts: [Double], since: ContinuousClock.Instant)]] = [:]
    @ObservationIgnored private var looks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var round: Timer?
    /// Folders that are gone or may not be read.
    private(set) var missing: Set<UUID> = []

    init(queue: WorkQueue = .shared, store: SettingsStore = .shared, patience: Duration = .seconds(2)) {
        self.queue = queue
        self.store = store
        self.patience = patience
        file = store.folder.appendingPathComponent("watched.json")
        seen = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([UUID: Seen].self, from: $0) } ?? [:]
    }

    var folders: [WatchedFolder] { store.settings.watched }
    var isOn: Bool { folders.contains(where: \.isOn) }

    func start() {
        folders.filter(\.isOn).forEach { look(in: $0.id) }
        keepWatch()
    }

    // MARK: - Folders

    /// Returns false for a folder that is watched already.
    @discardableResult
    func add(_ url: URL) -> Bool {
        guard !folders.contains(where: { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath() == url.resolvingSymlinksInPath() }) else { return false }
        let folder = WatchedFolder(path: url.path)
        takeAsSeen(folder)
        store.settings.watched.append(folder)
        keepWatch()
        return true
    }

    func remove(_ id: UUID) {
        store.settings.watched.removeAll { $0.id == id }
        seen[id] = nil
        save()
        keepWatch()
    }

    func turn(_ id: UUID, on isOn: Bool) {
        guard let index = folders.firstIndex(where: { $0.id == id }), folders[index].isOn != isOn else { return }
        // What arrived in between was not meant for PageBay.
        if isOn { takeAsSeen(folders[index]) }
        store.settings.watched[index].isOn = isOn
        keepWatch()
    }

    private func takeAsSeen(_ folder: WatchedFolder) {
        seen[folder.id] = (Self.files(in: folder.path) ?? [:]).mapValues { $0[0] }
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(seen) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    // MARK: - Watching

    private func keepWatch() {
        let wanted = folders.filter(\.isOn)
        for (id, watch) in watches where !wanted.contains(where: { $0.id == id && $0.path == watch.path }) {
            watch.source.cancel()
            watches[id] = nil
            growing[id] = nil
            looks.removeValue(forKey: id)?.cancel()
        }
        missing.formIntersection(wanted.map(\.id))
        for folder in wanted where watches[folder.id] == nil {
            let descriptor = open(folder.path, O_EVTONLY)
            guard descriptor >= 0 else {
                missing.insert(folder.id)
                continue
            }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .delete, .rename], queue: .main)
            let id = folder.id
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.look(in: id) } }
            source.setCancelHandler { close(descriptor) }
            source.activate()
            watches[id] = (folder.path, source)
            missing.remove(id)
        }
        // A server does not tell what others put there, and a disk may come
        // back: a look now and then.
        if wanted.isEmpty {
            round?.invalidate()
            round = nil
        } else if round == nil {
            let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.start() } }
            timer.tolerance = 20
            RunLoop.main.add(timer, forMode: .common)
            round = timer
        }
    }

    /// PDFs in the folder itself, with when they were made, their size and
    /// their last change; nil when it cannot be read.
    private static func files(in path: String) -> [String: [Double]]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }
        var files: [String: [Double]] = [:]
        for name in names where !name.hasPrefix(".") && (name as NSString).pathExtension.lowercased() == "pdf" {
            guard let facts = try? FileManager.default.attributesOfItem(atPath: path + "/" + name), facts[.type] as? FileAttributeType == .typeRegular else { continue }
            func time(_ key: FileAttributeKey) -> Double { (facts[key] as? Date)?.timeIntervalSince1970 ?? 0 }
            files[name] = [time(.creationDate), Double(facts[.size] as? Int ?? 0), time(.modificationDate)]
        }
        return files
    }

    /// The end of a PDF says that it is the end.
    private static func isWhole(_ path: String) -> Bool {
        guard let file = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? file.close() }
        guard let size = try? file.seekToEnd(), (try? file.seek(toOffset: size > 2048 ? size - 2048 : 0)) != nil, let end = try? file.readToEnd() else { return false }
        return end.range(of: Data("%%EOF".utf8)) != nil
    }

    private func look(in id: UUID) {
        guard let folder = folders.first(where: { $0.id == id && $0.isOn }) else { return }
        guard let files = Self.files(in: folder.path) else {
            // Watched anew once it is back.
            watches.removeValue(forKey: id)?.source.cancel()
            missing.insert(id)
            return
        }
        let before = seen[id] ?? [:], known = before.filter { files[$0.key]?[0] == $0.value }
        let new = files.filter { known[$0.key] == nil }, last = growing[id] ?? [:]
        // Copies and downloads grow for a while. A file is ready when nothing
        // has changed for a moment, or for much longer when its end is missing.
        let now = ContinuousClock.now
        let states = new.map { name, facts in (name, (facts: facts, since: last[name].flatMap { $0.facts == facts ? $0.since : nil } ?? now)) }
        let waiting = Dictionary(uniqueKeysWithValues: states)
        let ready = new.filter { name, facts in
            guard let since = waiting[name]?.since, facts[1] > 0, now - since >= patience else { return false }
            return now - since >= patience * 15 || Self.isWhole(folder.path + "/" + name)
        }
        growing[id] = waiting.filter { ready[$0.key] == nil }
        seen[id] = known.merging(ready.mapValues { $0[0] }) { $1 }
        if seen[id] != before { save() }
        queue.add(ready.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.compactMap { Self.item(for: $0, in: folder, store.settings) })

        looks[id]?.cancel()
        // An empty file that stays empty is left to the round.
        guard growing[id]?.contains(where: { now - $0.value.since < patience * 16 }) == true else { return }
        looks[id] = Task { [patience] in
            guard (try? await Task.sleep(for: patience)) != nil else { return }
            look(in: id)
        }
    }

    static func item(for name: String, in folder: WatchedFolder, _ settings: PageBayCore.Settings) -> WorkQueue.Item? {
        // The words are read before the pictures lose anything.
        let steps = (folder.reads ? [settings.reading] : []) + (folder.level.map { [.compress($0)] } ?? []) + (folder.archives ? [.archive] : [])
        guard !steps.isEmpty else { return nil }
        let url = URL(fileURLWithPath: folder.path, isDirectory: true)
        return .init(kind: folder.reads ? .read : folder.level != nil ? .compress : .archive, title: name, sources: [Source(path: url.appendingPathComponent(name).path)],
                     steps: steps, destination: .results(url.appendingPathComponent(WatchedFolder.results, isDirectory: true)), isByItself: true)
    }
}
