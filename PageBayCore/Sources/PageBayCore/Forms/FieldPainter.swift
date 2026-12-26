import CoreGraphics
import CoreText
import Foundation

/// Draws what is in a box of a form: in the result, and in the app before
/// there is one.
public enum FieldPainter {
    /// With the lower left corner of the box at zero, upright as one reads it.
    /// `isWhole` also draws its own background and edge.
    public static func draw(_ field: FormField, _ place: FormField.Place, _ values: [String], isWhole: Bool = true, in context: CGContext) {
        let look = place.look, box = CGRect(origin: .zero, size: look.size)
        context.saveGState()
        defer { context.restoreGState() }
        if isWhole { drawBox(look, box, context) }
        let ink = color(look.ink) ?? CGColor(gray: 0, alpha: 1)
        switch field.kind {
        case .check, .radio:
            guard let value = place.value, values.contains(value) else { return }
            drawTick(look, box, isRound: field.kind == .radio && look.isRound, ink, context)
        case .text(let isMultiline, let isPassword, let cells):
            let text = isPassword ? String(repeating: "•", count: values.first?.count ?? 0) : field.text(for: values)
            if let cells { drawCells(text, cells, look, box, ink, context) } else { drawText(text, isMultiline: isMultiline, look, box, ink, context) }
        case .choice: drawText(field.text(for: values), isMultiline: false, look, box, ink, context)
        case .list: drawList(field, values, look, box, ink, context)
        }
    }

    /// From the box as one reads it to where it lies on the upright page that
    /// is `size` large.
    public static func transform(_ place: FormField.Place, on size: CGSize) -> CGAffineTransform {
        let frame = CGRect(x: place.box.minX * size.width, y: place.box.minY * size.height, width: place.box.width * size.width, height: place.box.height * size.height)
        return turned(place.look.size, by: place.turn, into: frame)
    }

    /// How text is written in a box, for the app to show the same while it is
    /// being typed.
    public static func lettering(_ place: FormField.Place, isMultiline: Bool) -> (font: String, size: Double, color: CGColor, alignment: Int) {
        let look = place.look
        return (fontName(for: look.font), look.fontSize > 0 ? look.fontSize : isMultiline ? 12 : min(14, look.size.height * 0.68), color(look.ink) ?? CGColor(gray: 0, alpha: 1), look.alignment)
    }

    static func turned(_ size: CGSize, by turn: Int, into frame: CGRect) -> CGAffineTransform {
        let around = switch turn {
        case 90: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: size.height, ty: 0)
        case 180: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: size.width, ty: size.height)
        case 270: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: size.width)
        default: CGAffineTransform.identity
        }
        let seen = CGRect(origin: .zero, size: size).applying(around)
        return around.concatenating(CGAffineTransform(a: frame.width / max(seen.width, 0.01), b: 0, c: 0, d: frame.height / max(seen.height, 0.01), tx: frame.minX, ty: frame.minY))
    }

    static func color(_ numbers: [Double]) -> CGColor? {
        switch numbers.count {
        case 1: CGColor(gray: numbers[0], alpha: 1)
        case 3: CGColor(srgbRed: numbers[0], green: numbers[1], blue: numbers[2], alpha: 1)
        case 4: CGColor(genericCMYKCyan: numbers[0], magenta: numbers[1], yellow: numbers[2], black: numbers[3], alpha: 1)
        default: nil
        }
    }

    private static func drawBox(_ look: FieldLook, _ box: CGRect, _ context: CGContext) {
        func shape(_ inset: Double) -> CGPath {
            let box = box.insetBy(dx: inset, dy: inset)
            if !look.isRound { return CGPath(rect: box, transform: nil) }
            let side = max(0, min(box.width, box.height))
            return CGPath(ellipseIn: CGRect(x: box.midX - side / 2, y: box.midY - side / 2, width: side, height: side), transform: nil)
        }
        if let fill = color(look.fill) {
            context.setFillColor(fill)
            context.addPath(shape(0))
            context.fillPath()
        }
        if let edge = color(look.edge), look.edgeWidth > 0 {
            context.setStrokeColor(edge)
            context.setLineWidth(look.edgeWidth)
            context.addPath(shape(look.edgeWidth / 2))
            context.strokePath()
        }
    }

    private static func drawTick(_ look: FieldLook, _ box: CGRect, isRound: Bool, _ ink: CGColor, _ context: CGContext) {
        let side = min(box.width, box.height)
        if isRound {
            context.setFillColor(ink)
            context.fillEllipse(in: CGRect(x: box.midX - side * 0.25, y: box.midY - side * 0.25, width: side * 0.5, height: side * 0.5))
            return
        }
        context.setStrokeColor(ink)
        context.setLineWidth(side * 0.12)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.move(to: CGPoint(x: box.midX - side * 0.27, y: box.midY + side * 0.01))
        context.addLine(to: CGPoint(x: box.midX - side * 0.07, y: box.midY - side * 0.22))
        context.addLine(to: CGPoint(x: box.midX + side * 0.29, y: box.midY + side * 0.25))
        context.strokePath()
    }

    // MARK: - Text

    /// A font of this Mac that knows every letter, for one a form names.
    static func fontName(for name: String) -> String {
        let plain = name.lowercased(), isBold = plain.contains("bold") || plain.hasSuffix("bo"), isItalic = plain.contains("italic") || plain.contains("oblique")
        let suffix = (isBold ? 1 : 0) + (isItalic ? 2 : 0)
        if plain.contains("cour") { return ["CourierNewPSMT", "CourierNewPS-BoldMT", "CourierNewPS-ItalicMT", "CourierNewPS-BoldItalicMT"][suffix] }
        if plain.contains("tim") || plain.contains("roman") || plain.contains("serif") && !plain.contains("sans") {
            return ["TimesNewRomanPSMT", "TimesNewRomanPS-BoldMT", "TimesNewRomanPS-ItalicMT", "TimesNewRomanPS-BoldItalicMT"][suffix]
        }
        return ["ArialMT", "Arial-BoldMT", "Arial-ItalicMT", "Arial-BoldItalicMT"][suffix]
    }

    private static func line(_ text: String, _ look: FieldLook, _ size: Double, _ ink: CGColor) -> (line: CTLine, width: Double) {
        let font = CTFontCreateWithName(fontName(for: look.font) as CFString, size, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): ink]))
        return (line, CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    /// Text that does not fit is written smaller: on paper nobody can scroll.
    private static func drawText(_ text: String, isMultiline: Bool, _ look: FieldLook, _ box: CGRect, _ ink: CGColor, _ context: CGContext) {
        guard !text.isEmpty else { return }
        let inset = max(2, look.edgeWidth * 2), room = box.insetBy(dx: inset, dy: isMultiline ? inset : 0)
        guard room.width > 1, room.height > 1 else { return }
        func place(_ line: CTLine, _ width: Double, _ y: Double) {
            let x = look.alignment == 1 ? room.midX - width / 2 : look.alignment == 2 ? room.maxX - width : room.minX
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, context)
        }
        context.clip(to: box)
        guard isMultiline else {
            let text = text.replacingOccurrences(of: "\n", with: " ")
            var size = look.fontSize > 0 ? look.fontSize : min(14, box.height * 0.68)
            let natural = line(text, look, size, ink).width
            if natural > room.width { size = max(3, size * room.width / natural) }
            let (line, width) = line(text, look, size, ink), font = CTFontCreateWithName(fontName(for: look.font) as CFString, size, nil)
            return place(line, width, box.midY - (CTFontGetAscent(font) - CTFontGetDescent(font)) / 2)
        }
        var size = look.fontSize > 0 ? look.fontSize : 12.0
        while true {
            let font = CTFontCreateWithName(fontName(for: look.font) as CFString, size, nil), height = (CTFontGetAscent(font) + CTFontGetDescent(font)) * 1.03
            let whole = NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): ink])
            let setter = CTTypesetterCreateWithAttributedString(whole)
            var lines: [CTLine] = [], start = 0
            while start < whole.length {
                let count = max(1, CTTypesetterSuggestLineBreak(setter, start, room.width))
                lines.append(CTTypesetterCreateLine(setter, CFRange(location: start, length: count)))
                start += count
            }
            if Double(lines.count) * height > room.height, size > 4 {
                size -= 0.5
                continue
            }
            for (index, line) in lines.enumerated() {
                place(line, CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line), room.maxY - CTFontGetAscent(font) - Double(index) * height)
            }
            return
        }
    }

    private static func drawCells(_ text: String, _ cells: Int, _ look: FieldLook, _ box: CGRect, _ ink: CGColor, _ context: CGContext) {
        let width = box.width / Double(cells), size = min(look.fontSize > 0 ? look.fontSize : .infinity, box.height * 0.72, width * 1.15)
        let font = CTFontCreateWithName(fontName(for: look.font) as CFString, size, nil), letters = Array(text.prefix(cells))
        let first = look.alignment == 2 ? cells - letters.count : look.alignment == 1 ? (cells - letters.count) / 2 : 0
        for (index, letter) in letters.enumerated() {
            let (line, own) = line(String(letter), look, size, ink)
            context.textPosition = CGPoint(x: (Double(index + first) + 0.5) * width - own / 2, y: box.midY - (CTFontGetAscent(font) - CTFontGetDescent(font)) / 2)
            CTLineDraw(line, context)
        }
        // Lines between the cells, as the form's own look has them.
        guard let edge = color(look.edge), look.edgeWidth > 0 else { return }
        context.setStrokeColor(edge)
        context.setLineWidth(look.edgeWidth)
        for cell in 1..<max(1, cells) {
            context.move(to: CGPoint(x: Double(cell) * width, y: 0))
            context.addLine(to: CGPoint(x: Double(cell) * width, y: box.height))
        }
        context.strokePath()
    }

    private static func drawList(_ field: FormField, _ values: [String], _ look: FieldLook, _ box: CGRect, _ ink: CGColor, _ context: CGContext) {
        let size = look.fontSize > 0 ? look.fontSize : 11, height = size * 1.2, rows = max(1, Int(box.height / height))
        // From the chosen one on, should it be further down than there is room.
        let chosen = field.options.firstIndex { values.contains($0.value) } ?? 0, first = chosen < rows ? 0 : min(chosen, field.options.count - rows)
        context.clip(to: box)
        for (row, option) in field.options.dropFirst(max(0, first)).prefix(rows).enumerated() {
            let y = box.maxY - Double(row + 1) * height
            if values.contains(option.value) {
                context.setFillColor(CGColor(srgbRed: 0.6, green: 0.75, blue: 0.86, alpha: 1))
                context.fill(CGRect(x: 0, y: y, width: box.width, height: height))
            }
            context.textPosition = CGPoint(x: 3, y: y + size * 0.28)
            CTLineDraw(line(option.title, look, size, ink).line, context)
        }
    }
}
