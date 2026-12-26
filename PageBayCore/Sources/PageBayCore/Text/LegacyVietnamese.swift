import Foundation

/// Fonts from before Unicode, still found in many Vietnamese documents: the
/// text of ".VnTime" reads "Céng hoµ" although one sees "Cộng hoà".
enum LegacyVietnamese {
    /// TCVN 5712-3; the fonts whose names end in H show capitals only.
    case tcvn(isCapital: Bool)
    /// VNI for Windows, where the accent is a letter of its own.
    case vni

    init?(font name: String) {
        let plain = name.lowercased()
        if plain.hasPrefix(".vn") || plain.hasPrefix("vntime") || plain.hasPrefix("vnarial") {
            let family = name.prefix { !"-,".contains($0) }
            self = .tcvn(isCapital: family.hasSuffix("H"))
        } else if plain.hasPrefix("vni-") || plain.hasPrefix("vni ") { self = .vni } else { return nil }
    }

    func letter(_ text: String) -> String {
        guard text.count == 1, let sign = text.first else { return text }
        switch self {
        case .tcvn(let isCapital):
            let real = Self.tcvn[sign] ?? sign
            return isCapital ? String(real).uppercased() : String(real)
        case .vni: return Self.vniAlone[sign].map(String.init) ?? text
        }
    }

    /// The letter a base and the accent after it make together.
    func joined(_ base: String, _ accent: String) -> String? {
        guard case .vni = self, base.count == 1, accent.count == 1, let base = base.first, let accent = accent.first else { return nil }
        let isCapital = accent.isUppercase
        guard let marks = Self.vniMarks[Character(accent.lowercased())] else { return nil }
        // Only on letters that can have it: "où" is also a word.
        let made = (String(base) + marks).precomposedStringWithCanonicalMapping
        guard made.count == 1, made.unicodeScalars.count == 1, "aăâeêioôơuưy".contains(Character(base.lowercased())), isCapital == base.isUppercase else { return nil }
        return made
    }

    /// The sign that stands for a letter in the font's own table.
    func sign(for letter: String) -> String? {
        guard case .tcvn(let isCapital) = self, letter.count == 1, let sign = letter.first else { return nil }
        if isCapital, let small = letter.lowercased().first { return letter == letter.uppercased() ? (Self.signs[small] ?? small).description : nil }
        return Self.signs[sign].map(String.init) ?? (sign.isASCII ? letter : nil)
    }

    private static let tcvn: [Character: Character] = {
        let pairs = "¡Ă¢Â£Ê¤Ô¥Ơ¦Ư§Đ¨ă©âªê«ô¬ơ\u{AD}ư®đµà¶ả·ã¸á¹ạ»ằ¼ẳ½ẵ¾ắÆặÇầÈẩÉẫÊấËậÌèÎẻÏẽÐéÑẹÒềÓểÔễÕếÖệ×ìØỉÜĩÝíÞịßòáỏâõãóäọåồæổçỗèốéộêờëởìỡíớîợïùñủòũóúôụõừöử÷ữøứùựúỳûỷüỹýýþỵ"
        let letters = Array(pairs)
        return Dictionary(uniqueKeysWithValues: stride(from: 0, to: letters.count - 1, by: 2).map { (letters[$0], letters[$0 + 1]) })
    }()
    private static let signs = Dictionary(tcvn.map { ($1, $0) }) { first, _ in first }

    private static let vniAlone: [Character: Character] = ["ô": "ơ", "Ô": "Ơ", "ö": "ư", "Ö": "Ư", "ñ": "đ", "Ñ": "Đ", "æ": "ỉ", "Æ": "Ỉ", "ó": "ĩ", "Ó": "Ĩ", "ò": "ị", "Ò": "Ị", "î": "ỵ", "Î": "Ỵ"]
    private static let vniMarks: [Character: String] = [
        "ù": "\u{301}", "ø": "\u{300}", "û": "\u{309}", "õ": "\u{303}", "ï": "\u{323}",
        "â": "\u{302}", "á": "\u{302}\u{301}", "à": "\u{302}\u{300}", "å": "\u{302}\u{309}", "ã": "\u{302}\u{303}", "ä": "\u{323}\u{302}",
        "ê": "\u{306}", "é": "\u{306}\u{301}", "è": "\u{306}\u{300}", "ú": "\u{306}\u{309}", "ü": "\u{306}\u{303}", "ë": "\u{323}\u{306}",
    ]
}
