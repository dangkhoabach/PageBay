import Combine
import PageBayCore
import SwiftUI
import UniformTypeIdentifiers

/// Beside the document: its pages, its outline, what was noted, and what was
/// searched for.
struct ReadingColumn: View {
    enum Tab: String, CaseIterable {
        case pages, outline, notes, search

        var title: LocalizedStringKey {
            switch self {
            case .pages: "Thumbnails"
            case .outline: "Outline"
            case .notes: "Notes"
            case .search: "Search"
            }
        }

        var symbol: String {
            switch self {
            case .pages: "square.grid.2x2"
            case .outline: "list.bullet.indent"
            case .notes: "note.text"
            case .search: "magnifyingglass"
            }
        }
    }

    static let wantsToType = PassthroughSubject<Void, Never>()

    let paper: Reading.Paper
    let work: Reading
    @AppStorage("readerTab") private var tab = Tab.pages.rawValue

    var body: some View {
        VStack(spacing: 0) {
            Picker("Column", selection: $tab) {
                ForEach(Tab.allCases, id: \.rawValue) { Image(systemName: $0.symbol).accessibilityLabel(Text($0.title)).help($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented).labelsHidden().padding(.init(top: 8, leading: 14, bottom: 10, trailing: 14))
            switch Tab(rawValue: tab) ?? .pages {
            case .pages: PageRail(paper: paper)
            case .outline: OutlineList(paper: paper, work: work)
            case .notes: NoteList(paper: paper, work: work)
            case .search: SearchList()
            }
        }
        .frame(width: 260)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.sidebar)
        .overlay(alignment: .leading) { Theme.line.frame(width: 1) }
    }
}

/// A line where a list has nothing to show.
private struct Nothing: View {
    let words: LocalizedStringKey
    var body: some View { Text(words).font(.system(size: 12.5)).foregroundStyle(Theme.muted).multilineTextAlignment(.center).padding(.horizontal, 20).padding(.top, 24).frame(maxWidth: .infinity) }
}

private struct PageRail: View {
    let paper: Reading.Paper
    private let stage = Stage.shared

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    ForEach(1...max(1, paper.document.pageCount), id: \.self) { page in
                        Button { stage.turn(to: page) } label: {
                            VStack(spacing: 4) {
                                RailPage(source: paper.source, page: page)
                                Text(page, format: .number).font(.system(size: 11.5, weight: page == stage.page ? .semibold : .regular)).monospacedDigit().foregroundStyle(page == stage.page ? Theme.accentText : Theme.muted)
                            }
                            .padding(6).background(page == stage.page ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityLabel(Text("Page \(page)")).accessibilityAddTraits(page == stage.page ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 14)
            }
            .onChange(of: stage.page, initial: true) { scroll.scrollTo(stage.page) }
        }
    }
}

private struct RailPage: View {
    let source: Source
    let page: Int
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit().overlay(Rectangle().strokeBorder(.black.opacity(0.18), lineWidth: 0.5)).shadow(color: .black.opacity(0.16), radius: 2, y: 1)
            } else { Rectangle().fill(.white).aspectRatio(1 / 1.414, contentMode: .fit).opacity(0.7) }
        }
        .frame(width: 92, height: 130)
        .task(id: page) { image = await Thumbnails.shared.picture(of: source, page: page, size: 280) }
    }
}

// MARK: - Outline

private struct OutlineList: View {
    let paper: Reading.Paper
    let work: Reading
    @State private var chosen: UUID?
    @State private var renamed: UUID?
    @State private var folded: Set<UUID> = []
    private let stage = Stage.shared

    private struct Row: Identifiable { let item: OutlineItem, depth: Int; var id: UUID { item.id } }

    var body: some View {
        VStack(spacing: 0) {
            if rows.isEmpty {
                Nothing(words: paper.isSuggesting ? "Looking for headings…" : paper.hasNoHeadings ? "Nothing in this document looks like a heading. A scan has to be read first, on the page Text." : "This document has no outline yet. PageBay can make one of its chapters, sections and articles.")
                if !paper.isSuggesting { Button("Make an Outline") { Task { await work.suggestOutline() } }.sideButton().padding(.top, 12) } else { ProgressView().controlSize(.small).padding(.top, 12) }
                Spacer(minLength: 0)
            } else {
                ScrollView { LazyVStack(spacing: 1) { ForEach(rows, content: row) }.padding(.horizontal, 10).padding(.bottom, 10) }
            }
            HStack(spacing: 4) {
                Button("Add This Page", systemImage: "plus", action: add).help("Add This Page")
                Button("Take Out", systemImage: "minus") { if let chosen { remove(chosen) } }.disabled(chosen == nil).help("Take Out")
                Spacer(minLength: 0)
                Button("Up", systemImage: "arrow.up") { move { $0.move(chosen!, by: -1) } }.disabled(chosen == nil).help("Up")
                Button("Down", systemImage: "arrow.down") { move { $0.move(chosen!, by: 1) } }.disabled(chosen == nil).help("Down")
                Button("Below the One Before", systemImage: "increase.indent") { move { $0.indent(chosen!) } }.disabled(chosen == nil).help("Below the One Before")
                Button("One Level Up", systemImage: "decrease.indent") { move { $0.outdent(chosen!) } }.disabled(chosen == nil).help("One Level Up")
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless).padding(.horizontal, 14).frame(height: 38).overlay(alignment: .top) { Theme.line.frame(height: 1) }
        }
        .onChange(of: paper.original != nil, initial: true) { folded = Set(Self.closed(paper.layout.outline)) }
    }

    private static func closed(_ items: [OutlineItem]) -> [UUID] { items.flatMap { ($0.isOpen || $0.kids.isEmpty ? [] : [$0.id]) + closed($0.kids) } }

    private var rows: [Row] {
        func rows(_ items: [OutlineItem], _ depth: Int) -> [Row] { items.flatMap { [Row(item: $0, depth: depth)] + (folded.contains($0.id) ? [] : rows($0.kids, depth + 1)) } }
        return rows(paper.layout.outline, 0)
    }

    private func row(_ row: Row) -> some View {
        let item = row.item, isChosen = chosen == item.id
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            Button { folded.formSymmetricDifference([item.id]) } label: { Image(systemName: folded.contains(item.id) ? "chevron.right" : "chevron.down").font(.system(size: 9, weight: .semibold)).frame(width: 12) }
                .buttonStyle(.plain).foregroundStyle(Theme.muted).opacity(item.kids.isEmpty ? 0 : 1).disabled(item.kids.isEmpty).accessibilityLabel(Text(folded.contains(item.id) ? "Open" : "Close"))
            if renamed == item.id { TitleField(title: item.title) { new in rename(item.id, new) } } else {
                Text(verbatim: item.title).font(.system(size: 12.5, weight: row.depth == 0 ? .medium : .regular)).foregroundStyle(Theme.text).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let page = item.page { Text(page, format: .number).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Theme.muted) }
        }
        .padding(.leading, Double(min(row.depth, 6)) * 13).padding(.horizontal, 6).padding(.vertical, 5)
        .background(isChosen ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
        .onTapGesture(count: 2) { renamed = item.id }
        .simultaneousGesture(TapGesture().onEnded {
            chosen = item.id
            if let page = item.page { work.reader?.follow(Note(page: page, kind: .link(.page(page, top: item.top)))) }
        })
        .contextMenu {
            Button("Rename") { renamed = item.id }
            Button("Take Out") { remove(item.id) }
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
    }

    private func move(_ change: (inout [OutlineItem]) -> Void) {
        var outline = paper.layout.outline
        change(&outline)
        work.setOutline(outline)
    }

    private func remove(_ id: UUID) {
        move { _ = $0.take(id) }
        if chosen == id { chosen = nil }
    }

    private func rename(_ id: UUID, _ title: String) {
        renamed = nil
        guard !title.isEmpty else { return }
        move { $0.change(id) { $0.title = title } }
    }

    /// Named after the words that are chosen in the document.
    private func add() {
        let words = work.reader?.currentSelection?.string.map(MacFault.mended)?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
        let item = OutlineItem(title: words.isEmpty ? String(localized: "Page \(stage.page)", bundle: AppLocale.bundle) : String(words.prefix(120)), page: stage.page)
        move { outline in
            if let chosen, outline.insert(item, after: chosen) { return }
            // Where its page belongs.
            outline.insert(item, at: outline.firstIndex { ($0.page ?? 0) > stage.page } ?? outline.endIndex)
        }
        (chosen, renamed) = (item.id, item.id)
    }
}

private struct TitleField: View {
    @State var title: String
    let done: (String) -> Void
    @FocusState private var isTyping: Bool

    var body: some View {
        TextField("Title", text: $title).textFieldStyle(.plain).font(.system(size: 12.5)).focused($isTyping).onAppear { isTyping = true }
            .onSubmit { done(title.trimmingCharacters(in: .whitespaces)) }
            .onChange(of: isTyping) { if !isTyping { done(title.trimmingCharacters(in: .whitespaces)) } }
            .onExitCommand { done("") }
    }
}

extension [OutlineItem] {
    /// Does something in the list an entry stands in, wherever that is.
    @discardableResult
    private mutating func with(_ id: UUID, _ work: (inout [OutlineItem], Int) -> Void) -> Bool {
        if let place = firstIndex(where: { $0.id == id }) {
            work(&self, place)
            return true
        }
        for index in indices where self[index].kids.with(id, work) { return true }
        return false
    }

    mutating func change(_ id: UUID, _ edit: (inout OutlineItem) -> Void) { with(id) { edit(&$0[$1]) } }

    mutating func take(_ id: UUID) -> OutlineItem? {
        var taken: OutlineItem?
        with(id) { taken = $0.remove(at: $1) }
        return taken
    }

    mutating func insert(_ item: OutlineItem, after id: UUID) -> Bool { with(id) { $0.insert(item, at: $1 + 1) } }

    mutating func move(_ id: UUID, by step: Int) { with(id) { if $0.indices.contains($1 + step) { $0.swapAt($1, $1 + step) } } }

    mutating func indent(_ id: UUID) {
        with(id) { list, place in
            guard place > 0 else { return }
            let item = list.remove(at: place)
            list[place - 1].kids.append(item)
            list[place - 1].isOpen = true
        }
    }

    mutating func outdent(_ id: UUID) {
        func parent(_ items: [OutlineItem]) -> UUID? {
            for item in items { if item.kids.contains(where: { $0.id == id }) { return item.id } else if let found = parent(item.kids) { return found } }
            return nil
        }
        guard let parent = parent(self), let item = take(id) else { return }
        _ = insert(item, after: parent)
    }
}

// MARK: - Notes

private struct NoteList: View {
    let paper: Reading.Paper
    let work: Reading

    var body: some View {
        let notes = paper.layout.notes.filter { !$0.isLink }, pages = Dictionary(grouping: notes, by: \.page).sorted { $0.key < $1.key }
        VStack(spacing: 0) {
            if notes.isEmpty {
                Nothing(words: "Nothing is noted yet. Highlight words or put a note on a page, and it is listed here.")
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(pages, id: \.key) { page, notes in
                            Text("Page \(page)").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.muted).padding(.init(top: 10, leading: 8, bottom: 3, trailing: 8))
                            ForEach(notes.sorted { $0.bounds.maxY > $1.bounds.maxY }, content: row)
                        }
                    }
                    .padding(.horizontal, 10).padding(.bottom, 10)
                }
                Button("Save the Notes as Text…", action: export).buttonStyle(.borderless).frame(maxWidth: .infinity).frame(height: 38).overlay(alignment: .top) { Theme.line.frame(height: 1) }
            }
        }
    }

    private func row(_ note: Note) -> some View {
        let marked = paper.text(under: note)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: note.symbol).font(.system(size: 12, weight: .medium)).frame(width: 16)
                .foregroundStyle(Theme.accentText).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                if !marked.isEmpty {
                    Text(verbatim: marked).font(.system(size: 12)).foregroundStyle(Theme.secondaryText).lineLimit(2).padding(.leading, 6)
                        .overlay(alignment: .leading) { Capsule().fill(Color(red: note.ink[0], green: note.ink[1], blue: note.ink[2])).frame(width: 2.5) }
                }
                if !note.words.isEmpty { Text(verbatim: note.words).font(.system(size: 12.5)).foregroundStyle(Theme.text).lineLimit(4) } else if marked.isEmpty { Text(verbatim: String(localized: note.title, bundle: AppLocale.bundle)).font(.system(size: 12.5)).foregroundStyle(Theme.text) }
                if let author = note.author { Text(verbatim: author).font(.system(size: 11)).foregroundStyle(Theme.muted) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(work.chosen == note.id ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
        .onTapGesture {
            work.tool = .choose
            work.chosen = note.id
            work.reader?.reveal(note)
        }
        .contextMenu { Button("Delete") { work.remove([note.id]) } }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
    }

    private func export() {
        guard let entry = Stage.shared.entry else { return }
        DispatchQueue.main.async {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.plainText]
            panel.directoryURL = entry.url.deletingLastPathComponent()
            panel.nameFieldStringValue = "\(entry.url.deletingPathExtension().lastPathComponent) (\(WorkQueue.Kind.note.note)).txt"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do { try Data(Reading.report(paper, name: entry.name).utf8).write(to: url, options: .atomic) } catch { NSAlert(error: error).runModal() }
        }
    }
}

// MARK: - Search

private struct SearchList: View {
    @Bindable private var search = DocumentSearch.shared
    private let stage = Stage.shared
    @FocusState private var isTyping: Bool

    private struct Wanted: Equatable { let words: String, wholeWords: Bool, file: Date? }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                TextField("Search", text: $search.words, prompt: Text("Search the document")).accessibilityLabel(Text("Search the document")).fieldStyle().focused($isTyping).onSubmit { search.step(forward: true) }
                Button("Match Before", systemImage: "chevron.up") { search.step(forward: false) }.help("Match Before")
                Button("Next Match", systemImage: "chevron.down") { search.step(forward: true) }.help("Next Match")
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
            HStack {
                Toggle("Whole words", isOn: $search.wholeWords).toggleStyle(.checkbox)
                Spacer(minLength: 0)
                status
            }
            .font(.system(size: 12)).foregroundStyle(Theme.secondaryText).monospacedDigit()
            if search.words.isEmpty { Nothing(words: "Without accents every spelling is found: “hop dong” finds “hợp đồng”. With accents, only that word.") }
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) { ForEach(search.matches, content: row) }.padding(.bottom, 12)
                }
                .onChange(of: search.at) { search.current.map { scroll.scrollTo($0.id) } }
            }
        }
        .padding(.horizontal, 12)
        .task(id: Wanted(words: search.words, wholeWords: search.wholeWords, file: stage.entry?.inspection == nil ? nil : stage.entry?.added)) { search.search(stage.entry, from: stage.page) }
        .onAppear { isTyping = true }
        .onReceive(ReadingColumn.wantsToType) { isTyping = true }
    }

    @ViewBuilder private var status: some View {
        if search.matches.isEmpty, search.progress == nil { if !search.words.isEmpty { Text("Not found") } } else {
            HStack(spacing: 5) {
                if search.progress != nil { ProgressView().controlSize(.mini) }
                if let at = search.at { Text("\(at + 1) of \(search.matches.count)") }
            }
        }
    }

    private func row(_ match: DocumentSearch.Match) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            (Text(verbatim: match.before) + Text(verbatim: match.words).bold().foregroundColor(Theme.accentText) + Text(verbatim: match.after)).font(.system(size: 12)).foregroundStyle(Theme.text).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
            Text(match.page, format: .number).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(search.current == match ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
        .onTapGesture { search.show(match) }
        .id(match.id)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
    }
}
