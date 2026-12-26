#if DEBUG
import AppKit
import PageBayCore
import SwiftUI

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
        case "duplicate": table.duplicate(table.selection)
        case "blank": await table.addBlank()
        case "cropping": navigation.isCropping = true
        case "crop": table.crop(table.selection, to: CGRect(x: Double(words[1])!, y: Double(words[2])!, width: Double(words[3])!, height: Double(words[4])!))
        case "split": WorkQueue.shared.add([SplitSheet.item(for: table, try! PageRanges.every(Int(words[1]) ?? 1, pageCount: table.pages.count))])
        case "compress": work(.compress, [.compress(CompressionLevel(rawValue: words.last!) ?? .medium)])
        case "read": work(.read, [SettingsStore.shared.settings.reading])
        case "lock": work(.lock, [.lock(Lock(password: words[1]))])
        case "clean": work(.clean, [.clean(information: true, flatten: false)])
        case "wait": try? await Task.sleep(for: .seconds(Double(words[1]) ?? 1))
        case "settle": while !WorkQueue.shared.open.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        case "number": SettingsStore.shared.settings.marks.hasNumbers = true
        case "watermark": (SettingsStore.shared.settings.marks.hasWatermark, SettingsStore.shared.settings.marks.words.text) = (true, words.dropFirst().joined(separator: " "))
        case "sign": (SettingsStore.shared.settings.marks.hasSignature, SettingsStore.shared.settings.marks.signature.path) = (true, words[1])
        case "certificate": // certificate /a.p12 its password
            SigningDesk.shared.waiting = URL(fileURLWithPath: words[1])
            await SigningDesk.shared.open(with: words.dropFirst(2).joined(separator: " "))
        case "seal": if let entry = Stage.shared.entry, let job = SigningDesk.shared.job(for: entry, page: Stage.shared.page) { WorkQueue.shared.add([job]) }
        case "goto": Stage.shared.turn(to: Int(words[1]) ?? 1)
        case "box":
            let figures = words.dropFirst(2).compactMap(Double.init), file = Stage.shared.entry!.id, page = Int(words[1])!
            BlackOut.shared.set((BlackOut.shared.boxes[file]?[page] ?? []) + [CGRect(x: figures[0], y: figures[1], width: figures[2], height: figures[3])], on: page, of: file)
        case "find":
            guard let entry = Stage.shared.entry, let found = try? await Engine.quick.run(Job(sources: [entry.source], action: .find(words.dropFirst().joined(separator: " ")))).found else { return }
            BlackOut.shared.add(found, to: entry.id)
        case "blacken": WorkQueue.shared.add(BlackOutView.jobs(for: shelf.ready, .shared, SettingsStore.shared.settings))
        case "stamp": WorkQueue.shared.add(MarksView.jobs(for: shelf.ready, SettingsStore.shared.settings.marks, shown: Stage.shared.entry?.id, page: Stage.shared.page))
        case "edge": // edge bottomLeft some words
            SettingsStore.shared.settings.marks.hasEdges = true
            SettingsStore.shared.settings.marks.edges.texts[Mark.Numbers.Position(rawValue: words[1])!] = words.dropFirst(2).joined(separator: " ")
        case "watch": Watcher.shared.add(URL(fileURLWithPath: words[1]))
        case "text": work(.toText, [SettingsStore.shared.settings.reading, .extractText])
        case "export": // export excel
            let format = ExportFormat(rawValue: words[1])!
            work(format.kind, [SettingsStore.shared.settings.export(format)])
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
        case "making": // making, then a suggestion for the page
            FormMaking.shared.isOn = true
            while !FormMaking.shared.isReady { try? await Task.sleep(for: .milliseconds(50)) }
            if words.count > 1 { await FormMaking.shared.suggest(allPages: words[1] == "all") }
        case "boxing": // boxing text 0.1 0.5 0.3 0.03
            let figures = words.dropFirst(2).compactMap(Double.init)
            FormMaking.shared.add(FormMaking.Sort(rawValue: words[1])!, in: CGRect(x: figures[0], y: figures[1], width: figures[2], height: figures[3]), of: CGSize(width: 595, height: 842))
        case "saveform": WorkQueue.shared.add(FormMaking.shared.jobs())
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
        case "replace": // replace old/new
            let parts = words.dropFirst().joined(separator: " ").components(separatedBy: "/")
            (TextEditing.shared.wanted, TextEditing.shared.replacement) = (parts[0], parts[1])
            while TextEditing.shared.isSearching { try? await Task.sleep(for: .milliseconds(20)) }
            if parts.count > 2 {
                let start = Date()
                TextEditing.shared.replace()
                await TextEditing.shared.settle()
                print("replaced in", Date().timeIntervalSince(start))
            }
        case "picture": // picture /a.png 0.5 0.5
            TextEditing.shared.keep(URL(fileURLWithPath: words[1])).map { TextEditing.shared.canvas?.hand.add([$0], at: CGPoint(x: Double(words[2])!, y: Double(words[3])!)) }
            await TextEditing.shared.settle()
        case "bold": TextEditing.shared.canvas?.apply { $0.isBold.toggle() }
        case "done": await TextEditing.shared.settle()
        case "room":
            if let entry = Stage.shared.entry { TextEditing.shared.makeRoom(on: entry, page: Stage.shared.page) }
            await TextEditing.shared.settle()
        case "saveedit": WorkQueue.shared.add(TextEditing.shared.jobs())
        case "undo": TextEditing.shared.undo()
        case "tool": Reading.shared.tool = Tool(rawValue: words[1])!
        case "pull": // pull 0.2 0.5 0.4 0.1: with the tool in hand, by shares of the page in front
            guard let reader = Reading.shared.reader, let window = reader.window, let page = reader.currentPage else { return }
            let figures = words.dropFirst().compactMap(Double.init), box = page.bounds(for: .cropBox)
            func send(_ kind: NSEvent.EventType, _ x: Double, _ y: Double) -> NSEvent {
                NSEvent.mouseEvent(with: kind, location: reader.convert(reader.convert(CGPoint(x: box.minX + x * box.width, y: box.minY + y * box.height), from: page), to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            // PDFView follows the mouse in a loop of its own while words are chosen.
            if Reading.shared.tool.marksWords || Reading.shared.tool == .choose, page.numberOfCharacters > 0, words.count == 5 {
                for part in 1...6 { NSApp.postEvent(send(.leftMouseDragged, figures[0] + figures[2] * Double(part) / 6, figures[1] + figures[3] * Double(part) / 6), atStart: false) }
                NSApp.postEvent(send(.leftMouseUp, figures[0] + figures[2], figures[1] + figures[3]), atStart: false)
                return reader.mouseDown(with: send(.leftMouseDown, figures[0], figures[1]))
            }
            reader.mouseDown(with: send(.leftMouseDown, figures[0], figures[1]))
            if figures.count > 2 { for part in 1...12 { reader.mouseDragged(with: send(.leftMouseDragged, figures[0] + figures[2] * Double(part) / 12, figures[1] + figures[3] * Double(part) / 12 + (words.count > 5 ? 0.02 * sin(Double(part)) : 0))) } }
            reader.mouseUp(with: send(.leftMouseUp, figures[0] + (figures.count > 2 ? figures[2] : 0), figures[1] + (figures.count > 2 ? figures[3] : 0)))
        case "type": (WindowPresenter.window?.firstResponder as? NSTextView).map { $0.insertText(words.dropFirst().joined(separator: " "), replacementRange: $0.selectedRange()) }
        case "commit": Reading.shared.reader?.overlay.commit()
        case "tab": UserDefaults.standard.set(words[1], forKey: "readerTab")
        case "seek": DocumentSearch.shared.words = words.dropFirst().joined(separator: " ")
        case "nextmatch": DocumentSearch.shared.step(forward: true)
        case "outline": await Reading.shared.suggestOutline()
        case "savenotes": WorkQueue.shared.add(Reading.shared.jobs())
        case "aloud": Aloud.shared.start()
        case "slides": ReaderCommands.slides()
        case "hand": NSApp.windows.first { $0.isVisible }?.contentViewController = NSHostingController(rootView: SignatureSheet { _ in })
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
