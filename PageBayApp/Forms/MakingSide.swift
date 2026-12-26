import PageBayCore
import SwiftUI

/// Beside the page while a form is being made: what to put there, and all
/// there is to say about the box in hand.
struct MakingSide: View {
    @Bindable var making: FormMaking
    private let stage = Stage.shared
    /// The answers of a list as they are being typed, a line each.
    @State private var answers = ""

    var body: some View {
        if let failure = making.failure {
            Text(failure.code.message).font(.system(size: 12.5)).foregroundStyle(Theme.danger).fixedSize(horizontal: false, vertical: true)
        } else if !making.isReady {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.top, 30)
        } else {
            tools
            if let box = making.box { details(box) } else { suggestions }
        }
    }

    // MARK: - Putting boxes there

    private var tools: some View {
        VStack(alignment: .leading, spacing: 10) {
            title("Put on the page")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                ForEach(FormMaking.Sort.allCases) { sort in
                    let isOn = making.tool == sort
                    Button { making.tool = isOn ? nil : sort } label: {
                        HStack(spacing: 7) {
                            Image(systemName: sort.symbol).foregroundStyle(isOn ? Theme.accentText : Theme.secondaryText).frame(width: 18).accessibilityHidden(true)
                            Text(sort.title).font(.system(size: 12)).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.85)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8).frame(height: 30)
                        .background(isOn ? Theme.selection : Theme.well, in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(isOn ? Theme.accentText : .clear, lineWidth: 1.5))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
            note(making.tool == nil ? "Choose one, then click or drag on the page. Tab goes from box to box." : "Click or drag on the page. Esc when done.")
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 10) {
            title("Let PageBay find them")
            note("Finds the dotted lines, empty squares and empty cells of a paper form, and names each box after the words beside it.")
            if making.isSuggesting { ProgressView().controlSize(.small) } else {
                HStack(spacing: 8) {
                    Button("This Page") { Task { await making.suggest(allPages: false) } }
                    if stage.count > 1 { Button("All \(stage.count) Pages") { Task { await making.suggest(allPages: true) } } }
                }
                .sideButton()
            }
            if let count = making.suggested {
                Text(count == 0 ? "Nothing new was found." : "\(count) boxes were put on the pages. Look through them: some may be too many, or missing.").font(.system(size: 12.5)).foregroundStyle(count == 0 ? Theme.secondaryText : Theme.good).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
    }

    // MARK: - The box in hand

    private func bind<Value: Equatable>(_ path: WritableKeyPath<FormBox, Value>, _ box: FormBox) -> Binding<Value> {
        Binding(get: { making.box?[keyPath: path] ?? box[keyPath: path] }, set: { making.set(path, $0) })
    }

    private func details(_ box: FormBox) -> some View {
        let sort = FormMaking.Sort(box.kind)
        return VStack(alignment: .leading, spacing: 10) {
            title(sort.title)
            field(sort == .radio ? "Question" : "Name", bind(\.name, box), prompt: Text("Named after the words beside it"))
            if case .radio(let value) = box.kind {
                field("Answer", Binding(get: { value }, set: { making.set(\.kind, .radio(value: $0)) }))
                note("Boxes with the same question belong together: one can choose only one of them.")
            }
            field("Hint for whoever fills it in", Binding(get: { making.box?.hint ?? "" }, set: { making.set(\.hint, $0.isEmpty ? nil : $0) }))
            if sort == .choice { list(box) }
            if case .cells(let count) = box.kind {
                Stepper(value: Binding(get: { count }, set: { making.set(\.kind, .cells($0)) }), in: 1...60) { Text("\(count) letters").font(.system(size: 13)).foregroundStyle(Theme.text).monospacedDigit() }
            }
            Toggle("Has to be filled in", isOn: bind(\.isRequired, box)).toggleStyle(.checkbox)
            if ![.check, .radio, .signature].contains(sort) { look(box) }
            Toggle("Draw a frame", isOn: bind(\.hasFrame, box)).toggleStyle(.checkbox)
            HStack(spacing: 8) {
                Button("Duplicate") { making.duplicate() }
                Button("Delete") { making.remove() }
            }
            .sideButton()
        }
        .font(.system(size: 13)).foregroundStyle(Theme.text)
        .padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
        .onChange(of: box.id, initial: true) { answers = box.options.map(\.title).joined(separator: "\n") }
    }

    @ViewBuilder private func list(_ box: FormBox) -> some View {
        Text("Answers, one on each line").font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText)
        TextEditor(text: $answers).font(.system(size: 13)).scrollContentBackground(.hidden).frame(height: 84).padding(6)
            .background(Theme.well, in: RoundedRectangle(cornerRadius: 9)).overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.strongLine))
            .accessibilityLabel(Text("Answers, one on each line"))
            .onChange(of: answers) {
                let lines = answers.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                // Those that stay keep what stands for them in the file.
                making.set(\.options, lines.map { line in box.options.first { $0.title == line } ?? .init(value: line, title: line) })
            }
        let isList = if case .list = box.kind { true } else { false }
        Picker("Shown as", selection: Binding(get: { isList }, set: { making.set(\.kind, $0 ? .list(allowsSeveral: false) : .choice(allowsOther: false)) })) {
            Text("A menu").tag(false)
            Text("An open list").tag(true)
        }
        .pickerStyle(.segmented).labelsHidden()
        switch box.kind {
        case .choice(let allowsOther): Toggle("Other answers may be typed", isOn: Binding(get: { allowsOther }, set: { making.set(\.kind, .choice(allowsOther: $0)) })).toggleStyle(.checkbox)
        case .list(let allowsSeveral): Toggle("Several may be chosen", isOn: Binding(get: { allowsSeveral }, set: { making.set(\.kind, .list(allowsSeveral: $0)) })).toggleStyle(.checkbox)
        default: EmptyView()
        }
    }

    @ViewBuilder private func look(_ box: FormBox) -> some View {
        HStack(spacing: 8) {
            Picker("Size", selection: bind(\.fontSize, box)) {
                Text("As large as fits").tag(0.0)
                ForEach(sizes(box), id: \.self) { Text("\($0.formatted()) pt").tag($0) }
            }
            .fixedSize()
            Spacer(minLength: 0)
            Picker("Where the words stand", selection: bind(\.alignment, box)) {
                Image(systemName: "text.alignleft").accessibilityLabel(Text("Left")).tag(0)
                Image(systemName: "text.aligncenter").accessibilityLabel(Text("Middle")).tag(1)
                Image(systemName: "text.alignright").accessibilityLabel(Text("Right")).tag(2)
            }
            .pickerStyle(.segmented).fixedSize()
        }
        .labelsHidden()
    }

    private func sizes(_ box: FormBox) -> [Double] {
        let usual = [8.0, 9, 10, 11, 12, 13, 14, 16, 18]
        return box.fontSize == 0 || usual.contains(box.fontSize) ? usual : (usual + [box.fontSize]).sorted()
    }

    private func field(_ title: LocalizedStringKey, _ text: Binding<String>, prompt: Text = Text(verbatim: "")) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).accessibilityHidden(true)
            TextField(title, text: text, prompt: prompt).accessibilityLabel(Text(title)).fieldStyle()
        }
    }

    private func title(_ words: LocalizedStringKey) -> some View { Text(words).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader) }
    private func note(_ words: LocalizedStringKey) -> some View { Text(words).font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true) }
}
