import PageBayCore
import SwiftUI

/// Page numbers, a watermark and a signature, seen on the page before
/// anything is written.
struct MarksView: View {
    @Bindable private var store = SettingsStore.shared
    /// Pictures that were opened; nil for one that could not be.
    @State private var images: [Wanted: CGImage?] = [:]
    @State private var isFooter = true
    @State private var isSigning = false
    private let signatures = SignatureBox.shared
    private let shelf = FileShelf.shared, queue = WorkQueue.shared, stage = Stage.shared

    private struct Wanted: Hashable { let path: String, isCutOut: Bool }

    var body: some View {
        Group {
            if shelf.entries.isEmpty {
                EmptyPage(title: "Drop PDFs or folders here", words: "Number the pages, give them a header or a footer, write DRAFT across them or put your signature where it belongs. The originals stay as they are.")
            } else {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        if stage.entry?.inspection?.isSigned == true {
                            SignedNotice().padding(.horizontal, 22)
                        }
                        PageStage(label: "The page with its marks", make: MarkCanvas.init, update: update)
                        if let item = queue.items.last(where: { $0.kind == .mark }) { WorkLine(item: item).barStyle() }
                    }
                    SideColumn {
                        numbers
                        edges
                        watermark
                        signature
                    }
                }
            }
        }
        .takesFiles()
        .sheet(isPresented: $isSigning) { SignatureSheet { use($0) } }
        .task(id: wanted) {
            for picture in wanted where images[picture] == nil {
                images[picture] = await Task.detached { MarkPicture.open(picture.path, isCutOut: picture.isCutOut) }.value
            }
        }
        .toolbar {
            ToolbarGap()
            ToolbarItem(placement: .primaryAction) { AddButton() }
            ToolbarBreak()
            ToolbarItem(placement: .primaryAction) {
                MainButton(jobs.count > 1 ? "Mark \(jobs.count) Files" : "Make the Marked File", systemImage: "seal") { queue.add(jobs) }
                    .disabled(jobs.isEmpty || isMissing || queue.open.contains { $0.kind == .mark })
            }
        }
    }

    // MARK: - What will be done

    private var marks: MarkSettings { store.settings.marks }
    private var jobs: [WorkQueue.Item] { Self.jobs(for: shelf.ready, marks, shown: stage.entry?.id, page: stage.page) }

    /// "Only this page" is about the document in front, and no other.
    static func jobs(for entries: [FileShelf.Entry], _ settings: MarkSettings, shown: UUID?, page: Int) -> [WorkQueue.Item] {
        entries.compactMap { entry in
            let marks = settings.marks(for: entry.inspection?.pages.count ?? 0, shown: entry.id == shown ? page : nil, file: entry.url.deletingPathExtension().lastPathComponent, date: StampChoice.today)
            return marks.isEmpty ? nil : .init(kind: .mark, title: entry.name, sources: [entry.source], steps: [.mark(marks)])
        }
    }

    private var wanted: [Wanted] {
        [marks.hasWatermark && marks.hasLogo ? marks.logo : nil, marks.hasSignature ? marks.signature : nil].compactMap(\.self).filter { !$0.path.isEmpty }
            .map { Wanted(path: $0.path, isCutOut: $0.isCutOut) }
    }

    /// A picture that is needed cannot be opened, or not yet.
    private var isMissing: Bool { wanted.contains { image($0) == nil } }
    private func image(_ wanted: Wanted) -> CGImage? { images[wanted] ?? nil }
    private func image(of picture: Mark.Picture) -> CGImage? { image(Wanted(path: picture.path, isCutOut: picture.isCutOut)) }

    private func update(_ canvas: MarkCanvas) {
        let list = marks.marks(for: stage.count, shown: stage.page, file: stage.entry?.url.deletingPathExtension().lastPathComponent ?? "", date: StampChoice.today)
        (canvas.page, canvas.count) = (stage.page, stage.count)
        // The marks go by the page's shape, whatever its size.
        canvas.size = CGSize(width: 595, height: 595 / max(0.01, canvas.shape))
        canvas.painter = MarkPainter(list.map { mark in
            if case .picture(let picture) = mark { (mark, image(of: picture)) } else { (mark, nil) }
        })
        let isHere = switch marks.signedPages {
        case .shown, .all: true
        case .last: stage.page == stage.count
        }
        let picture = image(of: marks.signature)
        canvas.signature = marks.hasSignature && isHere && picture != nil ? marks.signature : nil
        if let picture { canvas.signatureShape = CGSize(width: picture.width, height: picture.height) }
        canvas.onMove = { store.settings.marks.signature = $0 }
    }

    // MARK: - Page numbers

    private var numbers: some View {
        MarkCard(symbol: "number", title: "Page numbers", isOn: $store.settings.marks.hasNumbers) {
            row("Look") {
                Picker("Look", selection: $store.settings.marks.numbers.format) { ForEach(formats, id: \.self) { Text(verbatim: sample($0)).tag($0) } }
            }
            row("Place") {
                Picker("Place", selection: $store.settings.marks.numbers.position) { ForEach(Mark.Numbers.Position.allCases, id: \.self) { Text($0.title).tag($0) } }
            }
            row("Size") {
                Picker("Size", selection: $store.settings.marks.numbers.size) {
                    Text("Small").tag(9.0)
                    Text("Normal").tag(11.0)
                    Text("Large").tag(14.0)
                }
            }
            row("Starts with") { NumberField(title: "Starts with", value: $store.settings.marks.numbers.first, range: 0...1_000_000) }
            row("Pages without, at the start") { NumberField(title: "Pages without, at the start", value: $store.settings.marks.numbers.skipped, range: 0...10000) }
        }
    }

    private var formats: [String] {
        let known = ["{n}", "{n} / {total}", "– {n} –", String(localized: "Page {n} of {total}", bundle: AppLocale.bundle, comment: "Keep {n} and {total}")]
        // Chosen while the app spoke another language.
        return known.contains(marks.numbers.format) ? known : known + [marks.numbers.format]
    }

    private func sample(_ format: String) -> String { format.replacingOccurrences(of: "{n}", with: "3").replacingOccurrences(of: "{total}", with: "12") }

    // MARK: - Header and footer

    private var edges: some View {
        MarkCard(symbol: "rectangle.topthird.inset.filled", title: "Header and footer", isOn: $store.settings.marks.hasEdges) {
            Picker("Edge", selection: $isFooter) {
                Text("Header").tag(false)
                Text("Footer").tag(true)
            }
            .labelsHidden().pickerStyle(.segmented)
            ForEach(isFooter ? [Mark.Numbers.Position.bottomLeft, .bottomCenter, .bottomRight] : [.topLeft, .topCenter, .topRight], id: \.self) { place in
                let text = Binding(get: { marks.edges.texts[place] ?? "" }, set: { store.settings.marks.edges.texts[place] = $0.isEmpty ? nil : $0 })
                HStack(spacing: 6) {
                    TextField(place.title, text: text, prompt: Text(place.title)).accessibilityLabel(Text(place.title)).fieldStyle()
                    Menu {
                        ForEach([("{n}", "Page number"), ("{total}", "Number of pages"), ("{date}", "Today's date"), ("{file}", "Name of the file")] as [(String, LocalizedStringKey)], id: \.0) { token, title in
                            Button(title) { text.wrappedValue += token }
                        }
                    } label: { Image(systemName: "plus") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Put in what changes").accessibilityLabel(Text("Put in what changes"))
                }
            }
            if marks.hasNumbers, marks.edges.texts[marks.numbers.position] != nil { note("The page numbers stand in the same place.") }
            row("On") {
                Picker("On", selection: $store.settings.marks.edges.pages) {
                    Text("Every page").tag(Mark.Edges.Pages.all)
                    Text("Pages 1, 3, 5…").tag(Mark.Edges.Pages.odd)
                    Text("Pages 2, 4, 6…").tag(Mark.Edges.Pages.even)
                }
            }
            row("Size") {
                Picker("Size", selection: $store.settings.marks.edges.size) {
                    Text("Small").tag(9.0)
                    Text("Normal").tag(11.0)
                    Text("Large").tag(14.0)
                }
            }
            row("Starts with") { NumberField(title: "Starts with", value: $store.settings.marks.edges.first, range: 0...1_000_000) }
            row("Pages without, at the start") { NumberField(title: "Pages without, at the start", value: $store.settings.marks.edges.skipped, range: 0...10000) }
        }
    }

    // MARK: - Watermark

    private var watermark: some View {
        MarkCard(symbol: "drop", title: "Watermark", isOn: $store.settings.marks.hasWatermark) {
            Picker("Watermark", selection: $store.settings.marks.hasLogo) {
                Text("Words").tag(false)
                Text("Picture").tag(true)
            }
            .labelsHidden().pickerStyle(.segmented)
            if marks.hasLogo {
                picker($store.settings.marks.logo)
                slider("Size", $store.settings.marks.logo.width, 0.1...1)
                slider("Strength", $store.settings.marks.logo.opacity, 0.05...1)
            } else {
                TextField("Words", text: $store.settings.marks.words.text, prompt: Text("DRAFT")).accessibilityLabel(Text("Words")).fieldStyle()
                row("Colour") {
                    Picker("Colour", selection: $store.settings.marks.words.tint) {
                        Text("Grey").tag(Mark.Words.Tint.grey)
                        Text("Red").tag(Mark.Words.Tint.red)
                        Text("Blue").tag(Mark.Words.Tint.blue)
                    }
                }
                row("Angle") {
                    Picker("Angle", selection: $store.settings.marks.words.isDiagonal) {
                        Text("Slanted").tag(true)
                        Text("Straight").tag(false)
                    }
                }
                slider("Size", $store.settings.marks.words.size, 0.2...0.95)
                slider("Strength", $store.settings.marks.words.opacity, 0.05...0.8)
            }
        }
    }

    // MARK: - Signature

    private var signature: some View {
        MarkCard(symbol: "signature", title: "Signature", isOn: $store.settings.marks.hasSignature) {
            if !signatures.files.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) { ForEach(Array(signatures.files.enumerated()), id: \.element) { index, file in kept(file, index + 1) } }.padding(1)
                }
                .scrollIndicators(.never)
            }
            Button("Draw or Type One…") { isSigning = true }.sideButton()
            if !signatures.holds(marks.signature.path) { picker($store.settings.marks.signature) }
            if !marks.signature.path.isEmpty {
                row("On") {
                    Picker("On", selection: Binding(get: { marks.signedPages }, set: {
                        store.settings.marks.signedPages = $0
                        if $0 == .last { stage.turn(to: stage.count) }
                    })) {
                        Text("Only this page").tag(MarkSettings.Pages.shown)
                        Text("The last page").tag(MarkSettings.Pages.last)
                        Text("Every page").tag(MarkSettings.Pages.all)
                    }
                }
                slider("Size", $store.settings.marks.signature.width, MarkCanvas.widths)
                if !signatures.holds(marks.signature.path) {
                    Toggle(isOn: $store.settings.marks.signature.isCutOut) { Text("Leave its paper behind").font(.system(size: 13)).foregroundStyle(Theme.text) }.toggleStyle(.checkbox)
                }
                note("Drag it into place on the page. The arrow keys move it bit by bit.")
                if marks.signedPages == .shown, shelf.ready.count > 1, let entry = stage.entry { note("Goes only on “\(entry.name)”, page \(stage.page).") }
            }
            note("This is a picture of a signature. It does not prove who signed, as a digital signature does.")
        }
    }

    private func use(_ file: URL) {
        store.settings.marks.signature.path = file.path
        store.settings.marks.hasSignature = true
    }

    /// One made earlier: a click takes it.
    private func kept(_ file: URL, _ number: Int) -> some View {
        let isOn = marks.signature.path == file.path
        return Button { isOn ? store.settings.marks.signature.path = "" : use(file) } label: {
            KeptSignature(file: file).frame(width: 92, height: 46).background(.white, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isOn ? Theme.accentText : Theme.strongLine, lineWidth: isOn ? 2 : 1))
        }
        .buttonStyle(.plain).accessibilityLabel(Text("Signature \(number)")).accessibilityAddTraits(isOn ? .isSelected : [])
        .contextMenu {
            Button("Delete This Signature") {
                if isOn { store.settings.marks.signature.path = "" }
                signatures.forget(file)
            }
        }
    }

    // MARK: - Pieces

    private func note(_ words: LocalizedStringKey) -> some View {
        Text(words).font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func picker(_ picture: Binding<Mark.Picture>) -> some View {
        let value = picture.wrappedValue, image = image(of: value)
        HStack(spacing: 10) {
            if value.path.isEmpty {
                Text("A photo of it on white paper will do.").font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            } else {
                Group {
                    if let image { Image(decorative: image, scale: 1).resizable().scaledToFit().padding(4) } else { Image(systemName: "photo").foregroundStyle(.gray) }
                }
                // It will be on paper.
                .frame(width: 92, height: 46).background(.white, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.strongLine)).accessibilityHidden(true)
                Spacer(minLength: 0)
            }
            Button(value.path.isEmpty ? "Choose…" : "Another…") {
                // A turn later: the button is still being let go.
                DispatchQueue.main.async { if let url = Panels.choosePicture() { choose(url, for: picture) } }
            }
            .sideButton()
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: { JobRunner.isPicture($0.path) }) else { return false }
            choose(url, for: picture)
            return true
        }
        if images[Wanted(path: value.path, isCutOut: value.isCutOut)] == .some(nil) {
            Text(Failure.Code.notAnImage.message).font(.system(size: 12)).foregroundStyle(Theme.danger)
        }
    }

    private func choose(_ url: URL, for picture: Binding<Mark.Picture>) {
        // Another picture may lie at the same place now.
        images = images.filter { $0.key.path != url.path }
        picture.wrappedValue.path = url.path
    }

    private func row(_ title: LocalizedStringKey, @ViewBuilder _ control: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 13)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true).accessibilityHidden(true)
            Spacer(minLength: 0)
            control().labelsHidden().pickerStyle(.menu).buttonStyle(.borderless).tint(Theme.secondaryText).fixedSize()
        }
        .frame(minHeight: 28)
    }

    private func slider(_ title: LocalizedStringKey, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 13)).foregroundStyle(Theme.text).frame(width: 66, alignment: .leading).accessibilityHidden(true)
            Slider(value: value, in: range).controlSize(.small).tint(Theme.accent).accessibilityLabel(Text(title))
                .accessibilityValue(Text(value.wrappedValue, format: .percent.precision(.fractionLength(0))))
        }
        .frame(minHeight: 26)
    }
}

/// One kind of mark: its switch, and once on, what there is to choose.
private struct MarkCard<Content: View>: View {
    let symbol: String
    let title: LocalizedStringKey
    @Binding var isOn: Bool
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.accentText).frame(width: 20).accessibilityHidden(true)
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).accessibilityHidden(true)
                Spacer(minLength: 0)
                Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            .frame(minHeight: 24)
            if isOn { content }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .accessibilityElement(children: .contain)
    }
}

/// A whole number, kept in its range.
private struct NumberField: View {
    let title: LocalizedStringKey
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        TextField(title, value: Binding(get: { value }, set: { value = min(max($0, range.lowerBound), range.upperBound) }), format: .number.grouping(.never))
            .multilineTextAlignment(.trailing).monospacedDigit().accessibilityLabel(Text(title)).fieldStyle(width: 64)
    }
}

extension Mark.Numbers.Position {
    var title: LocalizedStringKey {
        switch self {
        case .topLeft: "Top left"
        case .topCenter: "Top centre"
        case .topRight: "Top right"
        case .bottomLeft: "Bottom left"
        case .bottomCenter: "Bottom centre"
        case .bottomRight: "Bottom right"
        }
    }
}
