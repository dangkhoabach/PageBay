import CoreGraphics
import CoreText
import Foundation

/// A font file with only some of its letters. Each keeps its number.
struct TrueType {
    private let bytes: [UInt8]
    private var tables: [String: Range<Int>] = [:]
    private let glyphCount: Int
    var size: Int { bytes.count }
    private let places: [Int]
    private let glyf: Range<Int>

    init?(_ data: Data) {
        bytes = [UInt8](data)
        let bytes = bytes
        func number(_ place: Int, _ size: Int) -> Int { place >= 0 && place + size <= bytes.count ? (0..<size).reduce(0) { $0 << 8 | Int(bytes[place + $1]) } : 0 }
        guard [0x10000, 0x7472_7565].contains(number(0, 4)) else { return nil }
        for index in 0..<number(4, 2) {
            let entry = 12 + index * 16, start = number(entry + 8, 4), length = number(entry + 12, 4)
            guard entry + 16 <= bytes.count, start <= bytes.count else { return nil }
            tables[String(decoding: bytes[entry..<entry + 4], as: UTF8.self)] = start..<min(bytes.count, start + length)
        }
        guard let head = tables["head"], head.count >= 54, let maxp = tables["maxp"], let loca = tables["loca"], let glyf = tables["glyf"], tables["hhea"]?.count ?? 0 >= 36, tables["hmtx"] != nil else { return nil }
        let isLong = number(head.lowerBound + 50, 2) == 1, size = isLong ? 4 : 2
        glyphCount = number(maxp.lowerBound + 4, 2)
        guard glyphCount > 0, loca.count >= (glyphCount + 1) * size else { return nil }
        places = (0...glyphCount).map { number(loca.lowerBound + $0 * size, size) * (isLong ? 1 : 2) }
        guard zip(places, places.dropFirst()).allSatisfy({ $0 <= $1 }), places[glyphCount] <= glyf.count else { return nil }
        self.glyf = glyf
    }

    private func number(_ place: Int, _ size: Int) -> Int { place >= 0 && place + size <= bytes.count ? (0..<size).reduce(0) { $0 << 8 | Int(bytes[place + $1]) } : 0 }

    private func outline(_ glyph: Int) -> Range<Int> { glyf.lowerBound + places[glyph]..<glyf.lowerBound + places[glyph + 1] }

    /// What each letter is called: below 258, by a list every font shares.
    private var names: [(glyph: Int, name: Int)] {
        guard let post = tables["post"], post.count >= 34 else { return [] }
        switch number(post.lowerBound, 4) {
        case 0x10000: return (0..<min(258, glyphCount)).map { ($0, $0) }
        case 0x20000: return (0..<min(glyphCount, (post.count - 34) / 2)).map { ($0, number(post.lowerBound + 34 + $0 * 2, 2)) }
        default: return []
        }
    }

    /// The system draws all small letters by the height of its o and X. In a
    /// font with the whole alphabet they do not tell that they were used.
    private func measures(_ isAlways: Bool) -> [Int] {
        let own = Dictionary(names.filter { $0.name < 258 && (isAlways || !outline($0.glyph).isEmpty) }.map { ($0.name, $0.glyph) }) { first, _ in first }
        return isAlways || (Array(36...61) + Array(68...93)).allSatisfy { own[$0] != nil } ? [59, 82].compactMap { own[$0] } : []
    }

    private func texts(_ post: Range<Int>) -> [Range<Int>] {
        guard number(post.lowerBound, 4) == 0x20000 else { return [] }
        var place = post.lowerBound + 34 + number(post.lowerBound + 32, 2) * 2, found: [Range<Int>] = []
        while place < post.upperBound, place + 1 + Int(bytes[place]) <= post.upperBound {
            found.append(place + 1..<place + 1 + Int(bytes[place]))
            place += 1 + Int(bytes[place])
        }
        return found
    }

    /// With the parts that letters are put together from.
    private func whole(_ glyphs: Set<Int>) -> Set<Int> {
        var found: Set<Int> = [], open = Array(glyphs) + [0]
        while let glyph = open.popLast() {
            guard (0..<glyphCount).contains(glyph), found.insert(glyph).inserted else { continue }
            let outline = outline(glyph)
            guard outline.count > 10, number(outline.lowerBound, 2) >= 0x8000 else { continue }
            var place = outline.lowerBound + 10, flags = 0x20
            while flags & 0x20 != 0, place + 4 <= outline.upperBound {
                flags = number(place, 2)
                open.append(number(place + 2, 2))
                place += 4 + (flags & 1 != 0 ? 4 : 2) + (flags & 8 != 0 ? 2 : flags & 0x40 != 0 ? 4 : flags & 0x80 != 0 ? 8 : 0)
            }
        }
        return found
    }

    /// The numbers of the letters that codes stand for, in each of its tables.
    lazy var maps: [(platform: Int, encoding: Int, glyphs: [Int: Int])] = {
        guard let cmap = tables["cmap"] else { return [] }
        return (0..<number(cmap.lowerBound + 2, 2)).compactMap { index in
            let entry = cmap.lowerBound + 4 + index * 8, start = cmap.lowerBound + number(entry + 4, 4)
            guard start + 6 <= cmap.upperBound else { return nil }
            var glyphs: [Int: Int] = [:]
            switch number(start, 2) {
            case 0: for code in 0..<256 { glyphs[code] = number(start + 6 + code, 1) }
            case 4:
                let count = number(start + 6, 2) / 2
                for part in 0..<count {
                    let end = number(start + 14 + part * 2, 2), first = number(start + 16 + count * 2 + part * 2, 2), delta = number(start + 16 + count * 4 + part * 2, 2), place = start + 16 + count * 6 + part * 2, offset = number(place, 2)
                    guard first <= end else { continue }
                    for code in first...end where code < 0xFFFF {
                        let own = offset == 0 ? code : number(place + offset + (code - first) * 2, 2)
                        if offset == 0 || own != 0 { glyphs[code] = (own + delta) & 0xFFFF }
                    }
                }
            case 6: for offset in 0..<number(start + 8, 2) { glyphs[number(start + 6, 2) + offset] = number(start + 10 + offset * 2, 2) }
            default: return nil
            }
            return (number(entry, 2), number(entry + 2, 2), glyphs.filter { $0.value != 0 })
        }
    }()

    /// nil when the letters do not come out the same. `isSecret` leaves nothing
    /// that would tell of the others.
    mutating func keeping(_ glyphs: Set<Int>, withCodes: Bool, isSecret: Bool) -> Data? {
        let kept = whole(glyphs.union(measures(!isSecret)))
        func words(_ values: [Int], _ size: Int = 2) -> [UInt8] { values.flatMap { value in (0..<size).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } } }
        var parts: [String: [UInt8]] = [:]
        for name in ["head", "hhea", "maxp", "hmtx", "cvt ", "fpgm", "prep", "OS/2", "post", "gasp"] { parts[name] = tables[name].map { Array(bytes[$0]) } }
        var outlines: [UInt8] = [], starts: [Int] = []
        for glyph in 0..<glyphCount {
            starts.append(outlines.count)
            guard kept.contains(glyph) else { continue }
            outlines += bytes[outline(glyph)]
            outlines += [UInt8](repeating: 0, count: (4 - outlines.count % 4) % 4)
        }
        starts.append(outlines.count)
        let isLong = outlines.count > 0x1FFFE
        (parts["glyf"], parts["loca"]) = (outlines, isLong ? words(starts, 4) : words(starts.map { $0 / 2 }))
        parts["head"]!.replaceSubrange(50..<52, with: words([isLong ? 1 : 0]))
        parts["head"]!.replaceSubrange(8..<12, with: [0, 0, 0, 0])
        // Widths tell letters apart as well. The last one counts for all after
        // it.
        let measured = min(number(tables["hhea"]!.lowerBound + 34, 2), parts["hmtx"]!.count / 4)
        for glyph in 0..<max(0, measured - 1) where !kept.contains(glyph) { parts["hmtx"]!.replaceSubrange(glyph * 4..<glyph * 4 + 4, with: [0, 0, 0, 0]) }
        for glyph in stride(from: measured, to: glyphCount, by: 1) where !kept.contains(glyph) {
            let place = measured * 4 + (glyph - measured) * 2
            if place + 2 <= parts["hmtx"]!.count { parts["hmtx"]!.replaceSubrange(place..<place + 2, with: [0, 0]) }
        }
        if let post = tables["post"], post.count >= 32 {
            let all = texts(post)
            var numbers = [Int](repeating: 0, count: glyphCount), names: [UInt8] = [], count = 0
            for (glyph, name) in self.names where kept.contains(glyph) {
                if name < 258 { numbers[glyph] = name } else if name - 258 < all.count {
                    numbers[glyph] = 258 + count
                    names += [UInt8(all[name - 258].count)] + bytes[all[name - 258]]
                    count += 1
                }
            }
            let isNamed = numbers.contains { $0 != 0 }
            parts["post"] = words([isNamed ? 0x20000 : 0x30000], 4) + bytes[post.lowerBound + 4..<post.lowerBound + 32] + (isNamed ? words([glyphCount] + numbers) + names : [])
        }
        if withCodes {
            var entries: [UInt8] = [], bodies: [UInt8] = []
            let maps = maps
            for map in maps {
                let codes = map.glyphs.filter { kept.contains($0.value) && $0.key < 0xFFFF }.sorted { $0.key < $1.key }
                var runs: [(first: Int, last: Int, delta: Int)] = []
                for (code, glyph) in codes { if let last = runs.last, last.last + 1 == code, last.delta == glyph - code { runs[runs.count - 1].last = code } else { runs.append((code, code, glyph - code)) } }
                entries += words([map.platform, map.encoding]) + words([4 + maps.count * 8 + bodies.count], 4)
                if map.platform == 1, codes.allSatisfy({ $0.key < 256 && $0.value < 256 }) {
                    let glyphs = Dictionary(uniqueKeysWithValues: codes.map { ($0.key, $0.value) })
                    bodies += words([0, 262, 0]) + (0..<256).map { UInt8(glyphs[$0] ?? 0) }
                } else {
                    runs.append((0xFFFF, 0xFFFF, 1))
                    let power = Int(log2(Double(runs.count))), search = 2 << power
                    bodies += words([4, 16 + runs.count * 8, 0, runs.count * 2, search, power, runs.count * 2 - search]) + words(runs.map(\.last)) + words([0]) + words(runs.map(\.first)) + words(runs.map(\.delta)) + words(runs.map { _ in 0 })
                }
            }
            parts["cmap"] = words([0, maps.count]) + entries + bodies
        }

        let names = parts.keys.sorted(), power = Int(log2(Double(names.count)))
        var file = words([0x10000], 4) + words([names.count, 16 << power, power, names.count * 16 - (16 << power)]), body: [UInt8] = [], head = 0
        func sum(_ bytes: [UInt8]) -> Int { stride(from: 0, to: bytes.count, by: 4).reduce(0) { sum, place in (sum + (0..<4).reduce(0) { $0 << 8 | (place + $1 < bytes.count ? Int(bytes[place + $1]) : 0) }) & 0xFFFF_FFFF } }
        for name in names {
            let part = parts[name]!, start = 12 + names.count * 16 + body.count
            if name == "head" { head = start }
            file += Array(name.utf8) + words([sum(part), start, part.count], 4)
            body += part + [UInt8](repeating: 0, count: (4 - part.count % 4) % 4)
        }
        file += body
        file.replaceSubrange(head + 8..<head + 12, with: words([0xB1B0_AFBA - sum(file)], 4))
        let data = Data(file)
        guard let old = Self.font(Data(bytes)), let new = Self.font(data) else { return nil }
        return glyphs.allSatisfy { CTFontCreatePathForGlyph(old, CGGlyph($0), nil) == CTFontCreatePathForGlyph(new, CGGlyph($0), nil) } ? data : nil
    }

    private static func font(_ data: Data) -> CTFont? {
        CGDataProvider(data: data as CFData).flatMap(CGFont.init).map { CTFontCreateWithGraphicsFont($0, 1000, nil, nil) }
    }
}
