import PageBayCore
import SwiftUI

/// What each page of a file weighs now, and what would be left of it.
enum PageWeights {
    /// Bytes per page. What is not pictures belongs to no page in particular
    /// and is shared out evenly.
    static func now(_ facts: Inspection, size: Int) -> [Double] { spread(facts.pages.map(\.pictures), size) }
    static func after(_ estimate: SizeEstimate) -> [Double] { spread(estimate.pictures, estimate.bytes) }

    private static func spread(_ pictures: [Int], _ size: Int) -> [Double] {
        let rest = Double(max(0, size - pictures.reduce(0, +))) / Double(max(1, pictures.count))
        return pictures.map { Double($0) + rest }
    }

    /// Neighbouring pages share a bar when there are more than `limit`.
    static func grouped(_ values: [Double], to limit: Int) -> [Double] {
        guard values.count > limit, limit > 0 else { return values }
        return (0..<limit).map { slot in
            let part = values[slot * values.count / limit..<(slot + 1) * values.count / limit]
            return part.reduce(0, +) / Double(part.count)
        }
    }
}

/// One small sheet for every page of a document, as tall as the page is
/// heavy. The outline is what it weighs now, the solid part what stays.
struct WeightStrip: View {
    let now: [Double]
    let after: [Double]?
    var height = 54.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { frame in
            let limit = Int((frame.size.width + 2) / 5)
            let now = PageWeights.grouped(now, to: limit), after = after.map { PageWeights.grouped($0, to: limit) }
            let top = max(now.max() ?? 1, 1)
            let bars = Bars(heights: now.map { $0 / top }, count: now.count)
            bars.fill(Theme.selection)
            Bars(heights: after?.map { $0 / top } ?? now.map { _ in 0 }, count: now.count).fill(Theme.accent)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.35), value: after)
            bars.stroke(Theme.outline.opacity(0.75), lineWidth: 1)
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel(Text("What each page weighs, now and afterwards"))
    }
}

/// Sheets standing next to each other. Their heights move from one level of
/// compression to the next.
private struct Bars: Shape {
    var heights: Heights
    let count: Int

    init(heights: [Double], count: Int) {
        self.heights = Heights(values: heights)
        self.count = count
    }

    var animatableData: Heights {
        get { heights }
        set { heights = newValue }
    }

    func path(in area: CGRect) -> Path {
        let gap = count > 50 ? 2.0 : 3.0, width = min(16, (area.width + gap) / Double(max(count, 1)) - gap)
        return Path { path in
            for (index, share) in heights.values.enumerated() where share > 0 {
                let height = max(3, area.height * min(1, share))
                path.addRoundedRect(in: CGRect(x: Double(index) * (width + gap), y: area.height - height, width: width, height: height),
                                    cornerSize: CGSize(width: min(2.5, width / 3), height: min(2.5, height / 3)))
            }
        }
    }

    struct Heights: VectorArithmetic {
        var values: [Double]
        static var zero: Heights { Heights(values: []) }
        static func + (a: Heights, b: Heights) -> Heights { combine(a, b, +) }
        static func - (a: Heights, b: Heights) -> Heights { combine(a, b, -) }
        mutating func scale(by factor: Double) { values = values.map { $0 * factor } }
        var magnitudeSquared: Double { values.reduce(0) { $0 + $1 * $1 } }

        private static func combine(_ a: Heights, _ b: Heights, _ join: (Double, Double) -> Double) -> Heights {
            Heights(values: (0..<max(a.values.count, b.values.count)).map { join($0 < a.values.count ? a.values[$0] : 0, $0 < b.values.count ? b.values[$0] : 0) })
        }
    }
}

/// The same sheets for reading: one with lines has text, an empty one is
/// still a picture, a solid one was read just now.
struct TextStrip: View {
    enum Sheet { case hadText, read, reading, picture }

    let sheets: [Sheet]
    @State private var width = 600.0

    /// Smaller sheets for long documents, so that a page still shows several.
    private var tile: CGSize { sheets.count > 400 ? CGSize(width: 8, height: 11) : sheets.count > 120 ? CGSize(width: 14, height: 20) : CGSize(width: 21, height: 29) }
    private var gap: Double { sheets.count > 400 ? 2 : 4 }

    var body: some View {
        let perRow = max(1, Int((width + gap) / (tile.width + gap))), rows = (sheets.count + perRow - 1) / perRow
        Canvas { canvas, _ in
            for (index, sheet) in sheets.enumerated() {
                let origin = CGPoint(x: Double(index % perRow) * (tile.width + gap), y: Double(index / perRow) * (tile.height + gap))
                Self.draw(sheet, in: CGRect(origin: origin, size: tile), on: canvas)
            }
        }
        .frame(height: max(0, Double(rows) * (tile.height + gap) - gap))
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
        .accessibilityElement()
        .accessibilityLabel(Text("\(sheets.count { $0 != .picture && $0 != .reading }) of \(sheets.count) pages have text"))
    }

    static func draw(_ sheet: Sheet, in area: CGRect, on canvas: GraphicsContext) {
        let paper = Path(roundedRect: area.insetBy(dx: 0.75, dy: 0.75), cornerRadius: min(3, area.width / 5))
        func lines(_ count: Int, _ color: Color) {
            guard area.width > 12 else { return }
            let inset = area.width * 0.22, step = area.height * 0.2
            for line in 0..<count {
                let width = (area.width - 2 * inset) * [1, 0.72, 0.88][line]
                canvas.fill(Path(CGRect(x: area.minX + inset, y: area.midY + Double(line - 1) * step - 0.75, width: width, height: 1.5)), with: .color(color))
            }
        }
        switch sheet {
        case .hadText:
            canvas.fill(paper, with: .color(Theme.well))
            canvas.stroke(paper, with: .color(Theme.strongLine), lineWidth: 1)
            lines(3, Theme.muted)
        case .read:
            canvas.fill(paper, with: .color(Theme.accent))
            lines(3, Theme.onAccent.opacity(0.75))
        case .reading:
            canvas.fill(paper, with: .color(Theme.selection))
            canvas.stroke(paper, with: .color(Theme.accentText), lineWidth: 1.5)
            lines(1, Theme.accentText)
        case .picture:
            canvas.stroke(paper, with: .color(Theme.outline), style: StrokeStyle(lineWidth: 1.2, dash: [3, 2.2]))
        }
    }
}

/// What the sheets of a `TextStrip` mean.
struct TextStripLegend: View {
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 18) { entries }
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                GridRow { entry(.hadText, "Had text, left alone"); entry(.read, "Read just now") }
                GridRow { entry(.reading, "Being read"); entry(.picture, "Still only a picture") }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    @ViewBuilder private var entries: some View {
        entry(.hadText, "Had text, left alone")
        entry(.read, "Read just now")
        entry(.reading, "Being read")
        entry(.picture, "Still only a picture")
    }

    private func entry(_ sheet: TextStrip.Sheet, _ words: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            Canvas { canvas, size in TextStrip.draw(sheet, in: CGRect(origin: .zero, size: size), on: canvas) }.frame(width: 16, height: 22)
            Text(words).font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).fixedSize()
        }
        .accessibilityElement(children: .combine)
    }
}
