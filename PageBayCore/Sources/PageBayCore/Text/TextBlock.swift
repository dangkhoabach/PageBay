import CoreGraphics
import CoreText
import Foundation

/// How a letter is written.
public struct TextStyle: Codable, Hashable, Sendable {
    /// As the file calls it, or a family of this Mac the user has chosen.
    public var font: String
    public var size: Double
    public var isBold: Bool
    public var isItalic: Bool
    public var isUnderlined: Bool
    /// One number is grey, three are red, green and blue, four are inks.
    public var ink: [Double]
    /// Points above the line, as for a figure of a power.
    public var rise: Double
    /// The colour as the page has it, which numbers may not tell. nil once
    /// another one is chosen.
    public var paint: Int?

    public init(font: String = "Times New Roman", size: Double = 12, isBold: Bool = false, isItalic: Bool = false, isUnderlined: Bool = false, ink: [Double] = [0], rise: Double = 0, paint: Int? = nil) {
        self.font = font
        self.size = size
        self.isBold = isBold
        self.isItalic = isItalic
        self.isUnderlined = isUnderlined
        self.ink = ink
        self.rise = rise
        self.paint = paint
    }

    public var color: CGColor { FieldPainter.color(ink) ?? CGColor(gray: 0, alpha: 1) }
    /// The font of this Mac that is it, or comes closest.
    public var face: Typeface { Typeface(name: font, isBold: isBold, isItalic: isItalic) }
}

public struct TextRun: Codable, Equatable, Sendable {
    public var text: String
    public var style: TextStyle

    public init(text: String, style: TextStyle) {
        self.text = text
        self.style = style
    }
}

/// A paragraph of a page, as it is there.
public struct TextBlock: Codable, Equatable, Identifiable, Sendable {
    public enum Alignment: String, Codable, CaseIterable, Sendable { case left, center, right, justified }

    /// Its place among the paragraphs of the page.
    public var id: Int
    /// On the upright page, from 0 to 1, from the lower left.
    public var frame: CGRect
    /// How far its lines may reach.
    public var room: CGRect
    /// Of its text on the page, in degrees against the clock.
    public var angle: Double
    public var alignment: Alignment
    /// From line to line, and how much further in the first one begins.
    public var leading: Double
    public var indent: Double
    public var runs: [TextRun]
    /// The words of a scan, which the picture shows.
    public var isHidden: Bool
    /// Written downwards, mirrored or in a script whose letters change with
    /// their neighbours: changing it would spoil it.
    public var isLocked: Bool

    public var text: String { runs.map(\.text).joined() }
}

/// What is to become of a paragraph, or text where there was none.
public struct TextEdit: Codable, Equatable, Sendable {
    /// From 1.
    public var page: Int
    /// nil for new text.
    public var block: Int?
    /// What it said before: another text means another file.
    public var before: String
    /// Empty to take the paragraph away.
    public var runs: [TextRun]
    public var alignment: TextBlock.Alignment
    /// Moved by so much of the page, or for new text the place its upper left
    /// corner has.
    public var shift: CGPoint
    /// Of new text: how much of the page's width it may take.
    public var width: Double

    public init(page: Int, block: Int?, before: String = "", runs: [TextRun], alignment: TextBlock.Alignment = .left, shift: CGPoint = .zero, width: Double = 0.5) {
        self.page = page
        self.block = block
        self.before = before
        self.runs = runs
        self.alignment = alignment
        self.shift = shift
        self.width = width
    }
}

/// What came of an edit that one may want to know.
public struct EditNote: Codable, Equatable, Sendable {
    public var page: Int
    public var block: Int?
    /// It runs into other text now.
    public var isCrowded = false
    /// How much further down it reaches than before, as a share of the page.
    public var grown = 0.0
    /// Fonts that are not on this Mac, with the ones used in their place.
    public var stoodIn: [String: String] = [:]
}

/// A font of this Mac for one a document names.
public struct Typeface: Equatable, Sendable {
    /// For Core Text.
    public let name: String
    public let family: String
    /// The very one, not just one that looks alike.
    public let isSame: Bool

    public init(name: String, isBold: Bool, isItalic: Bool) {
        let plain = Self.plain(name)
        let key = plain.lowercased().filter { $0.isLetter || $0.isNumber }
        let families: [(String, String)] = [("timesnew", "Times New Roman"), ("vntime", "Times New Roman"), ("vnitimes", "Times New Roman"), ("times", "Times New Roman"), ("vnarial", "Arial"), ("arialnarrow", "Arial Narrow"), ("arial", "Arial"),
                                            ("vnhelve", "Helvetica"), ("vnihelve", "Helvetica"), ("helvetica", "Helvetica"), ("couriernew", "Courier New"), ("courier", "Courier New"), ("tahoma", "Tahoma"), ("verdana", "Verdana"), ("georgia", "Georgia")]
        if let known = families.first(where: { key.hasPrefix($0.0) }) {
            (family, isSame) = (known.1, true)
        } else if let own = Self.installed(plain) ?? Self.installed(name) {
            (family, isSame) = (own, true)
        } else {
            let isFixed = ["mono", "consol", "code"].contains(where: key.contains), isSerif = ["serif", "cambria", "garamond", "roman", "minion", "palatino", "book", "cmr", "cmb", "liberationserif", "georgia", "vn"].contains(where: key.contains) && !key.contains("sans")
            (family, isSame) = (isFixed ? "Courier New" : isSerif ? "Times New Roman" : "Arial", false)
        }
        var traits: CTFontSymbolicTraits = []
        if isBold { traits.insert(.traitBold) }
        if isItalic { traits.insert(.traitItalic) }
        let base = CTFontCreateWithFontDescriptor(CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary), 12, nil)
        let styled = traits.isEmpty ? base : CTFontCreateCopyWithSymbolicTraits(base, 12, nil, traits, [.traitBold, .traitItalic]) ?? base
        self.name = CTFontCopyPostScriptName(styled) as String
    }

    /// "TimesNewRomanPS-BoldMT", "Times New Roman,Bold" and "TimesNewRoman"
    /// are the same family.
    static func plain(_ name: String) -> String {
        name.replacingOccurrences(of: #"(?i)[-, ]?(bold|italic|oblique|regular|roman(?!ps)|normal|mt|ps)+(?=$|[-, ])"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)(ps)?(mt)?$"#, with: "", options: .regularExpression)
    }

    /// Core Text answers with another font when it does not know one.
    private static func installed(_ name: String) -> String? {
        guard !name.isEmpty, !name.hasPrefix(".") else { return nil }
        let font = CTFontCreateWithName(name as CFString, 12, nil), key = { (text: String) in text.lowercased().filter { $0.isLetter || $0.isNumber } }
        let family = CTFontCopyFamilyName(font) as String
        return [family, CTFontCopyPostScriptName(font) as String, CTFontCopyFullName(font) as String].contains { key($0) == key(name) } ? family : nil
    }
}

extension PageLayout {
    /// One letter of a paragraph, and what draws it: the glyph itself, then
    /// its accent and doubles. A space that one only sees has nothing.
    struct Letter {
        var text: String
        var glyphs: [Int]
        var line: Int
        var style: TextStyle
    }

    private func style(of index: Int, _ line: Line, _ turn: CGAffineTransform) -> TextStyle {
        let glyph = page.glyphs[index], font = page.fonts[glyph.font], rise = glyph.origin.applying(turn).y - line.base
        return TextStyle(font: font.name, size: (glyph.size * 100).rounded() / 100, isBold: font.isBold || glyph.outline > 0, isItalic: font.isItalic || glyph.slant > 0.1, isUnderlined: underlined.contains(index),
                         ink: glyph.ink, rise: abs(rise) < glyph.size * 0.04 ? 0 : (rise * 100).rounded() / 100, paint: glyph.paint)
    }

    func letters(of paragraph: Paragraph) -> [Letter] {
        var letters: [Letter] = [], drawer: [Int: Int] = [:]
        let turn = CGAffineTransform(rotationAngle: -paragraph.angle * .pi / 180)
        let scan = paragraph.lines[0].isHidden ? TextStyle(font: scanFont ?? "Times New Roman", size: paragraph.lines[0].size, isBold: paragraph.lines[0].isBold, isItalic: paragraph.lines.count { $0.isItalic } * 2 > paragraph.lines.count) : nil
        for (number, line) in paragraph.lines.enumerated() {
            for index in line.glyphs where doubles[index] == nil {
                let glyph = page.glyphs[index]
                if page.accents.contains(index), !letters.isEmpty {
                    letters[letters.count - 1].glyphs.append(index)
                    continue
                }
                guard !glyph.text.isEmpty else { continue }
                var style = scan ?? style(of: index, line, turn)
                if scan != nil { style.isUnderlined = underlined.contains(index) }
                drawer[index] = letters.count
                letters.append(Letter(text: glyph.text.allSatisfy(\.isWhitespace) ? " " : glyph.text, glyphs: [index], line: number, style: style))
                if spaceAfter.contains(index) { letters.append(Letter(text: " ", glyphs: [], line: number, style: style)) }
            }
            for index in line.glyphs {
                guard let first = doubles[index], let letter = drawer[first], letters.indices.contains(letter), letters[letter].glyphs.first == first else { continue }
                letters[letter].glyphs.append(index)
                letters[letter].style.isBold = true
            }
            // Spaces at the end of a line are where it was broken.
            while letters.last?.text == " ", letters.last?.line == number, number + 1 == paragraph.lines.count || letters.dropLast().last?.text == " " { letters.removeLast() }
            // "26/2026/NQ-" goes on with "CP".
            let end = letters.last?.text == " " ? letters.dropLast() : letters[...], isParted = end.last?.text == "-" && end.dropLast().last?.text.last?.isLetter == true
            if isParted, number + 1 < paragraph.lines.count { letters = Array(end) }
            guard number + 1 < paragraph.lines.count, let last = letters.last, last.text != " " else { continue }
            let isIdeograph = last.text.unicodeScalars.first?.properties.isIdeographic == true
            if !isParted, !isIdeograph { letters.append(Letter(text: " ", glyphs: [], line: number, style: last.style)) }
        }
        return letters
    }

    static func runs(of letters: [Letter]) -> [TextRun] {
        var runs: [TextRun] = []
        for letter in letters {
            // A space has no look of its own but the line below it.
            if var last = runs.last, last.style == letter.style || letter.text == " " && last.style.isUnderlined == letter.style.isUnderlined {
                last.text += letter.text
                runs[runs.count - 1] = last
            } else { runs.append(TextRun(text: letter.text, style: letter.style)) }
        }
        return runs
    }

    private func isLocked(_ paragraph: Paragraph) -> Bool {
        paragraph.lines.contains { line in
            line.glyphs.contains { index in
                page.glyphs[index].isFixed || page.glyphs[index].text.unicodeScalars.contains { (0x590...0xDFF).contains($0.value) || (0x1780...0x17FF).contains($0.value) || (0xFB1D...0xFDFF).contains($0.value) || (0xFE70...0xFEFE).contains($0.value) }
            }
        }
    }

    var blocks: [TextBlock] {
        let size = page.size
        func share(_ box: CGRect) -> CGRect { CGRect(x: box.minX / size.width, y: box.minY / size.height, width: box.width / size.width, height: box.height / size.height) }
        return paragraphs.enumerated().map { id, paragraph in
            let turn = CGAffineTransform(rotationAngle: paragraph.angle * .pi / 180)
            let left = paragraph.lines.map(\.left).min()!, right = paragraph.lines.map(\.right).max()!, height = paragraph.top - paragraph.bottom
            return TextBlock(id: id, frame: share(CGRect(x: left, y: paragraph.bottom, width: right - left, height: height).applying(turn)),
                             room: share(CGRect(x: paragraph.left, y: paragraph.bottom, width: paragraph.right - paragraph.left, height: height).applying(turn)),
                             angle: paragraph.angle, alignment: TextBlock.Alignment(rawValue: paragraph.alignment.rawValue)!, leading: paragraph.leading, indent: paragraph.indent,
                             runs: Self.runs(of: letters(of: paragraph)), isHidden: paragraph.lines[0].isHidden, isLocked: isLocked(paragraph))
        }
    }
}
