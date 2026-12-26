import CoreGraphics
import CoreText
import Foundation

/// Draws notes: in the result, and in the app before there is one.
public enum NotePainter {
    /// In the page's own measures. `image` is that of a picture.
    public static func draw(_ note: Note, image: CGImage? = nil, in context: CGContext) {
        let ink = FieldPainter.color(note.ink) ?? CGColor(gray: 0, alpha: 1)
        context.saveGState()
        defer { context.restoreGState() }
        context.setAlpha(note.opacity)
        context.setStrokeColor(ink)
        context.setFillColor(ink)
        context.setLineWidth(note.width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        switch note.kind {
        case .highlight(let quads):
            // As a felt pen does it: what is written there stays black.
            context.setBlendMode(.multiply)
            for quad in quads {
                context.addLines(between: [quad.a, quad.b, quad.c, quad.d])
                context.closePath()
            }
            context.fillPath()
        case .underline(let quads): quads.forEach { rule($0, at: 0.06, in: context) }
        case .strike(let quads): quads.forEach { rule($0, at: 0.42, in: context) }
        case .sticker: upright(note, in: context) { sticker($0, ink, context) }
        case .text(let font, let size):
            upright(note, in: context) { box in
                if let fill = note.fill.flatMap(FieldPainter.color) {
                    context.setFillColor(fill)
                    context.fill(box)
                }
                CTFrameDraw(CTFramesetterCreateFrame(setter(note.words, font, size, ink), CFRange(), CGPath(rect: box.insetBy(dx: inset, dy: inset).union(CGRect(x: inset, y: inset, width: 1, height: 1)), transform: nil), nil), context)
            }
        case .ink(let strokes):
            for stroke in strokes { context.addPath(path(through: stroke)) }
            context.strokePath()
        case .box, .oval:
            let frame = note.frame.insetBy(dx: note.width / 2, dy: note.width / 2)
            guard frame.width > 0, frame.height > 0 else { return }
            let path = note.kind == .box ? CGPath(rect: frame, transform: nil) : CGPath(ellipseIn: frame, transform: nil)
            if let fill = note.fill.flatMap(FieldPainter.color) {
                context.setFillColor(fill)
                context.addPath(path)
                context.fillPath()
            }
            context.addPath(path)
            context.strokePath()
        case .line(let from, let to, let isArrow): line(from, to, isArrow, note.width, context)
        case .stamp(let below): upright(note, in: context) { stamp(note.words, below, $0, ink, context) }
        case .picture: if let image { upright(note, in: context) { context.draw(image, in: $0) } }
        case .link, .other: break
        }
    }

    /// Works in a box at zero that is upright for the reader.
    private static func upright(_ note: Note, in context: CGContext, _ work: (CGRect) -> Void) {
        let size = note.turn % 180 == 0 ? note.frame.size : CGSize(width: note.frame.height, height: note.frame.width)
        context.concatenate(FieldPainter.turned(size, by: note.turn, into: note.frame))
        work(CGRect(origin: .zero, size: size))
    }

    private static func rule(_ quad: Note.Quad, at share: Double, in context: CGContext) {
        func point(_ low: CGPoint, _ high: CGPoint) -> CGPoint { CGPoint(x: low.x + (high.x - low.x) * share, y: low.y + (high.y - low.y) * share) }
        context.setLineCap(.butt)
        context.setLineWidth(max(0.7, hypot(quad.d.x - quad.a.x, quad.d.y - quad.a.y) * 0.07))
        context.strokeLineSegments(between: [point(quad.a, quad.d), point(quad.b, quad.c)])
    }

    /// Smooth, as the hand that drew it.
    static func path(through points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count == 1 { path.addLine(to: CGPoint(x: first.x + 0.01, y: first.y)) }
        for (index, point) in points.enumerated().dropFirst() {
            let next = index + 1 < points.count ? CGPoint(x: (point.x + points[index + 1].x) / 2, y: (point.y + points[index + 1].y) / 2) : point
            path.addQuadCurve(to: next, control: point)
        }
        return path
    }

    private static func line(_ from: CGPoint, _ to: CGPoint, _ isArrow: Bool, _ width: Double, _ context: CGContext) {
        let length = hypot(to.x - from.x, to.y - from.y)
        guard isArrow, length > 0.5 else { return context.strokeLineSegments(between: [from, to]) }
        let (x, y) = ((to.x - from.x) / length, (to.y - from.y) / length), head = min(length, width * 3 + 4), half = head * 0.42
        let foot = CGPoint(x: to.x - x * head, y: to.y - y * head)
        context.strokeLineSegments(between: [from, foot])
        context.addLines(between: [to, CGPoint(x: foot.x - y * half, y: foot.y + x * half), CGPoint(x: foot.x + y * half, y: foot.y - x * half)])
        context.closePath()
        context.fillPath()
    }

    // MARK: - Words

    static let inset = 3.0
    public static let stickerSize = CGSize(width: 20, height: 20)

    private static func setter(_ words: String, _ font: String, _ size: Double, _ ink: CGColor) -> CTFramesetter {
        CTFramesetterCreateWithAttributedString(NSAttributedString(string: words, attributes: [.init(kCTFontAttributeName as String): CTFontCreateWithName(Typeface(name: font, isBold: false, isItalic: false).name as CFString, size, nil), .init(kCTForegroundColorAttributeName as String): ink]))
    }

    /// How large a box the words need, not wider than this.
    public static func room(for words: String, font: String, size: Double, width: Double = .infinity) -> CGSize {
        let room = CTFramesetterSuggestFrameSizeWithConstraints(setter(words.isEmpty ? " " : words + (words.hasSuffix("\n") ? " " : ""), font, size, CGColor(gray: 0, alpha: 1)), CFRange(), nil, CGSize(width: width - 2 * inset, height: .infinity), nil)
        return CGSize(width: room.width.rounded(.up) + 2 * inset + 1, height: room.height.rounded(.up) + 2 * inset)
    }

    private static func sticker(_ box: CGRect, _ ink: CGColor, _ context: CGContext) {
        let page = box.insetBy(dx: 1, dy: 1), fold = page.width * 0.3, dark = CGColor(gray: 0.2, alpha: 0.75)
        context.setLineWidth(0.8)
        context.addLines(between: [CGPoint(x: page.minX, y: page.minY), CGPoint(x: page.maxX - fold, y: page.minY), CGPoint(x: page.maxX, y: page.minY + fold), CGPoint(x: page.maxX, y: page.maxY), CGPoint(x: page.minX, y: page.maxY)])
        context.closePath()
        context.setStrokeColor(dark)
        context.drawPath(using: .fillStroke)
        context.addLines(between: [CGPoint(x: page.maxX - fold, y: page.minY), CGPoint(x: page.maxX - fold, y: page.minY + fold), CGPoint(x: page.maxX, y: page.minY + fold)])
        for row in 1...3 { context.addLines(between: [CGPoint(x: page.minX + 3.5, y: page.maxY - Double(row) * 4), CGPoint(x: page.maxX - (row == 3 ? 7.5 : 3.5), y: page.maxY - Double(row) * 4)]) }
        context.strokePath()
    }

    private static func stampLine(_ text: String, _ size: Double, _ ink: CGColor) -> (line: CTLine, width: Double) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): CTFontCreateWithName("Arial-BoldMT" as CFString, size, nil), .init(kCTForegroundColorAttributeName as String): ink]))
        return (line, CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    /// The shape a stamp with these words has, width over height.
    public static func shape(ofStamp words: String, below: String) -> Double {
        let ink = CGColor(gray: 0, alpha: 1), widest = max(stampLine(words, 20, ink).width, below.isEmpty ? 0 : stampLine(below, 9, ink).width)
        return max(1.4, (widest + 24) / (below.isEmpty ? 36 : 47))
    }

    private static func stamp(_ words: String, _ below: String, _ box: CGRect, _ ink: CGColor, _ context: CGContext) {
        let high = below.isEmpty ? 36.0 : 47.0, scale = box.height / high, width = box.width / max(scale, 0.01)
        context.scaleBy(x: scale, y: scale)
        context.setLineWidth(2.4)
        context.addPath(CGPath(roundedRect: CGRect(x: 1.5, y: 1.5, width: max(4, width - 3), height: high - 3), cornerWidth: 6, cornerHeight: 6, transform: nil))
        context.strokePath()
        context.setLineWidth(0.7)
        context.addPath(CGPath(roundedRect: CGRect(x: 4.5, y: 4.5, width: max(1, width - 9), height: high - 9), cornerWidth: 3.5, cornerHeight: 3.5, transform: nil))
        context.strokePath()
        for (text, size, y) in [(words, 20.0, below.isEmpty ? 11.0 : 20.0), (below, 9.0, 9.0)] where !text.isEmpty {
            let natural = stampLine(text, size, ink).width, (line, own) = stampLine(text, size * min(1, (width - 16) / max(1, natural)), ink)
            context.textPosition = CGPoint(x: (width - own) / 2, y: y)
            CTLineDraw(line, context)
        }
    }
}
