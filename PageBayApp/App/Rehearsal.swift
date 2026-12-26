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
        value("files").map { Navigation.shared.receive($0.split(separator: ":").map { URL(fileURLWithPath: String($0)) }) }
        guard let steps = value("do") else { return }
        Task {
            for step in steps.split(separator: ",") { await perform(step.split(separator: " ").map(String.init)) }
        }
    }

    private static func perform(_ words: [String]) async {
        let navigation = Navigation.shared, shelf = FileShelf.shared
        let table = navigation.page == .pictures ? PageTable.pictures : .shared
        while value("files") != nil, table.isOpening || shelf.entries.contains(where: { if case .reading = $0.state { true } else { false } }) || WorkQueue.shared.items.isEmpty && table.pages.isEmpty && shelf.entries.isEmpty {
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
        case "number": SettingsStore.shared.settings.marks.hasNumbers = true
        case "watermark": (SettingsStore.shared.settings.marks.hasWatermark, SettingsStore.shared.settings.marks.words.text) = (true, words.dropFirst().joined(separator: " "))
        case "sign": (SettingsStore.shared.settings.marks.hasSignature, SettingsStore.shared.settings.marks.signature.path) = (true, words[1])
        case "goto": Stage.shared.turn(to: Int(words[1]) ?? 1)
        case "box":
            let figures = words.dropFirst(2).compactMap(Double.init), file = Stage.shared.entry!.id, page = Int(words[1])!
            BlackOut.shared.set((BlackOut.shared.boxes[file]?[page] ?? []) + [CGRect(x: figures[0], y: figures[1], width: figures[2], height: figures[3])], on: page, of: file)
        case "find":
            guard let entry = Stage.shared.entry, let found = try? await Engine.quick.run(Job(sources: [entry.source], action: .find(words.dropFirst().joined(separator: " ")))).found else { return }
            BlackOut.shared.add(found, to: entry.id)
        case "blacken": WorkQueue.shared.add(BlackOutView.jobs(for: shelf.ready, .shared, SettingsStore.shared.settings))
        case "stamp": WorkQueue.shared.add(MarksView.jobs(for: shelf.ready, SettingsStore.shared.settings.marks, shown: Stage.shared.entry?.id, page: Stage.shared.page))
        case "watch": Watcher.shared.add(URL(fileURLWithPath: words[1]))
        case "text": work(.toText, [SettingsStore.shared.settings.reading, .extractText])
        case "word": work(.toWord, [SettingsStore.shared.settings.word])
        case "archive": work(.archive, [.archive])
        case "enter": // enter 3 some words: into the fourth box that takes text
            guard let entry = Stage.shared.entry else { return }
            await FormFilling.shared.load(entry)
            let field = FormFilling.shared.form(of: entry)!.fields[Int(words[1])!]
            FormFilling.shared.set([field.kind == .check || field.kind == .radio ? field.places[Int(words[2]) ?? 0].value! : words.dropFirst(2).joined(separator: " ")], for: field, of: entry.id)
        case "front":
            guard let entry = Stage.shared.entry else { return }
            await FormFilling.shared.load(entry)
            FormFilling.shared.show(FormSpot(field: FormFilling.shared.form(of: entry)!.fields[Int(words[1])!].id), of: entry)
        case "final": FormFilling.shared.isFinal = true
        case "savefill": WorkQueue.shared.add(FormFilling.shared.jobs())
        case "anywhere": TextEditing.shared.writesAnywhere = true
        case "press", "drag": // press 0.5 0.8, drag 0.5 0.8 0.1 -0.2
            guard let canvas = TextEditing.shared.canvas, let window = canvas.window else { return }
            let figures = words.dropFirst().compactMap(Double.init), paper = canvas.paper
            func send(_ kind: NSEvent.EventType, _ x: Double, _ y: Double) -> NSEvent {
                NSEvent.mouseEvent(with: kind, location: canvas.convert(NSPoint(x: paper.minX + x * paper.width, y: paper.minY + y * paper.height), to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            canvas.mouseDown(with: send(.leftMouseDown, figures[0], figures[1]))
            if words[0] == "drag" { canvas.mouseDragged(with: send(.leftMouseDragged, figures[0] + figures[2], figures[1] + figures[3])) }
            canvas.mouseUp(with: send(.leftMouseUp, figures[0], figures[1]))
        case "write": TextEditing.shared.canvas?.writer.map { $0.insertText(words.dropFirst().joined(separator: " "), replacementRange: $0.selectedRange()) }
        case "bold": TextEditing.shared.canvas?.apply { $0.isBold.toggle() }
        case "done": await TextEditing.shared.settle()
        case "room":
            if let entry = Stage.shared.entry { TextEditing.shared.makeRoom(on: entry, page: Stage.shared.page) }
            await TextEditing.shared.settle()
        case "saveedit": WorkQueue.shared.add(TextEditing.shared.jobs())
        case "undo": TextEditing.shared.undo()
        case "zoom": Stage.shared.zoom = Double(words[1]) ?? 1
        case "small": WindowPresenter.window?.setContentSize(NSSize(width: 860, height: 560))
        case "close": WindowPresenter.window?.performClose(nil)
        case "reopen": _ = NSApp.delegate?.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: false)
        case "about": AboutWindow.show()
        case "page": AppPage(rawValue: words[1]).map { navigation.page = $0 }
        default: AppPage(rawValue: words[0]).map { navigation.page = $0 }
        }
    }
}
#endif
