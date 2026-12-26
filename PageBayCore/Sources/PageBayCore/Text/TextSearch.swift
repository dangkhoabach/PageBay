import Foundation

/// A text one can search as people type: "nghi dinh" finds "Nghị định", also
/// across the end of a line. With accents in the words, only those are found
/// that have them too, wherever in the syllable they stand: "hòa" is "hoà".
public struct SearchText: Sendable {
    public let text: String
    private var signs: [UInt16] = []
    /// Where each of them begins and ends in the text, in UTF-16.
    private var starts: [Int32] = [], ends: [Int32] = []

    public init(_ text: String) {
        self.text = MacFault.mended(text)
        var known: [Character: [UInt16]] = [:], place: Int32 = 0, wasSpace = true
        for sign in self.text {
            let length = Int32(sign.utf16.count)
            defer { place += length }
            if sign.isWhitespace {
                if !wasSpace { add(32, place, place + length) }
                wasSpace = true
                continue
            }
            wasSpace = false
            let plain = known[sign] ?? Self.plain(sign)
            known[sign] = plain
            for unit in plain { add(unit, place, place + length) }
        }
    }

    private mutating func add(_ sign: UInt16, _ start: Int32, _ end: Int32) {
        signs.append(sign)
        starts.append(start)
        ends.append(end)
    }

    private static func plain(_ sign: Character) -> [UInt16] {
        String(sign).lowercased().replacingOccurrences(of: "đ", with: "d").decomposedStringWithCompatibilityMapping.unicodeScalars.filter { !$0.properties.isDiacritic || $0.value < 0x80 }.flatMap { Array(String($0).utf16) }
    }

    /// The accents of each word, whatever the letters they stand on.
    private static func accents(_ text: Substring) -> [[UInt32]] {
        text.lowercased().split(whereSeparator: \.isWhitespace).map { word in
            word.decomposedStringWithCanonicalMapping.unicodeScalars.filter { $0.value == 0x111 || (0x300...0x36F).contains($0.value) }.map(\.value).sorted()
        }
    }

    public func ranges(of words: String, wholeWords: Bool = false) -> [NSRange] {
        let wanted = SearchText(words.trimmingCharacters(in: .whitespacesAndNewlines)), needle = wanted.signs
        guard let first = needle.first, needle.count <= signs.count else { return [] }
        let accents = Self.accents(wanted.text[...]), hasAccents = accents.contains { !$0.isEmpty }
        func isLetter(_ index: Int) -> Bool { signs.indices.contains(index) && Unicode.Scalar(signs[index]).map { CharacterSet.alphanumerics.contains($0) } ?? false }
        var found: [NSRange] = [], at = 0
        while at + needle.count <= signs.count {
            guard signs[at] == first, needle.indices.allSatisfy({ signs[at + $0] == needle[$0] }) else {
                at += 1
                continue
            }
            let range = NSRange(location: Int(starts[at]), length: Int(ends[at + needle.count - 1] - starts[at]))
            if !wholeWords || !isLetter(at - 1) && !isLetter(at + needle.count), !hasAccents || Range(range, in: text).map({ Self.accents(text[$0]) == accents }) ?? false {
                found.append(range)
                at += needle.count
            } else { at += 1 }
        }
        return found
    }

    /// The words around a place, with the place in them.
    public func surroundings(of range: NSRange, reach: Int = 36) -> (before: String, match: String, after: String) {
        guard let place = Range(range, in: text) else { return ("", "", "") }
        func line(_ part: Substring) -> String { part.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let start = text.index(place.lowerBound, offsetBy: -reach, limitedBy: text.startIndex) ?? text.startIndex, end = text.index(place.upperBound, offsetBy: reach, limitedBy: text.endIndex) ?? text.endIndex
        var before = text[start..<place.lowerBound], after = text[place.upperBound..<end]
        // Not half a word at the ends.
        if start > text.startIndex, let space = before.firstIndex(where: \.isWhitespace) { before = before[space...] }
        if end < text.endIndex, let space = after.lastIndex(where: \.isWhitespace) { after = after[..<space] }
        func spaced(_ words: Substring, _ isSpaced: Bool) -> String { isSpaced ? " " : "" }
        return (line(before) + spaced(before, before.last?.isWhitespace == true), line(text[place]), spaced(after, after.first?.isWhitespace == true) + line(after))
    }
}
