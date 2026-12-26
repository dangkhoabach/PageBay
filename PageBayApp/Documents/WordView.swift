import PageBayCore
import SwiftUI

/// What a PDF can be made into.
enum ExportFormat: String, CaseIterable, Sendable {
    case word, excel, web, markdown

    var kind: WorkQueue.Kind {
        switch self {
        case .word: .toWord
        case .excel: .toExcel
        case .web: .toWeb
        case .markdown: .toMarkdown
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .word: "Word"
        case .excel: "Excel"
        case .web: "Web page"
        case .markdown: "Markdown"
        }
    }

    var promise: LocalizedStringKey {
        switch self {
        case .word: "to go on writing in Word"
        case .excel: "whose tables one can count with"
        case .web: "to read on any screen"
        case .markdown: "as plain text with its structure"
        }
    }

    var words: LocalizedStringKey {
        switch self {
        case .word: "Paragraphs, tables, headers, footnotes and stamps stay what they are, and lines break where they did wherever that is possible."
        case .excel: "Every table gets a sheet of its own, with its numbers as numbers. The words around the tables stay out; a document without tables comes on one sheet."
        case .web: "One file with the pictures in it. It fits narrow screens too, and has a dark look."
        case .markdown: "Headings, lists, tables, links and footnotes. Pictures stay out."
        }
    }

    func button(_ count: Int) -> LocalizedStringKey {
        switch self {
        case .word: count > 1 ? "Convert \(count) Files to Word" : "Convert to Word"
        case .excel: count > 1 ? "Convert \(count) Files to Excel" : "Convert to Excel"
        case .web: count > 1 ? "Make \(count) Web Pages" : "Make a Web Page"
        case .markdown: count > 1 ? "Convert \(count) Files to Markdown" : "Convert to Markdown"
        }
    }
}

/// Documents one can go on working in.
struct WordView: View {
    private let shelf = FileShelf.shared, queue = WorkQueue.shared, store = SettingsStore.shared
    @AppStorage("exportFormat") private var format = ExportFormat.word

    var body: some View {
        Group {
            if shelf.entries.isEmpty {
                EmptyPage(title: "Drop PDFs or folders here", words: "They become Word documents, Excel sheets, web pages or Markdown. Scans are read first, in Vietnamese and in English.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .center, spacing: 18) {
                            if !shelf.ready.isEmpty { Headline(figure: Text("\(pages) pages"), words: format.promise) }
                            Spacer(minLength: 0)
                            if scans > 0 { LanguageMenu() }
                        }
                        Picker("Format", selection: $format) { ForEach(ExportFormat.allCases, id: \.self) { Text($0.title).tag($0) } }
                            .pickerStyle(.segmented).labelsHidden().fixedSize()
                        // As high for each of them, so that nothing below moves.
                        Text(format.words).font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).lineLimit(2, reservesSpace: true).frame(maxWidth: 640, alignment: .leading)
                        ForEach(shelf.entries) { entry in card(entry) }
                        if scans > 0 {
                            Text("Names and numbers can come out wrong. Check them before you quote from a scan.").font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText)
                        }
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
                if working.isEmpty {
                    MainButton(format.button(shelf.ready.count), systemImage: format.kind.symbol, action: start).disabled(shelf.ready.isEmpty)
                } else {
                    Button { working.forEach { queue.remove($0.id) } } label: { Label("Stop", systemImage: "xmark").labelStyle(.titleAndIcon).padding(.horizontal, 6) }
                }
            }
        }
    }

    private var working: [WorkQueue.Item] { queue.open.filter { item in ExportFormat.allCases.contains { $0.kind == item.kind } } }
    private var pages: Int { shelf.ready.reduce(0) { $0 + ($1.inspection?.pages.count ?? 0) } }
    private var scans: Int { shelf.ready.reduce(0) { $0 + pictures(in: $1) } }
    private func pictures(in entry: FileShelf.Entry) -> Int { entry.inspection?.pages.count { !$0.hasText } ?? 0 }

    private func start() {
        queue.add(shelf.ready.map { .init(kind: format.kind, title: $0.name, sources: [$0.source], steps: [store.settings.export(format)]) })
    }

    private func card(_ entry: FileShelf.Entry) -> some View {
        DocumentCard(entry: entry, kinds: Set(ExportFormat.allCases.map(\.kind)), isCompact: true) { _ in
            let count = pictures(in: entry)
            if count > 0 { Badge(text: "\(count) pages are read first", systemImage: "text.viewfinder", color: Theme.accentText) }
        } content: { _ in EmptyView() }
    }
}
