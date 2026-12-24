import PageBayCore
import QuickLook
import SwiftUI

/// What became of one piece of work, in a line: under the file it is about,
/// and in the queue.
struct WorkLine: View {
    let item: WorkQueue.Item
    /// The queue names the result above the line.
    var namesResult = true
    private var queue: WorkQueue { .shared }

    var body: some View {
        switch item.state {
        case .waiting:
            HStack(spacing: 8) {
                Badge(text: "Waiting", systemImage: "clock")
                Spacer()
                stop("Take out")
            }
        case .working(let done, let total):
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    ProgressTrack(share: total > 0 ? Double(done) / Double(total) : nil)
                    progress(done, total).font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).monospacedDigit()
                }
                stop("Stop")
            }
        case .finished(let result):
            HStack(spacing: 8) {
                Image(systemName: result.files.isEmpty ? "minus.circle" : "checkmark.circle.fill")
                    .foregroundStyle(result.files.isEmpty ? Theme.muted : Theme.good).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    if namesResult, let file = result.files.first {
                        Text(verbatim: file.lastPathComponent).fontWeight(.medium).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                    }
                    summary.foregroundStyle(Theme.secondaryText).monospacedDigit()
                }
                .font(.system(size: 12.5))
                Spacer(minLength: 8)
                if let file = result.files.first { ResultButtons(file: file) }
            }
        case .failed(let failure):
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Group {
                        Image(systemName: "exclamationmark.octagon").accessibilityHidden(true)
                        Text(failure.code.message)
                    }
                    .foregroundStyle(Theme.danger)
                    Spacer(minLength: 8)
                    if ![.needsPassword, .wrongPassword, .notAPDF, .damaged].contains(failure.code) {
                        Button("Try Again") { queue.retry(item.id) }.sideButton()
                    }
                }
                .font(.system(size: 12.5))
                if [.needsPassword, .wrongPassword].contains(failure.code) {
                    PasswordRow(isWrong: false) { queue.retry(item.id, password: $0) }
                }
            }
        }
    }

    private var summary: Text {
        let outcome = item.outcome ?? Text(verbatim: "")
        return item.place.map { outcome + Text(verbatim: ", ") + $0 } ?? outcome
    }

    private func progress(_ done: Int, _ total: Int) -> Text {
        guard total > 0 else { return Text("Preparing…") }
        let count = switch item.kind {
        case .compress: Text("\(done) of \(total) pictures")
        case .split: Text("\(done) of \(total) files")
        default: Text("\(done) of \(total) pages")
        }
        guard let seconds = item.secondsLeft else { return count }
        return count + Text(verbatim: ", ") + (seconds < 90 ? Text("about \(seconds) seconds left") : Text("about \((seconds + 30) / 60) minutes left"))
    }

    private func stop(_ words: LocalizedStringKey) -> some View {
        Button(words, systemImage: "xmark") { queue.remove(item.id) }
            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Theme.muted).help(words)
    }
}

/// A bar that fills, or a band that travels while there is nothing to count.
struct ProgressTrack: View {
    let share: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { frame in
            Capsule().fill(Theme.track)
            if let share {
                Capsule().fill(Theme.accent).frame(width: max(6, frame.size.width * min(1, share)))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: share)
            } else if reduceMotion {
                Capsule().fill(Theme.accent.opacity(0.4))
            } else {
                TimelineView(.animation(minimumInterval: 1 / 30)) { time in
                    let phase = time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
                    Capsule().fill(Theme.accent).frame(width: frame.size.width * 0.25).offset(x: frame.size.width * (phase * 1.25 - 0.25))
                }
            }
        }
        .frame(height: 6)
        .clipShape(Capsule())
        .accessibilityElement()
        .accessibilityLabel(Text("Progress"))
        .accessibilityValue(share.map { Text($0, format: .percent.precision(.fractionLength(0))) } ?? Text("Preparing…"))
    }
}

/// Looking at a result, and finding it.
struct ResultButtons: View {
    let file: URL
    @State private var shown: URL?

    var body: some View {
        HStack(spacing: 10) {
            if !file.hasDirectoryPath {
                Button("Look at it", systemImage: "eye") { shown = file }.help("Look at it")
            }
            Button("Show in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }.help("Show in Finder")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .foregroundStyle(Theme.accentText)
        .quickLookPreview($shown)
    }
}
