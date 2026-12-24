#if DEBUG
import AppKit
import PageBayCore

/// Opens a debug build on a given page with given files, for a look at it:
/// `-page compress -files "/a.pdf:/b.pdf" -settings /tmp/settings.json`,
/// then what `-do` names, in turn: `-do "choose 1-4,turn,queue"`.
@MainActor
enum Rehearsal {
    static func value(_ name: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.firstIndex(of: "-" + name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
    }

    static func start() {
        if value("out") != nil { Navigation.shared.takesPicturesOut = true }
        if let page = value("page").flatMap(AppPage.init) { Navigation.shared.page = page }
        guard let files = value("files") else { return }
        Navigation.shared.receive(files.split(separator: ":").map { URL(fileURLWithPath: String($0)) })
        guard let steps = value("do") else { return }
        Task {
            for step in steps.split(separator: ",") { await perform(step.split(separator: " ").map(String.init)) }
        }
    }

    private static func perform(_ words: [String]) async {
        let navigation = Navigation.shared, shelf = FileShelf.shared
        let table = navigation.page == .pictures ? PageTable.pictures : .shared
        while table.isOpening || shelf.entries.contains(where: { if case .reading = $0.state { true } else { false } }) || WorkQueue.shared.items.isEmpty && table.pages.isEmpty && shelf.entries.isEmpty {
            try? await Task.sleep(for: .milliseconds(50))
        }
        func work(_ kind: WorkQueue.Kind, _ steps: [Job.Action]) {
            WorkQueue.shared.add(shelf.ready.map { .init(kind: kind, title: $0.name, sources: [$0.source], steps: steps) })
        }
        switch words[0] {
        case "choose": table.select(Set(((try? PageRanges.parse(words[1], pageCount: table.pages.count)) ?? []).joined().map { table.pages[$0 - 1].id }))
        case "turn": table.turn(table.selection)
        case "remove": table.remove(table.selection)
        case "splitting": navigation.isSplitting = true
        case "split": WorkQueue.shared.add([SplitSheet.item(for: table, try! PageRanges.every(Int(words[1]) ?? 1, pageCount: table.pages.count))])
        case "compress": work(.compress, [.compress(CompressionLevel(rawValue: words.last!) ?? .medium)])
        case "read": work(.read, [SettingsStore.shared.settings.reading])
        case "lock": work(.lock, [.setPassword(words[1])])
        case "clean": work(.clean, [.clean(information: true, flatten: false)])
        case "wait": try? await Task.sleep(for: .seconds(Double(words[1]) ?? 1))
        case "settle": while !WorkQueue.shared.open.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        case "about": AboutWindow.show()
        default: AppPage(rawValue: words[0]).map { navigation.page = $0 }
        }
    }
}
#endif
