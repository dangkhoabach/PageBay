import SwiftUI

/// Everything under way and everything done since PageBay was opened.
struct QueueView: View {
    private let queue = WorkQueue.shared

    var body: some View {
        Group {
            if queue.items.isEmpty {
                VStack(spacing: 7) {
                    Text("Nothing in the queue").font(.system(size: 18, weight: .bold)).foregroundStyle(Theme.text)
                    Text("What you start on the other pages, or from Finder, shows up here with its result.")
                        .font(.system(size: 13.5)).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).frame(maxWidth: 380)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        rows("At work", queue.open)
                        rows("Finished", queue.done)
                    }
                    .padding(.init(top: 14, leading: 22, bottom: 22, trailing: 22))
                }
            }
        }
        .toolbar {
            ToolbarGap()
            ToolbarItem(placement: .primaryAction) {
                Button { queue.clearDone() } label: { Text("Clear Finished").padding(.horizontal, 6) }.disabled(queue.done.isEmpty)
            }
        }
    }

    @ViewBuilder
    private func rows(_ title: LocalizedStringKey, _ items: [WorkQueue.Item]) -> some View {
        if !items.isEmpty {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.secondaryText)
                .padding(.leading, 4).padding(.top, 6).accessibilityAddTraits(.isHeader)
            // A row that moves from one list to the other is a new one: the
            // stack kept the old one, with its bar still travelling.
            ForEach(items, id: \.row) { QueueRow(item: $0) }
        }
    }
}

extension WorkQueue.Item {
    fileprivate struct Row: Hashable { let id: UUID, isOpen: Bool }
    fileprivate var row: Row { Row(id: id, isOpen: isOpen) }
}

private struct QueueRow: View {
    let item: WorkQueue.Item

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: item.kind.symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(hasFailed ? Theme.danger : Theme.accentText)
                .frame(width: 36, height: 36)
                .background((hasFailed ? Theme.danger : Theme.accent).opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text(item.kind.title).font(.system(size: 12.5)).foregroundStyle(Theme.muted).fixedSize()
                }
                WorkLine(item: item, namesResult: false)
            }
        }
        .padding(.init(top: 12, leading: 13, bottom: 13, trailing: 15))
        .card()
        .accessibilityElement(children: .contain)
        .contextMenu {
            if !item.isOpen { Button("Take off the list") { WorkQueue.shared.remove(item.id) } }
        }
    }

    private var hasFailed: Bool { if case .failed = item.state { true } else { false } }

    private var name: String {
        if case .finished(let result) = item.state, let file = result.files.first { file.lastPathComponent } else { item.title }
    }
}
