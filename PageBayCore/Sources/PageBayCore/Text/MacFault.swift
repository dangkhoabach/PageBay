import Foundation

/// The bold Times New Roman of macOS calls its "Ị" by the name of the "N", and
/// so does every PDF macOS writes with it: what looks like "QUYẾT ĐỊNH" is
/// found and copied as "QUYẾT ĐNNH".
public enum MacFault {
    static let font = "TimesNewRomanPS-BoldMT"

    /// A real N of that font is 722 wide.
    static func isNarrow(_ width: Double?) -> Bool { width.map { $0 > 0 && $0 < 500 } ?? false }

    /// Text of such a file as it was meant, letter for letter. No Vietnamese
    /// word has an N at these places.
    public static func mended(_ text: String) -> String {
        guard text.contains("N"), text.utf8.count > text.utf16.count else { return text }
        return text.replacing(/(?<before>\b(?:Đ|NGH|TH|TR|KH|PH|CH|QU|[BLVSHTDXK]))N(?=NH|CH|T\b|P\b|\b)/) { match in
            // "VN" and "TN" are short for something.
            match.before.count == 1 && match.before != "Đ" && !text[match.range.upperBound...].hasPrefix("NH") && !text[match.range.upperBound...].hasPrefix("CH") ? String(match.output.0) : match.before + "Ị"
        }
    }

    /// Which letters the codes of a font stand for whose "N" is an "Ị".
    static func table(from first: Int, to last: Int) -> Data {
        let rows = (first...last).compactMap { code -> String? in
            guard let sign = String(bytes: [UInt8(code)], encoding: .macOSRoman)?.utf16.first else { return nil }
            return String(format: "<%02x> <%04x>", code, code == 0x4E ? 0x1ECA : Int(sign))
        }
        let parts = stride(from: 0, to: rows.count, by: 100).map { start in
            let part = rows[start..<min(start + 100, rows.count)]
            return "\(part.count) beginbfchar\n" + part.joined(separator: "\n") + "\nendbfchar\n"
        }
        return Data(("/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n/CIDSystemInfo <</Registry (Adobe) /Ordering (UCS) /Supplement 0>> def\n/CMapName /Adobe-Identity-UCS def\n/CMapType 2 def\n"
            + "1 begincodespacerange\n<00> <ff>\nendcodespacerange\n" + parts.joined() + "endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n").utf8)
    }
}
