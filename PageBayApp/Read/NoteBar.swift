import PageBayCore
import SwiftUI

/// Under the page: how the next note will look, or what can be done with the
/// one in hand.
struct NoteBar: View {
    let work: Reading
    @Bindable private var store = SettingsStore.shared
    private let signatures = SignatureBox.shared
    @State private var ownWords = ""
    @State private var isSigning = false

    static let pale = [[1, 0.86, 0.27], [0.62, 0.89, 0.53], [0.55, 0.83, 0.98], [1, 0.68, 0.79], [0.99, 0.74, 0.44]]
    static let strong = [[0.83, 0.18, 0.18], [0.11, 0.27, 0.66], [0.09, 0.45, 0.24], [0.1, 0.1, 0.1], [0.91, 0.47, 0.05]]

    var body: some View {
        if let note = work.note(work.chosen) { bar { chosen(note) } } else if work.tool != .choose, work.tool != .link { bar { next } } else if work.tool == .link { bar { hint("Draw a box over the words that lead somewhere.") } }
    }

    private func bar(@ViewBuilder _ content: () -> some View) -> some View { HStack(spacing: 14) { content() }.barStyle() }
    private func hint(_ words: LocalizedStringKey) -> some View { Text(words).font(.system(size: 12.5)).foregroundStyle(Theme.muted).lineLimit(2) }

    // MARK: - The next one

    @ViewBuilder private var next: some View {
        switch work.tool {
        case .highlight:
            inks($store.settings.notes.highlight, Self.pale)
            hint("Drag over the words. On a scan without text, draw a box.")
        case .underline, .strike:
            inks($store.settings.notes.markInk, Self.strong)
            hint("Drag over the words. On a scan without text, draw a box.")
        case .sticker:
            inks($store.settings.notes.highlight, Self.pale)
            hint("Click where the note belongs.")
        case .text:
            inks($store.settings.notes.textInk, Self.strong)
            size($store.settings.notes.textSize)
            hint("Click and type. Esc when done.")
        case .pen:
            inks($store.settings.notes.penInk, Self.strong)
            width($store.settings.notes.penWidth)
        case .box, .oval, .line, .arrow:
            inks($store.settings.notes.shapeInk, Self.strong)
            width($store.settings.notes.shapeWidth)
            hint("With Shift it comes out even.")
        case .stamp: stamps
        case .choose, .link: EmptyView()
        }
        Spacer(minLength: 0)
        Button("Done") { work.tool = .choose }.sideButton().fixedSize()
    }

    private var stamps: some View {
        HStack(spacing: 12) {
            Menu {
                ForEach(StampChoice.usual, id: \.words) { choice in Button { choose(choice) } label: { Text(verbatim: choice.words) } }
                if !store.settings.notes.stamps.isEmpty {
                    Divider()
                    ForEach(store.settings.notes.stamps, id: \.self) { words in Button { choose(StampChoice(words: words)) } label: { Text(verbatim: words) } }
                    Menu("Forget") { ForEach(store.settings.notes.stamps, id: \.self) { words in Button { store.settings.notes.stamps.removeAll { $0 == words } } label: { Text(verbatim: words) } } }
                }
                Divider()
                ForEach(Array(signatures.files.enumerated()), id: \.element) { index, file in Button("Signature \(index + 1)") { work.stamp = StampChoice(picture: file.path) } }
                Button("Draw or Type a Signature…") { isSigning = true }
                Button("A Picture…") { DispatchQueue.main.async { if let url = Panels.choosePicture() { work.stamp = StampChoice(picture: url.path) } } }
            } label: { if let stamp = work.stamp { stamp.picture == nil ? Text(verbatim: stamp.words) : Text("Picture") } else { Text("Choose a stamp") } }
                .fixedSize()
            TextField("Your own words", text: $ownWords).accessibilityLabel(Text("Your own words")).fieldStyle(width: 150).onSubmit {
                let words = ownWords.trimmingCharacters(in: .whitespaces)
                guard !words.isEmpty else { return }
                if !store.settings.notes.stamps.contains(words) { store.settings.notes.stamps.append(words) }
                choose(StampChoice(words: words))
                ownWords = ""
            }
            Toggle("With the date", isOn: Binding(get: { store.settings.notes.datesStamps }, set: {
                store.settings.notes.datesStamps = $0
                if let stamp = work.stamp { choose(stamp) }
            })).toggleStyle(.checkbox).font(.system(size: 12.5)).fixedSize()
            hint("Click where it goes.")
        }
        .sheet(isPresented: $isSigning) { SignatureSheet { work.stamp = StampChoice(picture: $0.path) } }
        .onAppear { if work.stamp == nil, let first = StampChoice.usual.first { choose(first) } }
    }

    private func choose(_ stamp: StampChoice) {
        var stamp = stamp
        if stamp.picture == nil { stamp.below = store.settings.notes.datesStamps ? StampChoice.today : "" }
        work.stamp = stamp
    }

    // MARK: - The one in hand

    @ViewBuilder private func chosen(_ note: Note) -> some View {
        Label { Text(verbatim: String(localized: note.title, bundle: AppLocale.bundle)) } icon: { Image(systemName: note.symbol) }.font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).fixedSize()
        switch note.kind {
        case .link(let target): LinkFields(work: work, note: note, target: target)
        case .other: hint(note.words.isEmpty ? "It comes from another program and can only be taken away." : "\(note.words)")
        default:
            switch note.kind {
            case .picture: EmptyView()
            case .highlight, .sticker: inks(ink(of: note), Self.pale)
            default: inks(ink(of: note), Self.strong)
            }
            switch note.kind {
            case .ink, .box, .oval, .line: width(Binding(get: { note.width }, set: { value in change(note) { $0.width = value } }))
            case .text(let font, let size): self.size(Binding(get: { size }, set: { value in
                var new = note
                new.kind = .text(font: font, size: value)
                work.put(work.reader?.fitted(new) ?? new)
            }))
            default: EmptyView()
            }
            if case .text = note.kind { hint("Double-click to write.") } else if case .stamp = note.kind {} else { NoteWords(work: work, note: note).id(note.id) }
        }
        Spacer(minLength: 0)
        Button("Delete", systemImage: "trash") { work.remove([note.id]) }.sideButton().fixedSize()
    }

    private func ink(of note: Note) -> Binding<[Double]> { Binding(get: { note.ink }, set: { value in change(note) { $0.ink = value } }) }

    private func change(_ note: Note, _ edit: (inout Note) -> Void) {
        var new = note
        edit(&new)
        work.put(new)
    }

    // MARK: - Pieces

    private func inks(_ ink: Binding<[Double]>, _ choices: [[Double]]) -> some View {
        HStack(spacing: 6) {
            ForEach(choices, id: \.self) { choice in
                let isOn = zip(choice, ink.wrappedValue).allSatisfy { abs($0 - $1) < 0.02 }
                Button { ink.wrappedValue = choice } label: {
                    Circle().fill(Color(red: choice[0], green: choice[1], blue: choice[2])).frame(width: 17, height: 17).overlay(Circle().strokeBorder(Theme.strongLine, lineWidth: 1))
                        .padding(3).overlay(Circle().strokeBorder(isOn ? Theme.accentText : .clear, lineWidth: 2)).contentShape(Circle())
                }
                .buttonStyle(.plain).accessibilityLabel(Text("Colour \(choices.firstIndex(of: choice)! + 1)")).accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .fixedSize()
    }

    private func width(_ width: Binding<Double>) -> some View {
        Picker("Thickness", selection: width) {
            ForEach([1.0, 2, 4, 8], id: \.self) { value in Text(value, format: .number).tag(value) }
            if ![1.0, 2, 4, 8].contains(width.wrappedValue) { Text(width.wrappedValue, format: .number.precision(.fractionLength(0...1))).tag(width.wrappedValue) }
        }
        .fixedSize()
    }

    private func size(_ size: Binding<Double>) -> some View {
        Stepper(value: size, in: 5...144, step: 1) { Text("\(Int(size.wrappedValue)) pt").font(.system(size: 12.5)).monospacedDigit() }.fixedSize()
    }
}

/// What one has to say about a note.
private struct NoteWords: View {
    let work: Reading
    let note: Note
    @State private var words = ""

    var body: some View {
        TextField("Comment", text: $words, prompt: Text("Write a comment"), axis: .vertical).lineLimit(1...4).textFieldStyle(.plain).font(.system(size: 13)).accessibilityLabel(Text("Comment"))
            .padding(.horizontal, 10).padding(.vertical, 6).frame(maxWidth: 420, minHeight: 30, alignment: .leading)
            .background(Theme.well, in: RoundedRectangle(cornerRadius: 9)).overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.color(light: 0x858D99, dark: 0x6C737E)))
            .onAppear { words = note.words }
            .onChange(of: note.words) { if words != note.words { words = note.words } }
            // One step back for all of it, not for every letter.
            .task(id: words) {
                guard words != note.words, (try? await Task.sleep(for: .milliseconds(600))) != nil else { return }
                keep()
            }
            .onDisappear(perform: keep)
    }

    private func keep() {
        guard var now = work.note(note.id), now.words != words else { return }
        now.words = words
        work.put(now)
    }
}

/// Where a link leads.
private struct LinkFields: View {
    let work: Reading
    let note: Note
    let target: Note.Target
    @State private var address = ""
    @State private var page = ""

    var body: some View {
        Picker("Leads to", selection: Binding(get: { if case .page = target { true } else { false } }, set: { put($0 ? .page(note.page, top: nil) : .web(address)) })) {
            Text("a web address").tag(false)
            Text("a page").tag(true)
        }
        .fixedSize()
        Group {
            if case .page = target {
                TextField("Page", text: $page).accessibilityLabel(Text("Page")).fieldStyle(width: 64).onSubmit(keep).onChange(of: page) { keep() }
                Text("of \(Stage.shared.count)").font(.system(size: 12.5)).foregroundStyle(Theme.muted).fixedSize()
            } else {
                TextField("Address", text: $address, prompt: Text(verbatim: "https://")).accessibilityLabel(Text("Address")).fieldStyle(width: 260).onSubmit(keep)
                    .task(id: address) { if (try? await Task.sleep(for: .milliseconds(600))) != nil { keep() } }
            }
        }
        .onChange(of: note.id, initial: true) {
            switch target {
            case .page(let number, _): page = String(number)
            case .web(let text): address = text
            }
        }
        .onChange(of: target) { if case .page(let number, _) = target, Int(page) != number { page = String(number) } }
    }

    private func keep() {
        if case .page(let old, _) = target {
            guard let number = Int(page), number != old, (1...max(1, Stage.shared.count)).contains(number) else { return }
            put(.page(number, top: nil))
        } else {
            var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
            // "dangkhoabach.vn" is meant as an address, and so is a mail.
            if !text.isEmpty, !text.contains(":") { text = text.contains("@") ? "mailto:" + text : "https://" + text }
            if case .web(text) = target { return }
            put(.web(text))
        }
    }

    private func put(_ target: Note.Target) {
        var new = note
        new.kind = .link(target)
        work.put(new)
    }
}
