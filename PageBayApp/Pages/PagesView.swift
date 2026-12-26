import PageBayCore
import SwiftUI

/// The pages of one or more files on a table, to be put in order.
struct PagesView: View {
    @AppStorage("tileWidth") private var tileWidth = PageGrid.defaultWidth
    @Bindable private var navigation = Navigation.shared
    /// A finished save the user has put away.
    @State private var dismissed: UUID?
    private let table = PageTable.shared, queue = WorkQueue.shared

    var body: some View {
        VStack(spacing: 0) {
            ForEach(table.problems) { ProblemRow(table: table, problem: $0) }.padding(.horizontal, 22).padding(.bottom, 8)
            if table.files.isEmpty, !table.isOpening {
                EmptyPage(title: "Drop PDFs or pictures here", words: "Put their pages in order, join them, take them apart. The originals are never changed, and nothing leaves this Mac.")
                    .takesFiles()
            } else {
                HStack(spacing: 12) {
                    legend
                    TileSlider(width: $tileWidth)
                }
                .padding(.init(top: 6, leading: 22, bottom: 10, trailing: 22))
                if table.files.contains(where: \.isSigned) {
                    SignedNotice()
                        .padding(.horizontal, 22).padding(.bottom, 10)
                }
                // Not under the title bar: the grid scrolls by itself.
                PageGrid(table: table, width: tileWidth) { PageMenu.make(for: table) { Panels.save(table.chosen) } }
                    .clipped()
            }
            if let item = lastSave {
                HStack(spacing: 14) {
                    WorkLine(item: item)
                    if !item.isOpen {
                        Button("Close", systemImage: "xmark") { dismissed = item.id }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Theme.muted)
                    }
                }
                .barStyle()
            }
            if !table.selection.isEmpty { choiceBar }
        }
        .toolbar {
            ToolbarGap()
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Undo", systemImage: "arrow.uturn.backward") { table.undo() }.disabled(!table.canUndo).help("Undo")
                Button("Turn Right", systemImage: "rotate.right") { table.turn(table.selection) }.disabled(table.selection.isEmpty).help("Turn Right")
                Button("Take Out", systemImage: "trash") { table.remove(table.selection) }.disabled(table.selection.isEmpty).help("Take the chosen pages out")
            }
            ToolbarBreak()
            ToolbarItemGroup(placement: .primaryAction) {
                Button { Panels.addFiles() } label: { Label("Add Files…", systemImage: "plus") }.help("Add Files…")
                Button { navigation.isSplitting = true } label: { Text("Split…").padding(.horizontal, 6) }.disabled(table.pages.count < 2)
            }
            ToolbarBreak()
            ToolbarItem(placement: .primaryAction) {
                MainButton("Save as One PDF…", systemImage: "arrow.down") { Panels.save(table.pages) }.disabled(table.pages.isEmpty)
            }
        }
        .sheet(isPresented: $navigation.isCropping) { CropSheet(table: table).environment(\.locale, AppLocale.selected.locale) }
        .sheet(isPresented: $navigation.isSplitting) { SplitSheet(table: table).environment(\.locale, AppLocale.selected.locale) }
    }

    private var lastSave: WorkQueue.Item? {
        queue.items.last { [.join, .split].contains($0.kind) }.flatMap { $0.id == dismissed ? nil : $0 }
    }

    private var legend: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(Array(table.files.enumerated()), id: \.element.id) { index, file in
                    HStack(spacing: 7) {
                        Circle().fill(Color(nsColor: Theme.files[index % Theme.files.count])).frame(width: 8, height: 8).accessibilityHidden(true)
                        Text(verbatim: file.name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.text)
                            .lineLimit(1).truncationMode(.middle).frame(maxWidth: 220).fixedSize()
                        Text(table.pages.count { $0.file == file.id }, format: .number).font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.muted)
                        Button("Take this file off the table", systemImage: "xmark") { table.removeFile(file.id) }
                            .labelStyle(.iconOnly).buttonStyle(.plain).imageScale(.small).foregroundStyle(Theme.muted).help("Take this file off the table")
                    }
                    .padding(.horizontal, 11).frame(height: 30).card(radius: 10)
                    .contentShape(Rectangle())
                    .onTapGesture { table.select(Set(table.pages.filter { $0.file == file.id }.map(\.id))) }
                    .help(file.name)
                    .accessibilityElement(children: .contain)
                }
                if table.isOpening { ProgressView().controlSize(.small).accessibilityLabel(Text("Opening")) }
            }
            // The cards' own edges are not cut off.
            .padding(.vertical, 1)
        }
        .scrollIndicators(.never)
    }

    private var choiceBar: some View {
        HStack(spacing: 12) {
            Text("\(table.selection.count) pages chosen").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).fixedSize()
            Text(verbatim: choice).font(.system(size: 12.5)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            Button("Save These Pages…") { Panels.save(table.chosen) }.sideButton().fixedSize()
            Button("Turn Right", systemImage: "rotate.right") { table.turn(table.selection) }.sideButton().fixedSize()
            Menu {
                Button("Duplicate") { table.duplicate(table.selection) }
                Button("Empty Page After This") { Task { await table.addBlank() } }
                Button("Cut the Margins…") { navigation.isCropping = true }.disabled(table.chosen.allSatisfy { $0.blank != nil })
                Button("Turn Left") { table.turn(table.selection, by: -90) }
            } label: { Text("More") }.menuStyle(.button).sideButton().fixedSize()
            Button("Take Out", systemImage: "trash") { table.remove(table.selection) }.sideButton().fixedSize()
        }
        .barStyle()
    }

    /// "Contract: 1-3, 7 · Annex: 2": where the chosen pages come from.
    private var choice: String {
        let chosen = table.chosen
        return table.files.compactMap { file in
            let numbers = chosen.filter { $0.file == file.id }.map(\.number).sorted()
            return numbers.isEmpty ? nil : (file.name as NSString).deletingPathExtension + ": " + PageRanges.text(numbers).replacingOccurrences(of: ",", with: ", ")
        }.joined(separator: " · ")
    }
}

/// Small, medium or large pages.
struct TileSlider: View {
    @Binding var width: Double

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "doc").imageScale(.small).accessibilityHidden(true)
            Slider(value: $width, in: PageGrid.widths) { Text("Size of the pages") }.labelsHidden().controlSize(.mini).tint(Theme.accent).frame(width: 90)
            Image(systemName: "doc").imageScale(.large).accessibilityHidden(true)
        }
        .foregroundStyle(Theme.muted)
        .help("Size of the pages")
    }
}

@MainActor
enum PageMenu {
    final class Item: NSMenuItem {
        private let act: () -> Void

        init(_ title: String, _ act: @escaping () -> Void) {
            self.act = act
            super.init(title: title, action: #selector(run), keyEquivalent: "")
            target = self
        }

        required init(coder: NSCoder) { fatalError("not from a file") }
        @objc private func run() { act() }
    }

    /// For the chosen pages; `save` where they can be saved apart.
    static func make(for table: PageTable, save: (() -> Void)? = nil) -> NSMenu {
        let menu = NSMenu(), bundle = AppLocale.bundle
        menu.addItem(Item(String(localized: "Turn Right", bundle: bundle)) { table.turn(table.selection) })
        menu.addItem(Item(String(localized: "Turn Left", bundle: bundle)) { table.turn(table.selection, by: -90) })
        if let save { menu.addItem(Item(String(localized: "Save These Pages…", bundle: bundle), save)) }
        if save != nil {
            menu.addItem(.separator())
            menu.addItem(Item(String(localized: "Duplicate", bundle: bundle)) { table.duplicate(table.selection) })
            menu.addItem(Item(String(localized: "Empty Page After This", bundle: bundle)) { Task { await table.addBlank() } })
            menu.addItem(Item(String(localized: "Cut the Margins…", bundle: bundle)) { Navigation.shared.isCropping = true })
        }
        menu.addItem(.separator())
        menu.addItem(Item(String(localized: "Take Out", bundle: bundle)) { table.remove(table.selection) })
        return menu
    }
}

/// A file that could not be laid out, and what can be done about it.
struct ProblemRow: View {
    let table: PageTable
    let problem: PageTable.Problem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: problem.needsPassword ? "lock" : "exclamationmark.octagon").foregroundStyle(problem.needsPassword ? Theme.accentText : Theme.danger)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: problem.url.lastPathComponent).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                if problem.needsPassword {
                    PasswordRow(isWrong: problem.failure.code == .wrongPassword) { password in
                        table.dismiss(problem)
                        Task { await table.add([problem.url], password: password) }
                    }
                } else {
                    Text(problem.failure.code.message).font(.system(size: 12.5)).foregroundStyle(Theme.danger)
                }
            }
            Spacer(minLength: 8)
            Button("Close", systemImage: "xmark") { table.dismiss(problem) }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 14).padding(.vertical, 11).card(radius: 12)
        .accessibilityElement(children: .contain)
    }
}

extension View {
    /// A strip along the lower edge of a page.
    func barStyle() -> some View {
        padding(.horizontal, 22).padding(.vertical, 11).frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .background(Theme.sidebar).overlay(alignment: .top) { Theme.line.frame(height: 1) }
    }
}
