import PageBayCore
import SwiftUI

/// Word documents one can go on writing in.
struct WordView: View {
    private let shelf = FileShelf.shared, queue = WorkQueue.shared, store = SettingsStore.shared

    var body: some View {
        Group {
            if shelf.entries.isEmpty {
                EmptyPage(title: "Drop PDFs or folders here", words: "Paragraphs, tables, headers and footnotes become those of a Word document. Scans are read first, in Vietnamese and in English.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .center, spacing: 18) {
                            VStack(alignment: .leading, spacing: 3) {
                                if !shelf.ready.isEmpty { Headline(figure: Text("\(pages) pages"), words: "to go on writing in Word") }
                                Text("Paragraphs, tables, headers and footnotes stay what they are. The lines may break a little differently than in the PDF.")
                                    .font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                            if scans > 0 { LanguageMenu() }
                        }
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
                    MainButton(shelf.ready.count > 1 ? "Convert \(shelf.ready.count) Files to Word" : "Convert to Word", systemImage: "doc.richtext", action: start).disabled(shelf.ready.isEmpty)
                } else {
                    Button { working.forEach { queue.remove($0.id) } } label: { Label("Stop", systemImage: "xmark").labelStyle(.titleAndIcon).padding(.horizontal, 6) }
                }
            }
        }
    }

    private var working: [WorkQueue.Item] { queue.open.filter { $0.kind == .toWord } }
    private var pages: Int { shelf.ready.reduce(0) { $0 + ($1.inspection?.pages.count ?? 0) } }
    private var scans: Int { shelf.ready.reduce(0) { $0 + pictures(in: $1) } }
    private func pictures(in entry: FileShelf.Entry) -> Int { entry.inspection?.pages.count { !$0.hasText } ?? 0 }

    private func start() {
        queue.add(shelf.ready.map { .init(kind: .toWord, title: $0.name, sources: [$0.source], steps: [store.settings.word]) })
    }

    private func card(_ entry: FileShelf.Entry) -> some View {
        DocumentCard(entry: entry, kinds: [.toWord], isCompact: true) { _ in
            let count = pictures(in: entry)
            if count > 0 { Badge(text: "\(count) pages are read first", systemImage: "text.viewfinder", color: Theme.accentText) }
        } content: { _ in EmptyView() }
    }
}
