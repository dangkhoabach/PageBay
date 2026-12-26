import PageBayCore
import SwiftUI

/// Words of a PDF changed on the page itself, with the fonts it has.
struct EditView: View {
    private let shelf = FileShelf.shared, queue = WorkQueue.shared, stage = Stage.shared, navigation = Navigation.shared
    @Bindable private var work = TextEditing.shared

    private struct Wanted: Equatable { let added: Date?, page: Int }

    var body: some View {
        Group {
            if shelf.entries.isEmpty {
                EmptyPage(title: "Drop PDFs or folders here", words: "Click a paragraph and type. The new words take the fonts of the document, and the rest of the page stays as it was.")
            } else {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        if stage.entry?.inspection?.isSigned == true {
                            Notice(text: "Any change breaks the digital signature. The original stays as it is; only the new file loses it.").padding(.horizontal, 22)
                        }
                        PageStage(label: "The page. Click a paragraph to change it.", instead: version?.edits.isEmpty != false ? nil : version?.source, make: EditCanvas.init, update: update)
                        if let item = queue.items.last(where: { $0.kind == .edit }) { WorkLine(item: item).barStyle() }
                    }
                    SideColumn {
                        if let entry = stage.entry, entry.inspection != nil {
                            words
                            writing
                            warnings(entry)
                            list(entry)
                        }
                    }
                }
            }
        }
        .takesFiles()
        .task(id: Wanted(added: stage.entry.flatMap { $0.inspection == nil ? nil : $0.added }, page: stage.page)) {
            if let entry = stage.entry, entry.inspection != nil { await work.load(entry, page: stage.page) }
        }
        .toolbar {
            ToolbarGap()
            ToolbarItem(placement: .primaryAction) { AddButton() }
            ToolbarBreak()
            ToolbarItem(placement: .primaryAction) {
                MainButton(count > 1 ? "Save \(count) Changed Files" : "Save the Changed File", systemImage: "character.cursor.ibeam") {
                    Task {
                        await work.settle()
                        queue.add(work.jobs())
                        work.markDelivered()
                    }
                }
                .disabled(count == 0 && !work.hasDraft || queue.open.contains { $0.kind == .edit })
            }
        }
    }

    private var count: Int { shelf.ready.count { !work.changes(of: $0).isEmpty } }
    private var version: TextEditing.Version? { stage.entry.flatMap { work.version(of: $0, page: stage.page) } }

    private func update(_ canvas: EditCanvas) {
        guard let entry = stage.entry else { return }
        let page = stage.page
        work.canvas = canvas
        // Before the ways to the new page: what is open belongs to the old.
        canvas.show(version, key: AnyHashable([AnyHashable(entry.added), AnyHashable(page)]), isBusy: work.isBusy, writesAnywhere: work.writesAnywhere)
        canvas.onEdit = { work.change($0, on: entry, page: page) }
        canvas.onDraft = { if work.hasDraft != $0 { work.hasDraft = $0 } }
        canvas.onStyle = { style, alignment in
            if work.style != style { work.style = style }
            if work.alignment != alignment { work.alignment = alignment }
        }
    }

    // MARK: - Beside the page

    private static let fonts = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }

    @ViewBuilder private var words: some View {
        if let style = work.style {
            VStack(alignment: .leading, spacing: 10) {
                Text("The words").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
                Picker("Font", selection: Binding(get: { style.face.family }, set: { family in work.canvas?.apply { $0.font = family } })) {
                    ForEach(Self.fonts, id: \.self) { Text(verbatim: $0).tag($0) }
                }
                .labelsHidden()
                HStack(spacing: 8) {
                    TextField("Size", value: Binding(get: { style.size }, set: { size in work.canvas?.apply { $0.size = min(max(size, 2), 400) } }), format: .number.precision(.fractionLength(0...1)).grouping(.never))
                        .multilineTextAlignment(.trailing).monospacedDigit().accessibilityLabel(Text("Size")).fieldStyle(width: 58)
                    Stepper("Size", value: Binding(get: { style.size }, set: { size in work.canvas?.apply { $0.size = min(max(size, 2), 400) } }), in: 2...400, step: 1).labelsHidden()
                    Spacer(minLength: 0)
                    ColorPicker("Colour", selection: Binding(get: { Color(cgColor: style.color) }, set: { recolour($0) }), supportsOpacity: false).labelsHidden().help("Colour")
                }
                HStack(spacing: 6) {
                    toggle("Bold", "bold", style.isBold) { $0.isBold.toggle() }
                    toggle("Italic", "italic", style.isItalic) { $0.isItalic.toggle() }
                    toggle("Underline", "underline", style.isUnderlined) { $0.isUnderlined.toggle() }
                    Spacer(minLength: 0)
                    Picker("Alignment", selection: Binding(get: { work.alignment }, set: { work.canvas?.align($0) })) {
                        ForEach(TextBlock.Alignment.allCases, id: \.self) { Image(systemName: $0.symbol).accessibilityLabel(Text($0.title)).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                Text("For the words you select, or for the whole paragraph when none are.").font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Done") { work.canvas?.commit() }.sideButton()
                    Button("Delete Paragraph", role: .destructive) { work.canvas?.deleteParagraph() }.sideButton()
                }
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("Click a paragraph to change it").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
                Text("Drag it to move it. A click beside it or Esc puts the new words on the page, and ⌘Z takes them back.").font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
        }
    }

    private func toggle(_ title: LocalizedStringKey, _ symbol: String, _ isOn: Bool, _ change: @escaping (inout TextStyle) -> Void) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: { _ in work.canvas?.apply(change) })) { Image(systemName: symbol).frame(width: 16) }
            .toggleStyle(.button).help(title).accessibilityLabel(Text(title))
    }

    private func recolour(_ color: Color) {
        guard let new = NSColor(color).usingColorSpace(.sRGB) else { return }
        work.canvas?.apply { $0.ink = [new.redComponent, new.greenComponent, new.blueComponent].map { (Double($0) * 1000).rounded() / 1000 } }
    }

    private var writing: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("New text where I click", isOn: $work.writesAnywhere).toggleStyle(.checkbox).font(.system(size: 13)).foregroundStyle(Theme.text)
            Text("Also for papers with lines to fill in that are not real form boxes.").font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
    }

    @ViewBuilder private func warnings(_ entry: FileShelf.Entry) -> some View {
        let notes = work.notes(of: entry, page: stage.page), stoodIn = notes.reduce(into: [:]) { $0.merge($1.stoodIn) { $1 } }.sorted { $0.key < $1.key }
        if let failure = work.failure, failure.page == TextEditing.Page(file: entry.id, number: stage.page) { warning(Text(failure.code.message), Theme.danger) }
        if notes.last?.isCrowded == true {
            VStack(alignment: .leading, spacing: 10) {
                if work.room(on: entry, page: stage.page) != nil {
                    warning(Text("The new words run into what stands below them."))
                    Button("Move the Rest Down") { work.makeRoom(on: entry, page: stage.page) }.sideButton().disabled(work.isBusy)
                } else {
                    warning(Text("The new words run into others. Drag the paragraph elsewhere, make it shorter or the letters smaller."))
                }
            }
        }
        ForEach(stoodIn, id: \.key) { name, family in warning(Text("The font \(name) is not on this Mac, so the paragraph is written in \(family) now.")) }
        if let version, version.blocks.isEmpty, entry.inspection?.pages.indices.contains(stage.page - 1) == true, entry.inspection?.pages[stage.page - 1].hasText == false {
            VStack(alignment: .leading, spacing: 10) {
                warning(Text("This page is a picture without words. Let PageBay read it first, then its paragraphs can be changed."))
                Button("Read the Document") { navigation.page = .text }.sideButton()
            }
        } else if version?.blocks.contains(where: \.isHidden) == true {
            Text("On a scan, the old words are covered with the colour of the paper and the new ones written over them.").font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func warning(_ text: Text, _ color: Color = Theme.warning) -> some View {
        Label { text } icon: { Image(systemName: "exclamationmark.triangle") }.font(.system(size: 12.5)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func list(_ entry: FileShelf.Entry) -> some View {
        let changes = work.changes(of: entry)
        if !changes.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Changed pages").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
                LazyVStack(spacing: 2) {
                    ForEach(changes, id: \.page) { page, count in
                        Button { stage.turn(to: page) } label: {
                            HStack {
                                Text("Page \(page)").fontWeight(page == stage.page ? .semibold : .regular).foregroundStyle(Theme.text)
                                Spacer(minLength: 0)
                                Text("\(count) changes").foregroundStyle(Theme.muted)
                            }
                            .font(.system(size: 12.5)).monospacedDigit()
                            .padding(.horizontal, 8).frame(height: 27)
                            .background(page == stage.page ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, -8)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
        }
    }
}

extension TextBlock.Alignment {
    var symbol: String {
        switch self {
        case .left: "text.alignleft"
        case .center: "text.aligncenter"
        case .right: "text.alignright"
        case .justified: "text.justify"
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .left: "Left"
        case .center: "Centre"
        case .right: "Right"
        case .justified: "Both edges"
        }
    }
}
