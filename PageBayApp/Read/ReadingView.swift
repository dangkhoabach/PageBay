import PageBayCore
import PDFKit
import SwiftUI

/// Reading a document, and noting on its pages what one thinks of it.
struct ReadingView: View {
    @AppStorage("readerMode") private var mode = PDFDisplayMode.singlePageContinuous.rawValue
    @AppStorage("readerIsNight") private var isNight = false
    @AppStorage("readerColumn") private var hasColumn = true
    /// In a window too narrow for both, the column lies over the document for
    /// as long as it is asked for.
    @State private var isPulledOut = false
    @Bindable private var work = Reading.shared
    private let shelf = FileShelf.shared, queue = WorkQueue.shared, stage = Stage.shared, store = SettingsStore.shared, search = DocumentSearch.shared

    var body: some View {
        Group {
            if shelf.entries.isEmpty {
                EmptyPage(title: "Drop a PDF here to read it", words: "Find words with or without their accents, highlight, note, stamp and link. The original stays as it is, and nothing leaves this Mac.")
            } else {
                GeometryReader { space in
                    let isNarrow = space.size.width < 770
                    HStack(spacing: 0) {
                        VStack(spacing: 0) {
                            if stage.entry?.inspection?.isSigned == true, work.paper?.changes != nil {
                                SignedNotice().padding(.horizontal, 22)
                            }
                            header
                            tools(isNarrow)
                            reader.frame(maxWidth: .infinity, maxHeight: .infinity)
                            if Aloud.shared.isOn { AloudBar(aloud: .shared) }
                            if work.paper?.original != nil { NoteBar(work: work) }
                            if let item = queue.items.last(where: { $0.kind == .note }) { WorkLine(item: item).barStyle() }
                        }
                        if hasColumn, !isNarrow, let paper = work.paper { ReadingColumn(paper: paper, work: work) }
                    }
                    .overlay(alignment: .trailing) {
                        if isNarrow, isPulledOut, let paper = work.paper { ReadingColumn(paper: paper, work: work).padding(.top, 72).shadow(color: .black.opacity(0.25), radius: 12, x: -3) }
                    }
                }
                .onReceive(ReadingColumn.wantsToType) { isPulledOut = true }
            }
        }
        .takesFiles()
        .task(id: stage.entry.flatMap { $0.inspection == nil ? nil : $0.added }) {
            guard let entry = stage.entry, entry.inspection != nil else { return }
            LastPages.shared.restore(entry, on: stage)
            await work.load(entry)
        }
        .onChange(of: stage.page) { if let entry = stage.entry { LastPages.shared.keep(entry, page: stage.page) } }
        .toolbar {
            ToolbarGap()
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Undo", systemImage: "arrow.uturn.backward") { work.undo() }.disabled(!work.canUndo).help("Undo")
            }
            ToolbarBreak()
            ToolbarItem(placement: .primaryAction) { AddButton() }
            ToolbarBreak()
            ToolbarItem(placement: .primaryAction) {
                MainButton(count > 1 ? "Save \(count) Files with Notes" : "Save the File with Notes", systemImage: "arrow.down") {
                    work.reader?.overlay.commit()
                    queue.add(work.jobs())
                    work.markDelivered()
                }
                .disabled(count == 0 || queue.open.contains { $0.kind == .note })
            }
        }
    }

    private var count: Int { work.changed.count }

    // MARK: - Above the page

    private var header: some View {
        HStack(spacing: 10) {
            if shelf.entries.count > 1 {
                Picker("File", selection: Binding(get: { stage.entry?.id }, set: { $0.map(stage.show) })) {
                    ForEach(shelf.entries) { Text(verbatim: $0.name).tag(Optional($0.id)) }
                }
                .labelsHidden().pickerStyle(.menu).frame(maxWidth: 280, alignment: .leading)
            } else if let entry = stage.entry {
                Text(verbatim: entry.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle).help(entry.url.path)
            }
            if let entry = stage.entry {
                Button("Take off the list", systemImage: "xmark") { shelf.remove(entry.id) }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Theme.muted).help("Take off the list")
            }
            Spacer(minLength: 0)
            if work.paper != nil {
                HStack(spacing: 4) {
                    Button("Smaller", systemImage: "minus.magnifyingglass") { work.reader?.zoomOut(nil) }.help("Smaller")
                    Button("Larger", systemImage: "plus.magnifyingglass") { work.reader?.zoomIn(nil) }.help("Larger")
                    Button("As wide as the window", systemImage: "arrow.left.and.right") { work.reader?.autoScales = true }.help("As wide as the window")
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
                if stage.count > 1 { PageField(stage: stage) }
            }
        }
        .frame(height: 30)
        .padding(.init(top: 4, leading: 22, bottom: 2, trailing: 18))
    }

    private func tools(_ isNarrow: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach([Tool.choose, .highlight, .underline, .strike, .sticker, .text, .pen], content: button)
            Menu {
                ForEach(Tool.shapes) { tool in Button { work.tool = tool } label: { Label(tool.title, systemImage: tool.symbol) } }
            } label: { icon(shape.symbol, isOn: Tool.shapes.contains(work.tool)) } primaryAction: { work.tool = Tool.shapes.contains(work.tool) ? .choose : shape }
                .menuStyle(.button).buttonStyle(.plain).fixedSize().help("Shapes").accessibilityLabel(Text("Shapes"))
            button(.stamp)
            button(.link)
            Spacer(minLength: 0)
            views(isNarrow)
        }
        .disabled(work.paper?.original == nil)
        .padding(.init(top: 0, leading: 18, bottom: 6, trailing: 18))
    }

    private func views(_ isNarrow: Bool) -> some View {
        HStack(spacing: 2) {
            Menu {
                Picker("Pages", selection: $mode) {
                    Text("One below the other").tag(PDFDisplayMode.singlePageContinuous.rawValue)
                    Text("Page by page").tag(PDFDisplayMode.singlePage.rawValue)
                    Text("Two side by side").tag(PDFDisplayMode.twoUpContinuous.rawValue)
                }
                .pickerStyle(.inline).labelsHidden()
                Toggle("Dark Pages", isOn: $isNight)
                Divider()
                Button("Show as Slides") { ReaderCommands.slides() }
                Button("Read Aloud") { Aloud.shared.start() }
            } label: { icon("book", isOn: false) }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("How the pages are shown").accessibilityLabel(Text("How the pages are shown"))
            Menu {
                Button("Print…") { ReaderCommands.print() }
                Button("Print without Notes…") { ReaderCommands.print(withNotes: false) }.disabled(work.paper?.layout.notes.contains { !$0.isLink } != true)
            } label: { icon("printer", isOn: false) } primaryAction: { ReaderCommands.print() }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("Print").accessibilityLabel(Text("Print"))
            Button { ReaderCommands.find() } label: { icon("magnifyingglass", isOn: false) }.buttonStyle(.plain).help("Find").accessibilityLabel(Text("Find"))
            Button { if isNarrow { isPulledOut.toggle() } else { hasColumn.toggle() } } label: { icon("sidebar.right", isOn: isNarrow ? isPulledOut : hasColumn) }.buttonStyle(.plain).help("Pages, outline and notes beside the document").accessibilityLabel(Text("Pages, outline and notes beside the document"))
        }
    }

    /// The shape used last stays in front.
    private var shape: Tool { Tool.shapes.contains(work.tool) ? work.tool : .box }

    private func button(_ tool: Tool) -> some View {
        Button {
            // Words that are chosen already are what is meant.
            if tool.marksWords, let reader = work.reader, reader.currentSelection?.string?.isEmpty == false { return reader.markSelection(tool) }
            work.tool = work.tool == tool ? .choose : tool
        } label: { icon(tool.symbol, isOn: work.tool == tool) }
            .buttonStyle(.plain).help(tool.title).accessibilityLabel(Text(tool.title)).accessibilityAddTraits(work.tool == tool ? .isSelected : [])
    }

    private func icon(_ symbol: String, isOn: Bool) -> some View {
        Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(isOn ? Theme.accentText : Theme.secondaryText).frame(width: 32, height: 28)
            .background(isOn ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
    }

    // MARK: - The pages

    @ViewBuilder private var reader: some View {
        switch stage.entry?.state {
        case .ready:
            if let paper = work.paper {
                ReaderHost(paper: paper, layout: paper.layout, original: paper.original != nil, tool: work.tool, chosen: work.chosen, page: stage.page, mode: PDFDisplayMode(rawValue: mode) ?? .singlePageContinuous, isNight: isNight,
                           settings: store.settings.notes, matches: search.matches, current: search.current)
                    .accessibilityLabel(Text("The document"))
                    .clipped()
            } else { ProgressView().controlSize(.small) }
        case .locked(let isWrong):
            if let entry = stage.entry {
                VStack(spacing: 12) {
                    Text("Locked with a password").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                    PasswordRow(isWrong: isWrong) { shelf.unlock(entry.id, with: $0) }
                }
            }
        case .failed(let failure):
            Label { Text(failure.code.message) } icon: { Image(systemName: "exclamationmark.octagon") }
                .font(.system(size: 13)).foregroundStyle(Theme.danger).frame(maxWidth: 380).padding(22)
        case .reading, nil: ProgressView().controlSize(.small)
        }
    }
}

/// Which page this is, and a field to go to another.
struct PageField: View {
    let stage: Stage
    @State private var typed = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        HStack(spacing: 4) {
            Button("Page Before", systemImage: "chevron.left") { stage.turn(to: stage.page - 1) }.disabled(stage.page == 1).help("Page Before")
            TextField("Page", text: $typed).textFieldStyle(.plain).multilineTextAlignment(.center).frame(width: 40, height: 22).background(Theme.well, in: RoundedRectangle(cornerRadius: 6)).focused($isTyping)
                .onSubmit {
                    if let page = Int(typed.trimmingCharacters(in: .whitespaces)) { stage.turn(to: page) }
                    isTyping = false
                }
                .onChange(of: stage.page, initial: true) { typed = String(stage.page) }
                .onChange(of: isTyping) { if !isTyping { typed = String(stage.page) } }
            Text("of \(stage.count)").foregroundStyle(Theme.secondaryText).fixedSize()
            Button("Next Page", systemImage: "chevron.right") { stage.turn(to: stage.page + 1) }.disabled(stage.page == stage.count).help("Next Page")
        }
        .font(.system(size: 12.5)).monospacedDigit().labelStyle(.iconOnly).buttonStyle(.borderless)
    }
}

private struct ReaderHost: NSViewRepresentable {
    let paper: Reading.Paper
    // What the view goes by: a change of any of them brings it up to date.
    let layout: Reading.Layout
    let original: Bool
    let tool: Tool
    let chosen: String?
    let page: Int
    let mode: PDFDisplayMode
    let isNight: Bool
    let settings: NoteSettings
    let matches: [DocumentSearch.Match]
    let current: DocumentSearch.Match?

    func makeNSView(context: Context) -> ReaderBox { ReaderBox() }

    func updateNSView(_ box: ReaderBox, context: Context) {
        Reading.shared.reader = box.reader
        box.isNight = isNight
        box.reader.settings = settings
        box.reader.show(paper, tool: tool, mode: mode)
        box.reader.show(matches: matches, current: current)
    }
}

/// Things the menus and the title bar do with the document in front.
@MainActor
enum ReaderCommands {
    static func print(withNotes: Bool = true) {
        let work = Reading.shared
        work.reader?.overlay.commit()
        // A turn later: the menu is still closing.
        DispatchQueue.main.async { if let paper = work.paper, let name = Stage.shared.entry?.name { Printing.print(paper, name: name, withNotes: withNotes) } }
    }

    static func slides() {
        guard let paper = Reading.shared.paper else { return }
        Slides.show(paper, from: Stage.shared.page) { Stage.shared.turn(to: $0) }
    }

    static func find() {
        UserDefaults.standard.set(true, forKey: "readerColumn")
        UserDefaults.standard.set(ReadingColumn.Tab.search.rawValue, forKey: "readerTab")
        ReadingColumn.wantsToType.send()
    }

    static func mark(_ tool: Tool) {
        guard let reader = Reading.shared.reader else { return }
        if tool.marksWords, reader.currentSelection?.string?.isEmpty == false { reader.markSelection(tool) } else { Reading.shared.tool = tool }
    }
}

/// Where one stopped reading, for the next time. Files are known by a number
/// made of their place, which does not tell their names.
@MainActor
final class LastPages {
    static let shared = LastPages(defaults: .standard)
    private let defaults: UserDefaults
    private var seen: Set<Date> = []
    private static let key = "lastPages"

    init(defaults: UserDefaults) { self.defaults = defaults }

    private static func sign(_ entry: FileShelf.Entry) -> String { entry.url.resolvingSymlinksInPath().path.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }.description }

    private var pages: [String] {
        get { defaults.stringArray(forKey: Self.key) ?? [] }
        set { defaults.set(newValue, forKey: Self.key) }
    }

    func page(of entry: FileShelf.Entry) -> Int? {
        let sign = Self.sign(entry) + "="
        return pages.first { $0.hasPrefix(sign) }.flatMap { Int($0.dropFirst(sign.count)) }
    }

    func keep(_ entry: FileShelf.Entry, page: Int) {
        guard (entry.inspection?.pages.count ?? 0) > 3 else { return }
        let sign = Self.sign(entry) + "="
        pages = ([sign + String(page)] + pages.filter { !$0.hasPrefix(sign) }).prefix(200).map(\.self)
    }

    /// Once for every file that is opened, and only from its first page.
    func restore(_ entry: FileShelf.Entry, on stage: Stage) {
        guard seen.insert(entry.added).inserted, stage.page == 1, let page = page(of: entry), page > 1 else { return }
        stage.turn(to: page)
    }
}

extension NoteSettings {
    func ink(for tool: Tool) -> [Double] {
        switch tool {
        case .highlight, .sticker: highlight
        case .underline, .strike: markInk
        case .pen: penInk
        case .text: textInk
        case .box, .oval, .line, .arrow: shapeInk
        case .choose, .stamp, .link: [0, 0, 0]
        }
    }
}
