import PageBayCore
import SwiftUI

/// Forms, filled in on the page itself.
struct FormView: View {
    private let shelf = FileShelf.shared, queue = WorkQueue.shared, stage = Stage.shared, navigation = Navigation.shared
    @Bindable private var work = FormFilling.shared
    @Bindable private var making = FormMaking.shared
    /// Of the page in front, in points.
    @State private var size: CGSize?

    var body: some View {
        Group {
            if shelf.entries.isEmpty {
                EmptyPage(title: "Drop PDFs or folders here", words: "Fill in forms on the page itself, with every Vietnamese accent. The original stays empty.")
            } else {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        if stage.entry?.inspection?.isSigned == true {
                            SignedNotice().padding(.horizontal, 22)
                        }
                        if making.isOn {
                            PageStage(label: "The page with the boxes of the form", isBare: true, make: MakingCanvas.init, update: update)
                        } else {
                            PageStage(label: "The page with its boxes to fill in", isBare: true, make: FormCanvas.init, update: update)
                        }
                        if let item = queue.items.last(where: { $0.kind == (making.isOn ? .makeForm : .fill) }) { WorkLine(item: item).barStyle() }
                    }
                    SideColumn {
                        if let entry = stage.entry, entry.inspection != nil {
                            Picker("What to do", selection: $making.isOn) {
                                Text("Fill it in").tag(false)
                                Text("Make the form").tag(true)
                            }
                            .pickerStyle(.segmented).labelsHidden()
                            if making.isOn { MakingSide(making: making) } else { side(entry) }
                        }
                    }
                }
            }
        }
        .takesFiles()
        .task(id: wanted) { if let entry = stage.entry, entry.inspection != nil { await work.load(entry) } }
        .task(id: Shown(entry: wanted, page: stage.page, isMaking: making.isOn)) {
            guard making.isOn, let entry = stage.entry, entry.inspection != nil else { return }
            size = await Thumbnails.shared.size(of: entry.source, page: stage.page)
            await making.load(entry)
        }
        .toolbar {
            ToolbarGap()
            ToolbarItem(placement: .primaryAction) { AddButton() }
            ToolbarBreak()
            ToolbarItem(placement: .primaryAction) {
                if making.isOn {
                    let jobs = making.jobs()
                    MainButton(jobs.count > 1 ? "Save \(jobs.count) Forms" : "Save the Form", systemImage: "checklist") {
                        queue.add(jobs)
                        making.markDelivered()
                    }
                    .disabled(jobs.isEmpty || queue.open.contains { $0.kind == .makeForm })
                } else {
                MainButton(count > 1 ? "Save \(count) Forms" : "Save the Form", systemImage: "checklist") {
                    queue.add(work.jobs())
                    work.markDelivered()
                }
                .disabled(count == 0 || queue.open.contains { $0.kind == .fill })
                }
            }
        }
    }

    private struct Shown: Equatable { let entry: Date?, page: Int, isMaking: Bool }
    private var wanted: Date? { stage.entry.flatMap { $0.inspection == nil ? nil : $0.added } }
    private var count: Int { work.jobs().count }

    private func update(_ canvas: MakingCanvas) {
        canvas.size = size ?? CGSize(width: 595, height: 595 / max(0.01, canvas.shape))
        (canvas.boxes, canvas.chosen, canvas.tool) = (making.boxes.filter { $0.page == stage.page }, making.chosen, making.tool)
        canvas.onAdd = { making.add($0, in: $1, of: $2) }
        canvas.onMove = { making.move($0, to: $1, goesOn: $2) }
        canvas.onRemove = { making.remove() }
        canvas.onChoose = { id in
            if id == nil, making.chosen == nil { making.tool = nil }
            making.chosen = id
        }
    }

    private func update(_ canvas: FormCanvas) {
        guard let entry = stage.entry else { return }
        canvas.onChange = { field, spot, values, goesOn in work.set(values, for: field, at: spot.place, of: entry.id, goesOn: goesOn) }
        canvas.onSpot = { spot in
            work.spot = spot
            if let spot { work.show(spot, of: entry) }
        }
        canvas.show(work.form(of: entry) ?? PageBayCore.Form(), key: work.form(of: entry) == nil ? .distantPast : entry.added, page: stage.page, values: work.shown(entry), spot: work.spot)
    }

    // MARK: - Beside the page

    @ViewBuilder private func side(_ entry: FileShelf.Entry) -> some View {
        switch work.state(of: entry) {
        case .reading: ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.top, 30)
        case .failed(let failure): Text(failure.code.message).font(.system(size: 12.5)).foregroundStyle(Theme.danger).fixedSize(horizontal: false, vertical: true)
        case .ready(let form) where form.fields.isEmpty: nothing(form)
        case .ready(let form):
            progress(form, entry)
            if let field = form.fields.first(where: { $0.id == work.spot?.field }) { box(field, entry) }
            if form.hasCalculations {
                note("This form works out some boxes in a way PageBay does not know, so check those yourself.")
            }
            saving
        }
    }

    private func nothing(_ form: PageBayCore.Form) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(form.isForeign ? "A form for Adobe Acrobat only" : "No boxes to fill in").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
            Text(form.isForeign ? "It is made with an old technique that no other program shows. Print it to a PDF in Acrobat, then write on that."
                : "This document only looks like a form. Make it one, or write anywhere on it on the page Edit text.")
                .font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
            if !form.isForeign { Button("Make the Form") { making.isOn = true }.sideButton() }
            if !form.isForeign { Button("Write on the Page") {
                    TextEditing.shared.writesAnywhere = true
                    navigation.page = .edit
                }.sideButton() }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
    }

    private func progress(_ form: PageBayCore.Form, _ entry: FileShelf.Entry) -> some View {
        let asking = form.fields.filter(FormFilling.asks), empty = asking.filter { work.isEmpty($0, in: entry.id) }, needed = empty.count(where: \.isRequired)
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(asking.count - empty.count) of \(asking.count)").font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.text).monospacedDigit()
                Text("boxes filled in").font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText)
            }
            .accessibilityElement(children: .combine)
            if needed > 0 {
                Label { Text("\(needed) required boxes are empty") } icon: { Image(systemName: "exclamationmark.triangle") }.font(.system(size: 12.5)).foregroundStyle(Theme.warning)
            }
            HStack(spacing: 8) {
                Button("Next Empty Box") { if let next = work.nextEmpty(of: entry) { work.show(next, of: entry) } }.disabled(empty.isEmpty)
                Button("Start Over") { work.clear(entry.id) }.disabled(work.entries[entry.id] == nil).help("Takes away what you wrote in this file")
            }
            .sideButton()
            Text("Tab goes to the next box, Space sets a tick.").font(.system(size: 12)).foregroundStyle(Theme.muted)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
    }

    /// What the maker of the form says about the box.
    @ViewBuilder private func box(_ field: FormField, _ entry: FileShelf.Entry) -> some View {
        // Its bare name, such as "p1-t11", tells nobody anything.
        if field.hint != nil || field.maximum != nil || field.isRequired {
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: field.hint ?? field.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).textSelection(.enabled)
                if field.isRequired { Text("Required").font(.system(size: 12.5)).foregroundStyle(Theme.warning) }
                if let most = field.maximum {
                    Text("\(work.values(of: field, in: entry.id).first?.count ?? 0) of \(most) characters").font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).monospacedDigit()
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Label { Text(text) } icon: { Image(systemName: "function") }.font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
    }

    private var saving: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Make the answers part of the page", isOn: $work.isFinal).toggleStyle(.checkbox).font(.system(size: 13)).foregroundStyle(Theme.text)
            Text(work.isFinal ? "As if they had been printed: no boxes are left to fill in." : "The boxes stay boxes, so it can be filled in further.")
                .font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
    }
}
