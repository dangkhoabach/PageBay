import PageBayCore
import SwiftUI

/// Pictures into a PDF, and the pages of PDFs into pictures.
struct PicturesView: View {
    @Bindable private var navigation = Navigation.shared
    @AppStorage("tileWidth") private var tileWidth = PageGrid.defaultWidth
    private let table = PageTable.pictures, shelf = FileShelf.shared, queue = WorkQueue.shared
    @Bindable private var store = SettingsStore.shared

    var body: some View {
        HStack(spacing: 0) {
            Group { if navigation.takesPicturesOut { documents } else { pictures } }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if navigation.takesPicturesOut ? !shelf.entries.isEmpty : !table.files.isEmpty {
                ScrollView { options.padding(16) }
                    .frame(width: 268)
                    .background(Theme.sidebar)
                    .overlay(alignment: .leading) { Theme.line.frame(width: 1) }
            }
        }
        .toolbar {
            ToolbarGap()
            ToolbarItem(placement: .primaryAction) {
                Picker("Direction", selection: $navigation.takesPicturesOut) {
                    Text("Pictures to PDF").tag(false)
                    Text("PDF to pictures").tag(true)
                }
                .pickerStyle(.segmented).fixedSize()
            }
            ToolbarBreak()
            ToolbarItem(placement: .primaryAction) {
                Button { Panels.addFiles() } label: { Label("Add Files…", systemImage: "plus") }.help("Add Files…")
            }
            ToolbarBreak()
            ToolbarItem(placement: .primaryAction) {
                if navigation.takesPicturesOut {
                    MainButton(pageCount == 0 ? "Make Pictures" : "Make \(pageCount) Pictures", systemImage: "arrow.down", action: export)
                        .disabled(pageCount == 0 || queue.open.contains { $0.kind == .toPictures })
                } else {
                    MainButton(table.pages.isEmpty ? "Make a PDF…" : "Make a PDF, \(table.pages.count) Pages…", systemImage: "arrow.down", action: join)
                        .disabled(table.pages.isEmpty)
                }
            }
        }
    }

    // MARK: - Pictures to PDF

    @ViewBuilder private var pictures: some View {
        VStack(spacing: 0) {
            ForEach(table.problems) { ProblemRow(table: table, problem: $0) }.padding(.horizontal, 22).padding(.bottom, 8)
            if table.files.isEmpty, !table.isOpening {
                EmptyPage(title: "Drop pictures here", words: "Photos of papers, scans and screenshots become one PDF, a page each. The place and the camera a photo was taken with are left out.")
                    .takesFiles()
            } else {
                HStack {
                    Text("Drag them into the order you want").font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    Spacer()
                    TileSlider(width: $tileWidth)
                }
                .padding(.init(top: 6, leading: 22, bottom: 8, trailing: 22))
                PageGrid(table: table, width: tileWidth, showsNames: true) { PageMenu.make(for: table) }.clipped()
            }
            if let item = queue.items.last(where: { $0.kind == .fromPictures }) { WorkLine(item: item).barStyle() }
        }
    }

    private func join() {
        let sources = table.job(for: table.pages).sources
        guard let first = sources.first else { return }
        let original = URL(fileURLWithPath: first.path)
        guard let target = Panels.saveFile(named: original.deletingPathExtension().lastPathComponent, beside: original) else { return }
        queue.add([.init(kind: .fromPictures, title: target.lastPathComponent, sources: sources, steps: Self.steps(for: table, store.settings),
                         destination: .file(target), pageCount: table.pages.count)])
        table.markSaved()
    }

    /// The text is read before the pictures lose anything.
    static func steps(for table: PageTable, _ settings: PageBayCore.Settings) -> [Job.Action] {
        var steps = [Job.Action.picturesToPDF(paper: settings.paper, margin: settings.margin)]
        // The pictures of one file come out one after the other, all of them.
        let used = table.pages.reduce(into: [UUID]()) { if !$0.contains($1.file) { $0.append($1.file) } }
        var start: [UUID: Int] = [:], count = 0
        for id in used {
            start[id] = count
            count += table.files.first { $0.id == id }?.pageCount ?? 0
        }
        let picks = table.pages.map { PagePick(source: 0, page: start[$0.file, default: 0] + $0.number, turn: $0.turn) }
        if picks != (0..<count).map({ PagePick(source: 0, page: $0 + 1) }) { steps.append(.assemble(pages: picks)) }
        if settings.readsPictures { steps.append(settings.reading) }
        if settings.shrinksPictures { steps.append(.compress(settings.pictureLevel)) }
        return steps
    }

    // MARK: - PDF to pictures

    private var pageCount: Int { shelf.ready.reduce(0) { $0 + ($1.inspection?.pages.count ?? 0) } }

    @ViewBuilder private var documents: some View {
        if shelf.entries.isEmpty {
            EmptyPage(title: "Drop PDFs or folders here", words: "Every page becomes a picture of its own, in a folder next to the document.").takesFiles()
        } else {
            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(shelf.entries) { entry in
                        DocumentCard(entry: entry, kinds: [.toPictures], isCompact: true) { _ in EmptyView() } content: { _ in EmptyView() }
                    }
                }
                .padding(.init(top: 8, leading: 22, bottom: 22, trailing: 18))
            }
            .takesFiles()
        }
    }

    private func export() {
        queue.add(shelf.ready.map { entry in
            .init(kind: .toPictures, title: entry.name, sources: [entry.source], steps: [.pagesToPictures(store.settings.pictures)],
                  partNames: (1...(entry.inspection?.pages.count ?? 1)).map(String.init))
        })
    }

    // MARK: - Options

    @ViewBuilder private var options: some View {
        VStack(alignment: .leading, spacing: 14) {
            if navigation.takesPicturesOut {
                VStack(spacing: 0) {
                    choice("Format", $store.settings.pictures.format) {
                        Text(verbatim: "JPEG").tag(PictureExport.Format.jpeg)
                        Text(verbatim: "PNG").tag(PictureExport.Format.png)
                    }
                    Theme.line.frame(height: 1)
                    choice("Sharpness", $store.settings.pictures.resolution) {
                        ForEach([100, 150, 200, 300], id: \.self) { Text(verbatim: "\($0) dpi").tag($0) }
                    }
                }
                .padding(.horizontal, 14).card()
                Text("200 dpi is sharp on a screen, 300 dpi in print. JPEG is smaller, PNG keeps every pixel.").note()
            } else {
                VStack(spacing: 0) {
                    choice("Paper", $store.settings.paper) {
                        Text(verbatim: "A4").tag(PaperSize.a4)
                        Text(verbatim: "Letter").tag(PaperSize.letter)
                        Text("As the picture").tag(PaperSize.picture)
                    }
                    Theme.line.frame(height: 1)
                    choice("Margins", $store.settings.margin) {
                        Text("None").tag(0.0)
                        Text("Narrow").tag(18.0)
                        Text("Wide").tag(42.0)
                    }
                    Theme.line.frame(height: 1)
                    choice("Quality", quality) {
                        Text("As the picture").tag(CompressionLevel?.none)
                        ForEach(CompressionLevel.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                    }
                }
                .padding(.horizontal, 14).card()
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Make the text searchable").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text)
                        Text("Reads the pages after joining them").font(.system(size: 12)).foregroundStyle(Theme.muted)
                    }
                    .accessibilityHidden(true)
                    Spacer(minLength: 0)
                    Toggle("Make the text searchable", isOn: $store.settings.readsPictures).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                .padding(.horizontal, 14).padding(.vertical, 11).card()
                Text("A wide picture gets a wide page. The place and the camera a photo was taken with are left out.").note()
            }
        }
    }

    private var quality: Binding<CompressionLevel?> {
        Binding { store.settings.shrinksPictures ? store.settings.pictureLevel : nil } set: { level in
            store.settings.shrinksPictures = level != nil
            if let level { store.settings.pictureLevel = level }
        }
    }

    private func choice<Value: Hashable>(_ title: LocalizedStringKey, _ value: Binding<Value>, @ViewBuilder _ choices: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text).fixedSize().accessibilityHidden(true)
            Spacer(minLength: 0)
            Picker(title, selection: value, content: choices).labelsHidden().pickerStyle(.menu).buttonStyle(.borderless).tint(Theme.secondaryText)
        }
        .frame(minHeight: 44)
    }
}

extension Text {
    fileprivate func note() -> some View { font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true) }
}
