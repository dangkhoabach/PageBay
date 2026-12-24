import PageBayCore
import SwiftUI

/// Makes files lighter, and says how light before anything is done.
struct CompressView: View {
    @State private var target = ""
    private let shelf = FileShelf.shared, queue = WorkQueue.shared, store = SettingsStore.shared

    var body: some View {
        Group {
            if shelf.entries.isEmpty {
                EmptyPage(title: "Drop PDFs or folders here", words: "See how light they can get before you decide. Text stays text, and a file is never made larger.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if shelf.isBusy || !shelf.ready.isEmpty {
                            header
                            levels
                        }
                        ForEach(shelf.entries) { entry in card(entry) }
                    }
                    .padding(.init(top: 8, leading: 22, bottom: 22, trailing: 22))
                }
            }
        }
        .takesFiles()
        .onAppear { shelf.showsSizes = true }
        .onDisappear { shelf.showsSizes = false }
        .toolbar {
            ToolbarGap()
            ToolbarItem(placement: .primaryAction) { AddButton() }
            ToolbarBreak()
            ToolbarItem(placement: .primaryAction) {
                MainButton(title, systemImage: "arrow.down.right.and.arrow.up.left", action: start).disabled(isBusy || wanted.isEmpty)
            }
        }
    }

    // MARK: - Figures

    private var level: CompressionLevel { store.settings.level }
    /// In bytes, when a size to stay under was typed.
    private var limit: Int? { Self.bytes(target) }
    private var isBusy: Bool { queue.open.contains { $0.kind == .compress } }

    /// "2,5" and "2.5" both: a Vietnamese keyboard has the comma.
    static func bytes(_ text: String) -> Int? {
        Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")).flatMap { $0 > 0 && $0 < 100_000 ? Int($0 * 1_000_000) : nil }
    }

    /// Files that can get smaller, or that nobody has measured yet.
    private var wanted: [FileShelf.Entry] {
        shelf.ready.filter { entry in
            if let limit { return entry.size > limit }
            return !Self.isSmall(entry, level)
        }
    }

    /// Two percent are not worth another file.
    static func isSmall(_ entry: FileShelf.Entry, _ level: CompressionLevel) -> Bool {
        entry.estimates?[level].map { Double($0.bytes) > Double(entry.size) * 0.98 } ?? false
    }

    private func total(at level: CompressionLevel) -> Int? {
        var sum = 0
        for entry in shelf.ready {
            guard let estimates = entry.estimates else { return nil }
            sum += Self.isSmall(entry, level) ? entry.size : estimates[level]?.bytes ?? entry.size
        }
        return shelf.ready.isEmpty ? nil : sum
    }

    /// Nothing on the list would get smaller at this level.
    private var isDone: Bool { limit == nil && total(at: level) != nil && wanted.isEmpty }
    private var before: Int { shelf.ready.reduce(0) { $0 + $1.size } }

    private var title: LocalizedStringKey {
        if let limit { return "Make Each Fit \(limit.asFileSize)" }
        if isDone { return "Compress" }
        return total(at: level).map { "Compress to About \($0.asFileSize)" } ?? "Compress"
    }

    private func start() {
        let step = limit.map { Job.Action.compressToFit(bytes: $0) } ?? .compress(level)
        queue.add(wanted.map { .init(kind: .compress, title: $0.name, sources: [$0.source], steps: [step]) })
    }

    // MARK: - Parts

    private var header: some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 3) {
                if let after = total(at: level) {
                    Headline(figure: Text(verbatim: after.asFileSize), words: isDone ? "as light as this level makes it" : "instead of \(before.asFileSize)")
                } else {
                    SkeletonBlock(width: 170, height: 30).skeleton().frame(height: 44)
                }
                sample.font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Text("Or keep each under").foregroundStyle(Theme.secondaryText)
                TextField("Largest size in megabytes", text: $target, prompt: Text(verbatim: "5")).accessibilityLabel(Text("Largest size in megabytes")).fieldStyle(width: 58).multilineTextAlignment(.center)
                    .onSubmit { if !isBusy, !wanted.isEmpty, limit != nil { start() } }
                Text(verbatim: "MB").foregroundStyle(Theme.secondaryText)
            }
            .font(.system(size: 12.5))
            .fixedSize()
        }
    }

    private var sample: Text {
        guard total(at: level) != nil else { return Text("Trying out the levels…") }
        let estimates = shelf.ready.compactMap { $0.estimates?[level] }
        if estimates.allSatisfy(\.isExact) { return Text("Measured on every picture in these files") }
        return Text("Estimated from \(estimates.reduce(0) { $0 + $1.sample }) pictures in these files")
    }

    private var levels: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { ForEach(CompressionLevel.allCases, id: \.self) { button($0).frame(minWidth: 176) } }
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow { button(.light); button(.medium) }
                GridRow { button(.strong); button(.blackAndWhite) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("How much to compress"))
    }

    private func button(_ level: CompressionLevel) -> some View {
        let isChosen = limit == nil && level == self.level
        return Button {
            target = ""
            store.settings.level = level
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(level.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                if let size = total(at: level) {
                    Text(verbatim: "≈ " + size.asFileSize).font(.system(size: 20, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(isChosen ? Theme.accentText : Theme.text)
                } else {
                    SkeletonBlock(width: 86, height: 16).skeleton().frame(height: 24)
                }
                Text(level.words).font(.system(size: 12)).foregroundStyle(Theme.secondaryText).lineLimit(1).minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isChosen ? Theme.selection : Theme.card, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(isChosen ? Theme.accentText : Theme.line, lineWidth: isChosen ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private func card(_ entry: FileShelf.Entry) -> some View {
        let estimate = entry.estimates?[level], isSmall = Self.isSmall(entry, level)
        return DocumentCard(entry: entry, kinds: [.compress]) { facts in
            if let limit {
                if entry.size <= limit { Badge(text: "Small enough", systemImage: "checkmark") } else { Text(verbatim: entry.size.asFileSize).sizeStyle() }
            } else if isSmall {
                Badge(text: "Already small", systemImage: "checkmark")
            } else if let estimate {
                HStack(spacing: 7) {
                    Text(verbatim: entry.size.asFileSize).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(Theme.muted).accessibilityLabel(Text("becomes"))
                    Text(verbatim: (estimate.isExact ? "" : "≈ ") + estimate.bytes.asFileSize).sizeStyle()
                }
                .monospacedDigit().lineLimit(1).fixedSize()
            } else if entry.estimates == nil {
                SkeletonBlock(width: 90, height: 12).skeleton()
            }
        } content: { facts in
            if facts.isSigned { Notice(text: "Any change breaks the digital signature. The original stays as it is; only the new file loses it.") }
            if isSmall, limit == nil {
                Text("Nothing in it can get smaller without harm, so it stays as it is.").font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText)
            } else {
                WeightStrip(now: PageWeights.now(facts, size: entry.size), after: limit == nil ? estimate.map(PageWeights.after) : nil)
            }
        }
    }
}

extension Text {
    fileprivate func sizeStyle() -> some View { font(.system(size: 14.5, weight: .bold)).foregroundStyle(Theme.text) }
}

/// The same button on every page of the shelf.
struct AddButton: View {
    var body: some View {
        Button { Panels.addFiles() } label: { Label("Add Files…", systemImage: "plus").labelStyle(.titleAndIcon).padding(.horizontal, 6) }
    }
}
