import PageBayCore
import SwiftUI
import Vision

/// Gives scanned pages words that can be searched, selected and copied.
struct ReadView: View {
    private let shelf = FileShelf.shared, queue = WorkQueue.shared, store = SettingsStore.shared

    var body: some View {
        Group {
            if shelf.entries.isEmpty {
                EmptyPage(title: "Drop scanned PDFs here", words: "Their words become searchable, in Vietnamese and in English, and the pages keep looking exactly the same. Nothing leaves this Mac.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .center, spacing: 18) {
                            VStack(alignment: .leading, spacing: 3) {
                                if !shelf.ready.isEmpty {
                                    Headline(figure: Text("\(left) pages"), words: left == 0 ? "to read: all of them have text" : "still only pictures")
                                }
                                Text("Reading them lets you search, select and copy. The pages keep looking exactly the same.")
                                    .font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText)
                            }
                            Spacer(minLength: 0)
                            LanguageMenu()
                        }
                        if !shelf.ready.isEmpty {
                            HStack(spacing: 12) {
                                Text("Only the words, for another program? Pages that are still pictures are read first.")
                                    .font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).frame(maxWidth: .infinity, alignment: .leading)
                                Button("Save as Text", systemImage: "doc.plaintext", action: saveText).sideButton()
                                    .disabled(queue.open.contains { $0.kind == .toText })
                            }
                            .padding(.horizontal, 16).padding(.vertical, 11).card()
                        }
                        ForEach(shelf.entries) { entry in card(entry) }
                        if !shelf.ready.isEmpty { TextStripLegend() }
                        Text("Names and numbers can come out wrong. Check them before you quote from a scan.").font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText)
                    }
                    .padding(.init(top: 8, leading: 22, bottom: 22, trailing: 22))
                }
            }
        }
        .takesFiles()
        .toolbar {
            ToolbarGap()
            ToolbarItem(placement: .primaryAction) { AddButton() }
            ToolbarBreak()
            ToolbarItem(placement: .primaryAction) {
                if reading.isEmpty {
                    MainButton(left == 0 ? "Read" : "Read \(left) Pages", systemImage: "text.viewfinder", action: start).disabled(wanted.isEmpty)
                } else {
                    Button { reading.forEach { queue.remove($0.id) } } label: { Label("Stop", systemImage: "xmark").labelStyle(.titleAndIcon).padding(.horizontal, 6) }
                }
            }
        }
    }

    private var reading: [WorkQueue.Item] { queue.open.filter { $0.kind == .read } }
    private var wanted: [FileShelf.Entry] { shelf.ready.filter { left(in: $0) > 0 } }
    private var left: Int { shelf.ready.reduce(0) { $0 + left(in: $1) } }

    /// Pages of a file that still are only pictures.
    private func left(in entry: FileShelf.Entry) -> Int { sheets(entry).count { $0 == .picture || $0 == .reading } }

    private func start() {
        queue.add(wanted.map { .init(kind: .read, title: $0.name, sources: [$0.source], steps: [store.settings.reading]) })
    }

    private func saveText() {
        queue.add(shelf.ready.map { .init(kind: .toText, title: $0.name, sources: [$0.source], steps: [store.settings.reading, .extractText]) })
    }

    /// What was read before the file was put here again, or in other
    /// languages than are chosen now, may be read once more.
    private func lastReading(_ entry: FileShelf.Entry) -> WorkQueue.Item? {
        queue.latest([.read], on: entry.url).flatMap { $0.counts(for: entry, reading: store.settings.reading) ? $0 : nil }
    }

    private func sheets(_ entry: FileShelf.Entry) -> [TextStrip.Sheet] {
        guard let facts = entry.inspection else { return [] }
        var read = 0, isWorking = false
        switch lastReading(entry)?.state {
        case .working(let done, _): (read, isWorking) = (done, true)
        case .finished: read = .max
        default: break
        }
        return Self.sheets(hasText: facts.pages.map(\.hasText), read: read, isWorking: isWorking)
    }

    /// The pages without text are read in order, two at a time.
    static func sheets(hasText: [Bool], read: Int, isWorking: Bool) -> [TextStrip.Sheet] {
        var place = 0
        return hasText.map { hasText in
            if hasText { return .hadText }
            defer { place += 1 }
            return place < read ? .read : isWorking && place < read + 2 ? .reading : .picture
        }
    }

    private func card(_ entry: FileShelf.Entry) -> some View {
        let item = lastReading(entry)
        return DocumentCard(entry: entry, kinds: [.read, .toText]) { facts in
            let pictures = facts.pages.count { !$0.hasText }
            if pictures == 0 {
                Badge(text: "Has text already", systemImage: "checkmark", color: Theme.good)
            } else if case .working(let done, let total) = item?.state, total > 0 {
                VStack(alignment: .trailing, spacing: 1) {
                    Text("\(done) of \(total) read").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                    if let seconds = item?.secondsLeft {
                        Text(seconds < 90 ? "about \(seconds) seconds left" : "about \((seconds + 30) / 60) minutes left").font(.system(size: 12)).foregroundStyle(Theme.muted)
                    }
                }
                .monospacedDigit().fixedSize()
            } else if case .working = item?.state {
                Text("Preparing…").font(.system(size: 12.5)).foregroundStyle(Theme.muted)
            } else if case .waiting = item?.state {
                Badge(text: "Waiting", systemImage: "clock")
            } else if item == nil {
                Text("\(pictures) pages without text").font(.system(size: 12.5)).foregroundStyle(Theme.muted).monospacedDigit().fixedSize()
            }
        } content: { facts in
            if facts.isSigned, facts.pages.contains(where: { !$0.hasText }) {
                Notice(text: "Any change breaks the digital signature. The original stays as it is; only the new file loses it.")
            }
            TextStrip(sheets: sheets(entry))
        }
    }
}

extension WorkQueue.Item {
    func counts(for entry: FileShelf.Entry, reading: Job.Action) -> Bool {
        guard case .finished = state else { return true }
        return steps.last == reading && (started ?? .distantFuture) >= entry.added
    }
}

/// The languages to expect, as many as wanted.
struct LanguageMenu: View {
    @Environment(\.locale) private var locale
    @State private var known: [String] = []
    private let store = SettingsStore.shared

    var body: some View {
        Menu {
            ForEach(known, id: \.self) { code in
                Toggle(isOn: Binding(get: { store.settings.readingLanguages.contains(code) }, set: { set(code, $0) })) { Text(verbatim: name(code)) }
            }
        } label: {
            Text(verbatim: store.settings.readingLanguages.map(name).joined(separator: ", ")).lineLimit(1)
        }
        .frame(maxWidth: 220, alignment: .trailing)
        .accessibilityLabel(Text("Languages of the text"))
        .help("Languages of the text")
        .task {
            let codes = await Task.detached { (try? VNRecognizeTextRequest().supportedRecognitionLanguages()) ?? [] }.value
            known = codes.sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
            // An older macOS may not read Vietnamese yet.
            let usable = store.settings.readingLanguages.filter(codes.contains)
            if !codes.isEmpty, usable != store.settings.readingLanguages { store.settings.readingLanguages = usable.isEmpty ? ["en-US"] : usable }
        }
    }

    private func name(_ code: String) -> String {
        let plain = ["vi-VT": "vi", "en-US": "en"][code] ?? code
        return (locale.localizedString(forIdentifier: plain) ?? code).capitalizedFirst
    }

    private func set(_ code: String, _ isOn: Bool) {
        var codes = store.settings.readingLanguages.filter { $0 != code }
        if isOn { codes.append(code) }
        if !codes.isEmpty { store.settings.readingLanguages = codes }
    }
}

extension String {
    fileprivate var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
