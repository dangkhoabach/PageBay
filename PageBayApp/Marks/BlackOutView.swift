import Observation
import PageBayCore
import SwiftUI

/// The boxes drawn so far, on every file of the shelf.
@MainActor
@Observable
final class BlackOut: Steps {
    static let shared = BlackOut()

    /// By file, then by page from 1.
    typealias Boxes = [UUID: [Int: [CGRect]]]

    private(set) var boxes: Boxes = [:]
    private var past: [Boxes] = []
    private var future: [Boxes] = []

    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    func undo() {
        guard let last = past.popLast() else { return }
        future.append(boxes)
        boxes = last
    }

    func redo() {
        guard let next = future.popLast() else { return }
        past.append(boxes)
        boxes = next
    }

    func set(_ new: [CGRect], on page: Int, of file: UUID) { change { $0[file, default: [:]][page] = new.isEmpty ? nil : new } }

    /// Those that are there already are not put there twice. Returns how
    /// many were new.
    @discardableResult
    func add(_ found: [Redaction], to file: UUID) -> Int {
        var count = 0
        change { boxes in
            for place in found {
                let known = boxes[file]?[place.page] ?? []
                let new = place.boxes.filter { box in !known.contains { $0.insetBy(dx: -0.002, dy: -0.002).contains(box) } }
                count += new.count
                if !new.isEmpty { boxes[file, default: [:]][place.page] = known + new }
            }
        }
        return count
    }

    private func change(_ work: (inout Boxes) -> Void) {
        var new = boxes
        work(&new)
        guard new != boxes else { return }
        past = past.suffix(99) + [boxes]
        future = []
        boxes = new
    }

    func pages(of entry: FileShelf.Entry) -> [Redaction] {
        let count = entry.inspection?.pages.count ?? 0
        return (boxes[entry.id] ?? [:]).filter { $0.key <= count && !$0.value.isEmpty }.sorted { $0.key < $1.key }.map { Redaction(page: $0.key, boxes: $0.value) }
    }
}

/// Covers names, numbers and pictures for good: what is under a box is taken
/// out of the file, not painted over.
struct BlackOutView: View {
    @State private var words = ""
    @State private var answer: Answer?
    @State private var isLooking = false
    private let shelf = FileShelf.shared, queue = WorkQueue.shared, stage = Stage.shared, store = SettingsStore.shared, work = BlackOut.shared

    private struct Answer { let file: UUID, count: Int, new: Int, failure: Failure? }

    var body: some View {
        Group {
            if shelf.entries.isEmpty {
                EmptyPage(title: "Drop PDFs or folders here", words: "Draw boxes over names, numbers and faces. What is under them is taken out of the new file for good, not just painted over.")
            } else {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        PageStage(label: "The page. Draw a box over what has to go.", make: BoxCanvas.init, update: update)
                        if let item = queue.items.last(where: { $0.kind == .redact }) { WorkLine(item: item).barStyle() }
                    }
                    SideColumn {
                        search
                        list
                        explanation
                    }
                }
            }
        }
        .takesFiles()
        .onChange(of: stage.entry?.id) { answer = nil }
        .toolbar {
            ToolbarGap()
            ToolbarItem(placement: .primaryAction) { AddButton() }
            ToolbarBreak()
            ToolbarItem(placement: .primaryAction) {
                MainButton(count == 0 ? "Black Out" : "Black Out \(count) Places", systemImage: "eye.slash", action: start)
                    .disabled(count == 0 || queue.open.contains { $0.kind == .redact })
            }
        }
    }

    private var count: Int { shelf.ready.reduce(0) { $0 + work.pages(of: $1).reduce(0) { $0 + $1.boxes.count } } }

    private func start() { queue.add(Self.jobs(for: shelf.ready, work, store.settings)) }

    static func jobs(for entries: [FileShelf.Entry], _ work: BlackOut, _ settings: PageBayCore.Settings) -> [WorkQueue.Item] {
        entries.compactMap { entry in
            let pages = work.pages(of: entry)
            return pages.isEmpty ? nil : .init(kind: .redact, title: entry.name, sources: [entry.source], steps: [.redact(pages, languages: settings.readingLanguages, fixTones: settings.fixTones)])
        }
    }

    private func update(_ canvas: BoxCanvas) {
        guard let id = stage.entry?.id else { return }
        let page = stage.page
        canvas.boxes = work.boxes[id]?[page] ?? []
        canvas.onChange = { work.set($0, on: page, of: id) }
    }

    // MARK: - Beside the page

    private var search: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Every place of a word").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                TextField("Name or number", text: $words, prompt: Text("Name or number")).accessibilityLabel(Text("Name or number")).fieldStyle().onSubmit(look)
                Button("Mark", action: look).sideButton().disabled(isLooking || words.trimmingCharacters(in: .whitespaces).isEmpty || stage.entry?.inspection == nil)
            }
            if let answer, answer.file == stage.entry?.id {
                Group {
                    if let failure = answer.failure { Text(failure.code.message).foregroundStyle(Theme.danger) }
                    else if answer.count == 0 { Text("Not found in the text of this document.").foregroundStyle(Theme.secondaryText) }
                    else { Text("Places found: \(answer.count). New among them: \(answer.new).").foregroundStyle(Theme.secondaryText) }
                }
                .font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
            }
            if picturePages > 0 {
                Label { Text("\(picturePages) pages have no text to search. Look through them yourself, or read the document on the page Text first.") } icon: { Image(systemName: "exclamationmark.triangle") }
                    .font(.system(size: 12.5)).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
    }

    private var picturePages: Int { stage.entry?.inspection?.pages.count { !$0.hasText } ?? 0 }

    private func look() {
        guard let entry = stage.entry, entry.inspection != nil, !isLooking, !words.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        isLooking = true
        Task {
            do {
                let found = try await Engine.quick.run(Job(sources: [entry.source], action: .find(words))).found ?? []
                answer = Answer(file: entry.id, count: found.reduce(0) { $0 + $1.boxes.count }, new: work.add(found, to: entry.id), failure: nil)
                if let first = found.first, !found.contains(where: { $0.page == stage.page }), stage.entry?.id == entry.id { stage.turn(to: first.page) }
            } catch { answer = Answer(file: entry.id, count: 0, new: 0, failure: error as? Failure ?? Failure(.toolFailed)) }
            isLooking = false
        }
    }

    @ViewBuilder private var list: some View {
        if let entry = stage.entry {
            let pages = work.pages(of: entry)
            VStack(alignment: .leading, spacing: 6) {
                Text("Boxes").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
                if pages.isEmpty {
                    Text("None yet. Drag over the page to draw one. A box can be moved, and Delete takes it away.").font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                LazyVStack(spacing: 2) {
                    ForEach(pages, id: \.page) { place in
                        HStack(spacing: 8) {
                            Button { stage.turn(to: place.page) } label: {
                                HStack {
                                    Text("Page \(place.page)").fontWeight(place.page == stage.page ? .semibold : .regular).foregroundStyle(Theme.text)
                                    Spacer(minLength: 0)
                                    Text("\(place.boxes.count) places").foregroundStyle(Theme.muted)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Button("Take the boxes off this page", systemImage: "xmark") { work.set([], on: place.page, of: entry.id) }
                                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Theme.muted).help("Take the boxes off this page")
                        }
                        .font(.system(size: 12.5)).monospacedDigit()
                        .padding(.horizontal, 8).frame(height: 27)
                        .background(place.page == stage.page ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 7))
                    }
                }
                .padding(.horizontal, -8)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
        }
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What is under a box is taken out of the page, and the rest stays sharp. Where that cannot be done for certain, the page becomes a picture with the black in it.")
            Text("The outline, attachments, form entries and hidden details stay behind too: they often repeat what a page shows.")
            Text("Look through the new file before you send it.").fontWeight(.semibold)
        }
        .font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
    }
}
