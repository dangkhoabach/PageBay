import CoreGraphics
import CoreText
import Foundation

/// Sets the lines of a changed paragraph. A line in which nothing changed
/// keeps every letter where it was.
final class Typesetter {
    /// How a font of the page is used to look bold, italic or narrow.
    struct Look: Hashable {
        var font: Int
        var outline = 0.0
        var slant = 0.0
        var stretch = 1.0
    }

    /// A letter with its place along and across the text's direction.
    struct Placed {
        enum Shape {
            /// As it was, with the bytes it had.
            case glyphs([Int])
            /// With a font of the page.
            case code(Int, Look)
            /// With a font of this Mac.
            case mac(String)
        }

        var text: String
        var shape: Shape
        var style: TextStyle
        var x: Double
        /// Of the line. The letter may stand higher by its `rise`.
        var base: Double
        var width: Double
    }

    struct Result {
        var letters: [Placed] = []
        /// Lines of the paragraph as it was that are drawn anew or gone.
        var replaced: Range<Int>
        var left: Double
        var right: Double
        var top: Double
        var bottom: Double
        var stoodIn: [String: String] = [:]
    }

    private struct Letter {
        var text: String
        var style: TextStyle
        /// What it was before, if it is still the same.
        var old: Int?
        var shape: Placed.Shape
        var width: Double
    }

    let layout: PageLayout
    private var shapes: [String: [TextStyle: (Placed.Shape, Double)]] = [:]
    private var faces: [TextStyle: Typeface] = [:]
    /// Ways the page uses its fonts, the most common first.
    private lazy var looks: [Look] = {
        var counts: [Look: Int] = [:]
        for glyph in layout.page.glyphs where !glyph.isHidden && canReuse(glyph.font) {
            counts[Look(font: glyph.font, outline: (glyph.outline / glyph.size * 100).rounded() / 100, slant: (glyph.slant * 20).rounded() / 20, stretch: (glyph.stretch * 50).rounded() / 50), default: 0] += 1
        }
        return counts.sorted { ($0.value, $1.key.font) > ($1.value, $0.key.font) }.map(\.key)
    }()

    init(_ layout: PageLayout) { self.layout = layout }

    /// The new text of a paragraph that was there. `shift` moves all of it.
    func set(_ runs: [TextRun], alignment: PageLayout.Alignment, in paragraph: PageLayout.Paragraph, shift: CGVector) -> Result {
        let old = layout.letters(of: paragraph), all = 0..<paragraph.lines.count, page = layout.page, isScan = paragraph.lines[0].isHidden
        let new = Self.signs(of: runs), turn = CGAffineTransform(rotationAngle: -paragraph.angle * .pi / 180)
        var result = Result(replaced: all, left: paragraph.right, right: paragraph.left, top: paragraph.top + shift.dy, bottom: paragraph.bottom + shift.dy)
        guard new.contains(where: { $0.text != " " && $0.text != "\n" }) else {
            result.bottom = result.top
            return result
        }

        // What is the same at the start and at the end. One old letter may be
        // two signs, such as "fi".
        var oldSigns: [(text: String, style: TextStyle, letter: Int, part: Int)] = []
        for (index, letter) in old.enumerated() { for (part, sign) in letter.text.enumerated() { oldSigns.append((String(sign), letter.style, index, part)) } }
        func isSame(_ a: Int, _ b: Int) -> Bool {
            oldSigns[a].text == new[b].text && (oldSigns[a].style == new[b].style || new[b].text == " " && oldSigns[a].style.isUnderlined == new[b].style.isUnderlined)
        }
        var head = 0, tail = 0
        while head < min(oldSigns.count, new.count), isSame(head, head) { head += 1 }
        let isSameText = head == oldSigns.count && head == new.count && alignment == paragraph.alignment
        if isSameText, shift == .zero {
            result.replaced = 0..<0
            return result
        }
        while tail < min(oldSigns.count, new.count) - head, isSame(oldSigns.count - 1 - tail, new.count - 1 - tail) { tail += 1 }
        // Not through the middle of an old letter.
        while head > 0, head < oldSigns.count, oldSigns[head].part > 0 { head -= 1 }
        while tail > 0, oldSigns[oldSigns.count - tail].part > 0 { tail -= 1 }

        func place(_ letter: Int) -> (x: Double, end: Double, y: Double)? {
            guard let glyph = old[letter].glyphs.first else { return nil }
            let origin = page.glyphs[glyph].origin.applying(turn)
            return (x: Double(origin.x), end: Double(page.glyphs[glyph].end.applying(turn).x), y: Double(origin.y))
        }
        func put(_ line: Int, higher drop: Double, right: Double = 0) {
            for (index, letter) in old.enumerated() where letter.line == line {
                guard let (x, end, y) = place(index) else { continue }
                let shape: Placed.Shape = reused(letter.glyphs, isScan) ?? self.shape(letter.text, letter.style).0
                result.letters.append(Placed(text: letter.text, shape: shape, style: letter.style, x: x + right, base: (isScan ? paragraph.lines[line].base : y - letter.style.rise) + drop, width: end - x))
                (result.left, result.right) = (min(result.left, x + right), max(result.right, end + right))
            }
        }
        if isSameText {
            for line in all { put(line, higher: shift.dy, right: shift.dx) }
            return result
        }

        var letters = new.indices.compactMap { index -> Letter? in
            let sign = new[index]
            let source: Int? = index < head ? index : index >= new.count - tail ? index - new.count + oldSigns.count : nil
            let letter = source.map { oldSigns[$0].letter }
            if let source, let letter {
                guard oldSigns[source].part == 0 else { return nil }
                if let shape = reused(old[letter].glyphs, isScan) { return Letter(text: old[letter].text, style: old[letter].style, old: letter, shape: shape, width: distance(page.glyphs[old[letter].glyphs[0]])) }
                let (shape, width) = shape(old[letter].text, old[letter].style)
                return Letter(text: old[letter].text, style: old[letter].style, old: letter, shape: shape, width: width)
            }
            let (shape, width) = shape(sign.text, sign.style)
            return Letter(text: sign.text, style: sign.style, old: nil, shape: shape, width: width)
        }
        // A letter the page's font lacks comes from this Mac. When that font
        // is not the very same, the whole paragraph takes it: two kinds of
        // letters in one word would show.
        var changed: Set<String> = []
        if !isScan { for letter in letters { if case .mac(let name) = letter.shape, !name.isEmpty, letter.text != " ", !face(letter.style).isSame { changed.insert(letter.style.font) } } }
        for index in letters.indices where changed.contains(letters[index].style.font) {
            let face = face(letters[index].style)
            result.stoodIn[letters[index].style.font] = face.family
            (letters[index].shape, letters[index].width) = (.mac(face.name), Self.width(of: letters[index].text, face.name, letters[index].style.size))
        }
        // When it is, the word does, to stay in one piece for a search.
        var word = 0
        while !isScan, word < letters.count {
            let end = letters[word...].firstIndex { $0.text == " " || $0.text == "\n" } ?? letters.count
            if letters[word..<end].contains(where: { if case .mac = $0.shape { true } else { false } }) {
                for index in word..<end {
                    let name = face(letters[index].style).name
                    (letters[index].shape, letters[index].width) = (.mac(name), Self.width(of: letters[index].text, name, letters[index].style.size))
                }
            }
            word = end + 1
        }
        func isMac(_ letter: Letter) -> Bool { if case .mac = letter.shape { true } else { false } }
        // Between two letters that were neighbours it stays as it was, with
        // what the file did to bring them closer.
        for index in letters.indices.dropLast() {
            guard !isScan, !isMac(letters[index]), let one = letters[index].old, letters[index + 1].old == one + 1, old[one].line == old[one + 1].line, !changed.contains(letters[index].style.font), letters[index + 1].text != " " || alignment != .justified,
                  letters[index].text != " " || alignment == paragraph.alignment && alignment != .justified, let here = place(one), let next = place(one + 1), next.x > here.x else { continue }
            letters[index].width = next.x - here.x
        }

        // From which line on it has to be set anew.
        let isWhole = shift != .zero || alignment != paragraph.alignment || !changed.isEmpty
        var first = 0
        if !isWhole, head > 0 {
            first = old[oldSigns[min(head, oldSigns.count - 1)].letter].line
            // A shorter word may fit on the line above now.
            let start = oldSigns.firstIndex { old[$0.letter].line == first } ?? 0
            if first > 0, !oldSigns[start..<max(start, min(head, oldSigns.count))].contains(where: { $0.text == " " }) { first -= 1 }
        }
        // The line that begins with a letter.
        var lineOf: [Int: Int] = [:]
        for (index, letter) in old.enumerated() where index == 0 || old[index - 1].line != letter.line { lineOf[index] = letter.line }
        let begins = old.firstIndex { $0.line == first } ?? 0
        // What was put before the very first letter belongs to it as well.
        let from = isWhole || first == 0 ? 0 : letters.firstIndex { $0.old == begins } ?? 0
        result.replaced = first..<paragraph.lines.count

        // The spacing a changed size asks for.
        let biggest = letters.map(\.style.size).max()!, scale = max(1, biggest / old.map(\.style.size).max()!)
        let leading = paragraph.leading * scale
        // A line of its own may grow to where the room ends; around a middle
        // or towards a side it needs no more.
        var number = first, place = from, base = paragraph.lines[first].base - (first == 0 ? (scale - 1) * paragraph.lines[0].size * 0.78 : 0)
        let texts = letters.map(\.text), widths = letters.map(\.width)
        while place < letters.count {
            // Back at the start of a line that was there: the rest follows as
            // it was, higher or lower.
            if !isWhole, scale == 1, place > from, let start = letters[place].old, old.count - start == letters.count - place, let line = lineOf[start] {
                let drop = base - paragraph.lines[line].base
                if abs(drop) < 0.01 { result.replaced = first..<line } else { for line in line..<paragraph.lines.count { put(line, higher: drop) } }
                result.bottom = paragraph.bottom + drop
                return result
            }
            let left = paragraph.left + (number == 0 && (alignment == .left || alignment == .justified) ? paragraph.indent : 0)
            let (end, next) = Self.lineEnd(place, texts, widths, room: paragraph.right - left + 0.75)
            var row = Array(letters[place..<end])
            while row.last?.text == " " { row.removeLast() }
            let natural = row.reduce(0) { $0 + $1.width }, isLast = next == letters.count || letters[next - 1].text == "\n"
            let (start, wider) = Self.spread(alignment, isLast: isLast, natural: natural, gaps: row.count { $0.text == " " }, from: left, to: paragraph.right)
            var x = start + shift.dx
            result.left = min(result.left, x)
            for letter in row {
                let width = letter.width + (letter.text == " " ? wider : 0)
                result.letters.append(Placed(text: letter.text, shape: letter.shape, style: letter.style, x: x, base: base + shift.dy, width: width))
                x += width
            }
            result.right = max(result.right, x)
            result.bottom = base - (row.map(\.style.size).max() ?? biggest) * 0.24 + shift.dy
            place = next
            number += 1
            // Where the page had that line, as long as it had one.
            base = scale == 1 && number < paragraph.lines.count ? paragraph.lines[number].base : base - leading
        }
        return result
    }

    /// Text where there was none, from its upper left corner down.
    static func set(_ runs: [TextRun], alignment: PageLayout.Alignment, at corner: CGPoint, width: Double) -> Result {
        var names: [TextStyle: String] = [:]
        let letters = signs(of: runs).map { sign -> Letter in
            let name = names[sign.style] ?? sign.style.face.name
            names[sign.style] = name
            return Letter(text: sign.text, style: sign.style, shape: .mac(name), width: sign.text == "\n" ? 0 : Self.width(of: sign.text, name, sign.style.size))
        }
        var result = Result(replaced: 0..<0, left: corner.x + width, right: corner.x, top: corner.y, bottom: corner.y), place = 0
        let texts = letters.map(\.text), widths = letters.map(\.width)
        while place < letters.count {
            let (end, next) = lineEnd(place, texts, widths, room: width + 0.5)
            var row = Array(letters[place..<end])
            let size = (row.isEmpty ? [letters[place]] : row).map(\.style.size).max()!
            while row.last?.text == " " { row.removeLast() }
            let natural = row.reduce(0) { $0 + $1.width }
            var (x, wider) = spread(alignment, isLast: next == letters.count || letters[next - 1].text == "\n", natural: natural, gaps: row.count { $0.text == " " }, from: corner.x, to: corner.x + width)
            result.left = min(result.left, x)
            for letter in row {
                let width = letter.width + (letter.text == " " ? wider : 0)
                result.letters.append(Placed(text: letter.text, shape: letter.shape, style: letter.style, x: x, base: result.bottom - size * 0.9, width: width))
                x += width
            }
            result.right = max(result.right, x)
            result.bottom -= size * lineHeight
            place = next
        }
        return result
    }

    static let lineHeight = 1.2

    // MARK: - Lines

    /// Where a line ends and the next one begins.
    private static func lineEnd(_ place: Int, _ texts: [String], _ widths: [Double], room: Double) -> (end: Int, next: Int) {
        var end = place, width = 0.0, lastBreak: Int?
        while end < texts.count, texts[end] != "\n" {
            if texts[end] != " ", width + widths[end] > room, end > place { return (lastBreak ?? end, lastBreak ?? end) }
            width += widths[end]
            end += 1
            if end < texts.count, breaks(after: texts[end - 1], before: texts[end]) { lastBreak = end }
        }
        return (end, min(texts.count, end + 1))
    }

    private static func breaks(after: String, before: String) -> Bool {
        if before == " " || before == "\n" { return false }
        if [" ", "-", "–", "—"].contains(after) { return true }
        func isIdeograph(_ text: String) -> Bool { text.unicodeScalars.first?.properties.isIdeographic == true }
        return isIdeograph(after) || isIdeograph(before)
    }

    private static func spread(_ alignment: PageLayout.Alignment, isLast: Bool, natural: Double, gaps: Int, from left: Double, to right: Double) -> (x: Double, wider: Double) {
        switch alignment {
        case .left: (left, 0)
        case .center: ((left + right - natural) / 2, 0)
        case .right: (right - natural, 0)
        case .justified: (left, isLast || gaps == 0 ? 0 : (right - left - natural) / Double(gaps))
        }
    }

    // MARK: - Letters

    static func signs(of runs: [TextRun]) -> [(text: String, style: TextStyle)] {
        runs.flatMap { run in
            run.text.precomposedStringWithCanonicalMapping.map { sign in
                (sign.isNewline ? "\n" : sign.isWhitespace && sign != "\u{A0}" ? " " : String(sign), run.style)
            }
        }
    }

    private func canReuse(_ font: Int) -> Bool { !layout.page.fontNames[font].name.isEmpty }

    private func reused(_ glyphs: [Int], _ isScan: Bool) -> Placed.Shape? {
        guard !isScan, let first = glyphs.first, canReuse(layout.page.glyphs[first].font) else { return nil }
        return .glyphs(glyphs)
    }

    /// As wide as the font has it, with what the page puts between letters,
    /// but not what it puts between words to fill a line.
    private func distance(_ glyph: Glyph) -> Double {
        let own = hypot(glyph.end.x - glyph.origin.x, glyph.end.y - glyph.origin.y), unit = glyph.size * glyph.stretch / 1000
        return glyph.text == " " || glyph.text == "\u{A0}" ? own : max(own, glyph.step * unit)
    }

    private func face(_ style: TextStyle) -> Typeface {
        if let known = faces[style] { return known }
        faces[style] = style.face
        return faces[style]!
    }

    private func shape(_ text: String, _ style: TextStyle) -> (Placed.Shape, Double) {
        if text == "\n" { return (.mac(""), 0) }
        if let known = shapes[text]?[style] { return known }
        func find() -> (Placed.Shape, Double) {
            let face = face(style)
            for look in looks {
                let font = layout.page.fonts[look.font]
                guard (font.isBold || look.outline > 0) == style.isBold, (font.isItalic || look.slant > 0.1) == style.isItalic,
                      font.name == style.font || self.face(TextStyle(font: font.name, isBold: style.isBold, isItalic: style.isItalic)).family == face.family,
                      let code = font.code(for: text) else { continue }
                return (.code(code, look), font.letter(code).width / 1000 * style.size * look.stretch)
            }
            return (.mac(face.name), Self.width(of: text, face.name, style.size))
        }
        let found = find()
        shapes[text, default: [:]][style] = found
        return found
    }

    static func line(_ text: String, _ name: String, _ size: Double, _ ink: CGColor) -> CTLine {
        // Without what a typesetter would do between letters: their widths
        // are added up one by one.
        CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .init(kCTFontAttributeName as String): CTFontCreateWithName(name as CFString, size, nil), .init(kCTForegroundColorAttributeName as String): ink,
            .init(kCTKernAttributeName as String): 0, .init(kCTLigatureAttributeName as String): 0,
        ]))
    }

    static func width(of text: String, _ name: String, _ size: Double) -> Double {
        CTLineGetTypographicBounds(line(text, name, size, CGColor(gray: 0, alpha: 1)), nil, nil, nil)
    }
}
