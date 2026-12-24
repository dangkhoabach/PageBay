import SwiftUI

/// Grey blocks shaped like the content on its way: a document, the
/// figures of a card. For content being read; an operation the
/// user started and waits for (scan, test, save) keeps its spinner.
///
/// The blocks come in after a short wait, so a read that finishes quickly
/// never flashes them, and one fading band crosses the whole group, unless
/// Reduce Motion is on.
struct SkeletonBlock: View {
    /// nil fills the width offered.
    var width: CGFloat?
    var height: CGFloat = 10

    var body: some View {
        RoundedRectangle(cornerRadius: min(4, height / 2))
            .fill(.quaternary)
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    }
}

extension View {
    /// Marks a group of `SkeletonBlock`s as loading content.
    func skeleton() -> some View {
        modifier(SkeletonGroup())
    }
}

private struct SkeletonGroup: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    /// Long enough for a quick read to finish first.
    static let delay = Duration.milliseconds(150)
    /// Seconds the band takes to cross.
    static let sweep = 1.4

    func body(content: Content) -> some View {
        content
            // A band where the blocks fade towards what is behind them crosses
            // the group. It shows on a light and on a dark background alike; a
            // white highlight over the blocks was lost on a light one.
            .mask {
                if reduceMotion {
                    Rectangle()
                } else {
                    // By the clock, not an animation: a change of width or a
                    // row of a list can't stop it, and every group on a page
                    // moves together. Thirty steps a second are enough.
                    TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                        let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.sweep) / Self.sweep
                        GeometryReader { proxy in
                            let width = proxy.size.width
                            LinearGradient(stops: [
                                .init(color: .black, location: 0),
                                .init(color: .black, location: 0.4),
                                .init(color: .black.opacity(0.45), location: 0.5),
                                .init(color: .black, location: 0.6),
                                .init(color: .black, location: 1),
                            ], startPoint: .leading, endPoint: .trailing)
                                .frame(width: width * 2.5)
                                .offset(x: (phase - 1) * width * 1.5)
                        }
                    }
                }
            }
            .opacity(shown ? 1 : 0)
            .task {
                try? await Task.sleep(for: Self.delay)
                withAnimation(.easeIn(duration: 0.2)) { shown = true }
            }
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Loading"))
    }
}
