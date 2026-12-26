import CoreGraphics
import CoreText
import Foundation

/// A font as a page uses it: what its codes say, how wide they are, and which
/// letters can be written with it.
final class PDFFont {
    struct Letter {
        let text: String
        /// In thousandths of the size.
        let width: Double
    }

    let name: String
    let isBold: Bool
    let isItalic: Bool
    let isSerif: Bool
    let isFixed: Bool
    let isType3: Bool
    /// Written downwards.
    let isUpright: Bool
    /// Of a letter's height, in thousandths.
    let ascent: Double
    let descent: Double
    /// Bytes in one code; 0 where a file mixes them.
    private let codeLength: Int
    private let spaces: [(length: Int, low: Int, high: Int)]
    private var texts: [Int: String] = [:]
    private var widths: [Int: Double] = [:]
    private var usualWidth: Double
    private let type3Scale: Double
    private let embedded: CTFont?
    private let glyphIsCode: Bool
    /// An old Vietnamese font whose codes stand for other letters than they say.
    let legacy: LegacyVietnamese?
    private lazy var codes: [String: Int] = {
        var codes: [String: Int] = [:]
        for (code, text) in texts where canWrite(code) && (codes[text] ?? .max) > code { codes[text] = code }
        return codes
    }()

    init(_ dictionary: CGPDFDictionaryRef) {
        let kind = dictionary.name("Subtype") ?? ""
        isType3 = kind == "Type3"
        let isComposite = kind == "Type0"
        let inner = isComposite ? dictionary.array("DescendantFonts")?.dictionary(at: 0) ?? dictionary : dictionary
        let descriptor = inner.dictionary("FontDescriptor"), flags = descriptor?.integer("Flags") ?? 0
        let full = dictionary.name("BaseFont") ?? descriptor?.name("FontName") ?? dictionary.name("Name") ?? "", parts = full.split(separator: "+", maxSplits: 1)
        name = parts.count == 2 && parts[0].count == 6 ? String(parts[1]) : full
        let plain = name.lowercased()
        isBold = ["bold", "black", "heavy", "demi"].contains(where: plain.contains) || plain.hasSuffix("-bd") || flags & 1 << 18 != 0 || (descriptor?.number("StemV") ?? 0) > 130 && !plain.contains("regular")
        isItalic = plain.contains("italic") || plain.contains("oblique") || flags & 1 << 6 != 0 || abs(descriptor?.number("ItalicAngle") ?? 0) > 1
        isFixed = plain.contains("courier") || plain.contains("mono") || plain.contains("consolas") || flags & 1 != 0
        isSerif = !plain.contains("sans") && (["times", "roman", "serif", "georgia", "garamond", "cambria", "palatino", "book", "minion", "vntime"].contains(where: plain.contains) || flags & 2 != 0 || plain.hasPrefix("cm"))
        legacy = LegacyVietnamese(font: name)

        let ascent = descriptor?.number("Ascent") ?? 0, descent = descriptor?.number("Descent") ?? 0
        self.ascent = ascent > 300 && ascent < 1500 ? ascent : 890
        self.descent = descent < -50 && descent > -700 ? descent : -216
        type3Scale = isType3 ? (dictionary.array("FontMatrix")?.number(at: 0) ?? 0.001) * 1000 : 1

        // The font itself, to ask whether a letter is really in it.
        let program = descriptor.flatMap { $0.stream("FontFile2") ?? $0.stream("FontFile3") }
        embedded = program.flatMap(\.data).flatMap { CGDataProvider(data: $0 as CFData) }.flatMap(CGFont.init).map { CTFontCreateWithGraphicsFont($0, 100, nil, nil) }

        let encodingName = dictionary.name("Encoding"), encoding = dictionary.stream("Encoding").flatMap(\.data).map(CMap.init)
        let toUnicode = dictionary.stream("ToUnicode").flatMap(\.data).map(CMap.init)
        isUpright = encodingName?.hasSuffix("-V") == true || encodingName == "V" || dictionary.stream("Encoding").flatMap(CGPDFStreamGetDictionary)?.integer("WMode") == 1
        if isComposite {
            glyphIsCode = (encodingName?.hasPrefix("Identity") ?? false) && inner.name("CIDToGIDMap") != nil && inner.stream("CIDToGIDMap") == nil
                || (encodingName?.hasPrefix("Identity") ?? false) && inner.name("Subtype") == "CIDFontType2" && inner.stream("CIDToGIDMap") == nil
            spaces = encoding?.spaces ?? [(2, 0, 0xFFFF)]
            codeLength = Set(spaces.map(\.length)).count == 1 ? spaces[0].length : 0
            usualWidth = inner.number("DW") ?? 1000
            var byGlyph: [Int: Double] = [:]
            if let list = inner.array("W") {
                var index = 0
                while index + 1 < list.count {
                    guard let first = list.number(at: index), (0..<1e6).contains(first) else { break }
                    if let widths = list.array(at: index + 1) {
                        for offset in 0..<widths.count { byGlyph[Int(first) + offset] = widths.number(at: offset) }
                        index += 2
                    } else if let last = list.number(at: index + 1), let width = list.number(at: index + 2) {
                        if last >= first, last - first < 70000 { for glyph in Int(first)...Int(last) { byGlyph[glyph] = width } }
                        index += 3
                    } else { break }
                }
            }
            if let encoding { for (code, glyph) in encoding.glyphs { widths[code] = byGlyph[glyph] } } else { widths = byGlyph }
            if let toUnicode { texts = toUnicode.texts } else if encodingName?.contains("UCS2") == true || encodingName?.contains("UTF16") == true {
                for code in 32..<0xFFFE { if let sign = Unicode.Scalar(code) { texts[code] = String(Character(sign)) } }
            } else if glyphIsCode, let embedded { texts = Self.letters(of: embedded) }
        } else {
            glyphIsCode = false
            (spaces, codeLength) = ([(1, 0, 255)], 1)
            usualWidth = descriptor?.number("MissingWidth") ?? 0
            let first = dictionary.integer("FirstChar") ?? 0
            if let list = dictionary.array("Widths") { for index in 0..<list.count { widths[first + index] = list.number(at: index) } }
            texts = Self.encoding(dictionary, symbolic: flags & 4 != 0 && descriptor?.stream("FontFile2") != nil, isBuiltIn: descriptor == nil)
            // What the file says about itself goes first, but some list only a few.
            if let toUnicode { texts.merge(toUnicode.texts.filter { !$0.value.isEmpty }) { $1 } }
            if widths.isEmpty {
                // One of the fourteen fonts every reader has.
                let font = CTFontCreateWithName(FieldPainter.fontName(for: name) as CFString, 1000, nil)
                for (code, text) in texts { widths[code] = Self.width(of: text, in: font) }
            }
        }
        if name.hasSuffix(MacFault.font) { for (code, text) in texts where text == "N" && MacFault.isNarrow(widths[code]) { texts[code] = "Ị" } }
    }

    // MARK: - Reading

    /// The codes in a string: where each begins and how long it is.
    func split(_ bytes: [UInt8]) -> [(code: Int, start: Int, length: Int)] {
        var found: [(Int, Int, Int)] = [], place = 0
        while place < bytes.count {
            var length = codeLength
            if length == 0 {
                var code = 0
                length = 1
                for count in 1...4 where place + count <= bytes.count {
                    code = code << 8 | Int(bytes[place + count - 1])
                    if spaces.contains(where: { $0.length == count && ($0.low...max($0.low, $0.high)).contains(code) }) {
                        length = count
                        break
                    }
                }
            }
            let end = min(bytes.count, place + length)
            found.append((bytes[place..<end].reduce(0) { $0 << 8 | Int($1) }, place, end - place))
            place = end
        }
        return found
    }

    func letter(_ code: Int) -> Letter { Letter(text: legacy?.letter(texts[code] ?? "") ?? texts[code] ?? "", width: (widths[code] ?? usualWidth) * type3Scale) }

    /// Whether the file says how wide it is, and does not leave it to the reader.
    func hasWidth(_ code: Int) -> Bool { widths[code] != nil || codeLength != 1 || isBlank(code) }

    // MARK: - Writing

    /// The code for a letter this font can really draw.
    func code(for text: String) -> Int? {
        if isType3 { return nil }
        if let legacy { return legacy.sign(for: text).flatMap { codes[$0] } }
        return codes[text] ?? (text == "\u{A0}" ? codes[" "] : nil)
    }

    func bytes(of code: Int) -> [UInt8] {
        let length = codeLength > 0 ? codeLength : 2
        return (0..<length).reversed().map { UInt8(code >> ($0 * 8) & 255) }
    }

    /// Draws nothing: a space nobody named.
    func isBlank(_ code: Int) -> Bool {
        guard glyphIsCode, let embedded else { return false }
        var glyph = CGGlyph(truncatingIfNeeded: code), box = CGRect.null
        CTFontGetBoundingRectsForGlyphs(embedded, .horizontal, &glyph, &box, 1)
        return box.width == 0
    }

    /// A subset has its letters only: the others may still be in its tables.
    private func canWrite(_ code: Int) -> Bool {
        let text = texts[code] ?? ""
        guard !text.isEmpty, codeLength > 0 else { return false }
        if text.allSatisfy(\.isWhitespace) { return widths[code] ?? usualWidth > 0 }
        guard (widths[code] ?? usualWidth) > 0 else { return false }
        guard glyphIsCode, let embedded else { return widths[code] != nil }
        var glyph = CGGlyph(truncatingIfNeeded: code), box = CGRect.zero
        CTFontGetBoundingRectsForGlyphs(embedded, .horizontal, &glyph, &box, 1)
        return !box.isNull && box.width > 0
    }

    // MARK: - Encodings

    static func width(of text: String, in font: CTFont) -> Double {
        var letters = Array(text.utf16), glyphs = [CGGlyph](repeating: 0, count: letters.count)
        guard CTFontGetGlyphsForCharacters(font, &letters, &glyphs, letters.count) else { return 0 }
        return CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, nil, glyphs.count) * 1000 / CTFontGetSize(font)
    }

    /// Glyph to letter, for a font that comes without a table of its own.
    private static func letters(of font: CTFont) -> [Int: String] {
        var found: [Int: String] = [:]
        for code in Array(UInt16(0x20)..<0x2FFF) + Array(0xFB00..<0xFB07) {
            var letter = code, glyph = CGGlyph()
            if CTFontGetGlyphsForCharacters(font, &letter, &glyph, 1), glyph != 0, found[Int(glyph)] == nil, let sign = Unicode.Scalar(code) { found[Int(glyph)] = String(Character(sign)) }
        }
        return found
    }

    private static func encoding(_ font: CGPDFDictionaryRef, symbolic: Bool, isBuiltIn: Bool) -> [Int: String] {
        let own = font.dictionary("Encoding"), base = font.name("Encoding") ?? own?.name("BaseEncoding")
        var letters: [Int: String] = [:]
        if base == nil, symbolic { return letters }
        let table: String.Encoding = base == "MacRomanEncoding" ? .macOSRoman : .windowsCP1252
        for code in 32..<256 { letters[code] = String(bytes: [UInt8(code)], encoding: table).flatMap { $0.unicodeScalars.first?.properties.generalCategory == .control ? nil : $0 } }
        if base == nil {
            // Adobe's standard differs in these.
            for (code, letter) in [0x27: "’", 0x60: "‘", 0xAE: "ﬁ", 0xAF: "ﬂ", 0xB7: "•", 0xD0: "—", 0xB1: "–", 0xAA: "“", 0xBA: "”", 0xBC: "…"] { letters[code] = letter }
        }
        if let list = own?.array("Differences") {
            var code = 0
            for index in 0..<list.count {
                if let number = list.number(at: index) { code = Int(number) } else if let name = list.name(at: index) {
                    letters[code] = GlyphNames.letter(name)
                    code += 1
                }
            }
        }
        return letters
    }
}

/// What the names of glyphs stand for.
enum GlyphNames {
    static func letter(_ name: String) -> String? {
        if let known = table[name] { return known }
        let base = name.split(separator: ".", omittingEmptySubsequences: false).first.map(String.init) ?? name
        if base != name, let known = table[base] { return known }
        if base.contains("_") {
            let parts = base.split(separator: "_").compactMap { letter(String($0)) }
            return parts.isEmpty ? nil : parts.joined()
        }
        let digits = base.hasPrefix("uni") ? base.dropFirst(3).prefix(4) : base.hasPrefix("u") ? base.dropFirst(1) : ""
        return digits.count >= 4 ? UInt32(digits, radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) } : nil
    }

    /// Taken from fonts of macOS, which know the names of their own glyphs.
    private static let table: [String: String] = {
        var table = ["space": " ", "nbspace": "\u{A0}", "hyphen": "-", "sfthyphen": "-", "ff": "ff", "fi": "fi", "fl": "fl", "ffi": "ffi", "ffl": "ffl", "dcroat": "đ", "Dcroat": "Đ", "dmacron": "đ", "Dslash": "Đ",
                     "quotesingle": "'", "grave": "`", "dotlessi": "ı", "bullet": "•", "minus": "−", "Euro": "€", "dong": "₫"]
        for name in ["TimesNewRomanPSMT", "ArialMT", "Symbol"] {
            let font = CTFontCreateWithName(name as CFString, 12, nil), graphics = CTFontCopyGraphicsFont(font, nil)
            for code in Array(UInt16(0x21)..<0x2300) + Array(0x2500..<0x2700) {
                var letter = code, glyph = CGGlyph()
                guard CTFontGetGlyphsForCharacters(font, &letter, &glyph, 1), glyph != 0, let sign = Unicode.Scalar(code), let known = graphics.name(for: glyph) as String?, table[known] == nil else { continue }
                table[known] = String(Character(sign))
            }
        }
        return table
    }()
}

/// The parts of a CMap that matter: which codes there are, and what they mean.
struct CMap {
    var spaces: [(length: Int, low: Int, high: Int)] = []
    var texts: [Int: String] = [:]
    var glyphs: [Int: Int] = [:]

    init(_ data: Data) {
        // Written in the same signs as the commands of a page.
        for command in ContentStream(data).commands {
            func code(_ item: ContentStream.Operand) -> (value: Int, length: Int)? {
                if case .string(let bytes) = item, bytes.count <= 4 { (bytes.reduce(0) { $0 << 8 | Int($1) }, bytes.count) } else { nil }
            }
            func text(_ item: ContentStream.Operand, plus offset: Int = 0) -> String? {
                guard case .string(var bytes) = item, !bytes.isEmpty else { return nil }
                if bytes.count == 1 { bytes.insert(0, at: 0) }
                var units = stride(from: 0, to: bytes.count - 1, by: 2).map { UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]) }
                units[units.count - 1] = units[units.count - 1] &+ UInt16(truncatingIfNeeded: offset)
                let text = String(decoding: units, as: UTF16.self)
                return text == "\0" || text == "\u{FFFD}" ? nil : text
            }
            let items = command.operands
            switch command.name {
            case "endcodespacerange":
                for index in stride(from: 0, to: items.count - 1, by: 2) {
                    if let low = code(items[index]), let high = code(items[index + 1]) { spaces.append((low.length, low.value, high.value)) }
                }
            case "endbfchar":
                for index in stride(from: 0, to: items.count - 1, by: 2) { if let from = code(items[index]) { texts[from.value] = text(items[index + 1]) } }
            case "endbfrange":
                for index in stride(from: 0, to: items.count - 2, by: 3) {
                    guard let low = code(items[index])?.value, let high = code(items[index + 1])?.value, low <= high, high - low < 0x10000 else { continue }
                    if case .array(let list) = items[index + 2] {
                        for (offset, item) in list.prefix(high - low + 1).enumerated() { texts[low + offset] = text(item) }
                    } else { for value in low...high { texts[value] = text(items[index + 2], plus: value - low) } }
                }
            case "endcidchar":
                for index in stride(from: 0, to: items.count - 1, by: 2) { if let from = code(items[index]), let glyph = items[index + 1].number { glyphs[from.value] = Int(glyph) } }
            case "endcidrange":
                for index in stride(from: 0, to: items.count - 2, by: 3) {
                    guard let low = code(items[index])?.value, let high = code(items[index + 1])?.value, low <= high, high - low < 0x10000, let glyph = items[index + 2].number else { continue }
                    for value in low...high { glyphs[value] = Int(glyph) + value - low }
                }
            default: break
            }
        }
        if spaces.isEmpty { spaces = [(2, 0, 0xFFFF)] }
    }
}

// MARK: - Core Graphics' objects

extension CGPDFDictionaryRef {
    func dictionary(_ key: String) -> CGPDFDictionaryRef? {
        var found: CGPDFDictionaryRef?
        return CGPDFDictionaryGetDictionary(self, key, &found) ? found : nil
    }

    func array(_ key: String) -> CGPDFArrayRef? {
        var found: CGPDFArrayRef?
        return CGPDFDictionaryGetArray(self, key, &found) ? found : nil
    }

    func stream(_ key: String) -> CGPDFStreamRef? {
        var found: CGPDFStreamRef?
        return CGPDFDictionaryGetStream(self, key, &found) ? found : nil
    }

    func name(_ key: String) -> String? {
        var found: UnsafePointer<CChar>?
        return CGPDFDictionaryGetName(self, key, &found) ? found.map(String.init(cString:)) : nil
    }

    func number(_ key: String) -> Double? {
        var found: CGPDFReal = 0
        return CGPDFDictionaryGetNumber(self, key, &found) ? Double(found) : nil
    }

    func string(_ key: String) -> String? {
        var value: CGPDFStringRef?
        return CGPDFDictionaryGetString(self, key, &value) ? value.flatMap(CGPDFStringCopyTextString) as String? : nil
    }

    func boolean(_ key: String) -> Bool? {
        var value: CGPDFBoolean = 0
        return CGPDFDictionaryGetBoolean(self, key, &value) ? value != 0 : nil
    }

    func integer(_ key: String) -> Int? { number(key).flatMap { abs($0) < 1e15 ? Int($0) : nil } }
}

extension CGPDFArrayRef {
    var count: Int { CGPDFArrayGetCount(self) }

    func dictionary(at index: Int) -> CGPDFDictionaryRef? {
        var found: CGPDFDictionaryRef?
        return CGPDFArrayGetDictionary(self, index, &found) ? found : nil
    }

    func array(at index: Int) -> CGPDFArrayRef? {
        var found: CGPDFArrayRef?
        return CGPDFArrayGetArray(self, index, &found) ? found : nil
    }

    func stream(at index: Int) -> CGPDFStreamRef? {
        var found: CGPDFStreamRef?
        return CGPDFArrayGetStream(self, index, &found) ? found : nil
    }

    func string(at index: Int) -> Data? {
        var value: CGPDFStringRef?
        guard CGPDFArrayGetString(self, index, &value), let value, let bytes = CGPDFStringGetBytePtr(value) else { return nil }
        return Data(bytes: bytes, count: CGPDFStringGetLength(value))
    }

    func number(at index: Int) -> Double? {
        var found: CGPDFReal = 0
        return CGPDFArrayGetNumber(self, index, &found) ? Double(found) : nil
    }

    func name(at index: Int) -> String? {
        var found: UnsafePointer<CChar>?
        return CGPDFArrayGetName(self, index, &found) ? found.map(String.init(cString:)) : nil
    }
}

extension CGPDFStreamRef {
    /// Unpacked; nil when it is a picture's or cannot be.
    var data: Data? {
        var format = CGPDFDataFormat.raw
        guard let data = CGPDFStreamCopyData(self, &format), format == .raw else { return nil }
        return data as Data
    }
}
