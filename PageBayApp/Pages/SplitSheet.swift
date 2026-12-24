import PageBayCore
import SwiftUI

/// Takes the pages on the table apart into several files.
struct SplitSheet: View {
    private enum Way: CaseIterable { case single, every, ranges }

    let table: PageTable
    @State private var way = Way.single
    @State private var size = "2"
    @State private var ranges = ""
    @FocusState private var focused: Way?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Split \(table.pages.count) pages").font(.system(size: 17, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text("In the order they lie on the table. The numbers are their places there.").font(.system(size: 12.5)).foregroundStyle(Theme.muted)
            }
            Picker("How", selection: $way) {
                Text("Every page its own file").tag(Way.single)
                Text("A few pages in each file").tag(Way.every)
                Text("Pages I name").tag(Way.ranges)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            // The fields are below, not in the labels: there VoiceOver would
            // not find them.
            HStack(spacing: 8) {
                switch way {
                case .single: EmptyView()
                case .every:
                    Text("Pages in a file").accessibilityHidden(true)
                    TextField("Pages in a file", text: $size).accessibilityLabel(Text("Pages in a file")).fieldStyle(width: 56).multilineTextAlignment(.center).focused($focused, equals: .every)
                case .ranges:
                    TextField("Page numbers", text: $ranges, prompt: Text(verbatim: "1-3, 7, 10-")).accessibilityLabel(Text("Page numbers")).fieldStyle(width: 260).focused($focused, equals: .ranges)
                }
            }
            .frame(height: 30)
            .onChange(of: way) { DispatchQueue.main.async { focused = way } }

            Group {
                switch groups {
                case .success(let groups): 
                    Group {
                        if let folder = SettingsStore.shared.settings.folder {
                            Text("Makes \(groups.count) files, in a folder of their own in “\(FileManager.default.displayName(atPath: folder))”.")
                        } else {
                            Text("Makes \(groups.count) files, in a folder next to the original.")
                        }
                    }
                    .foregroundStyle(Theme.secondaryText)
                case .failure where way == .every: Text("Type how many pages go into each file.").foregroundStyle(Theme.secondaryText)
                case .failure(let failure): Text(failure.code == .nothingSelected ? "Every part between commas becomes a file." : failure.code.message)
                    .foregroundStyle(failure.code == .nothingSelected ? Theme.secondaryText : Theme.danger)
                }
            }
            .font(.system(size: 12.5))

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.sideButton().keyboardShortcut(.cancelAction)
                MainButton("Split") { if case .success(let groups) = groups { split(groups) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled((try? groups.get()) == nil)
            }
        }
        .foregroundStyle(Theme.text)
        .padding(22)
        .frame(width: 460)
        .background(Theme.card)
    }

    private var groups: Result<[[Int]], Failure> {
        let count = table.pages.count
        do {
            return .success(try way == .ranges ? PageRanges.parse(ranges, pageCount: count) : PageRanges.every(way == .single ? 1 : Self.number(size), pageCount: count))
        } catch { return .failure(error as? Failure ?? Failure(.badRange)) }
    }

    /// Read while it is typed: a field with a number format holds on to the
    /// old number until it is left, and a click on Split does not leave it.
    static func number(_ text: String) -> Int { Int(text.trimmingCharacters(in: .whitespaces)) ?? 0 }

    private func split(_ groups: [[Int]]) {
        WorkQueue.shared.add([Self.item(for: table, groups)])
        dismiss()
    }

    static func item(for table: PageTable, _ groups: [[Int]]) -> WorkQueue.Item {
        let (sources, action) = table.job(for: table.pages)
        // A file as it came needs no copy first, and its parts keep more of it.
        let isWhole = table.files.count == 1 && table.pages.map(\.number) == Array(1...table.files[0].pageCount) && table.pages.allSatisfy { $0.turn == 0 }
        return .init(kind: .split, title: URL(fileURLWithPath: sources[0].path).lastPathComponent, sources: sources,
                     steps: (isWhole ? [] : [action]) + [.split(groups: groups)], partNames: groups.map(PageRanges.text))
    }
}
