import CoreGraphics
import Foundation

/// Leaves in the fonts of a file only what its pages are written with. The
/// letters a font has tell which ones a page once had.
struct FontTrimmer {
    let objects: PDFObjects
    /// The pages and what holds them together.
    private let tree: Set<String>

    init(objects: PDFObjects) {
        self.objects = objects
        tree = objects.pages.reduce(into: []) { tree, page in
            var node: String? = page
            while let current = node, tree.insert(current).inserted { node = objects.dictionary(current)?["/Parent"] as? String }
        }
    }

    /// What to write for the fonts with these names, or for all of them.
    /// `isLarge` leaves alone what would not get much smaller. Returns the fonts
    /// that tell nothing any more.
    @discardableResult
    func trim(_ names: Set<String>?, of document: CGPDFDocument, isLarge: Bool = false, with writer: inout StreamWriter) throws -> Set<String> {
        let own = objects.pages.indices.map(fonts(ofPage:))
        // One font program often serves two fonts, each with other letters.
        let groups = Dictionary(grouping: Set(own.joined())) { program(of: $0) ?? descriptor(of: $0)?.holder ?? $0 }.values.filter { group in names.map { names in group.contains { names.contains(name(of: $0)) } } ?? true }
        let wanted = Set(groups.joined())
        var codes: [String: Set<Int>] = [:], known: [String: CGPDFDictionaryRef] = [:], unknown = outside, done: Set<String> = []
        // Keeps the fonts alive.
        var pages: [CGPDFPage] = []
        for index in objects.pages.indices {
            let list = own[index].intersection(wanted)
            guard !list.isSubset(of: unknown), let source = document.page(at: index + 1) else { continue }
            autoreleasepool {
                let page = PageGlyphs(source), (resources, _) = writer.sources(of: page, index + 1)
                pages.append(source)
                guard !page.isUnsure else { return unknown.formUnion(list) }
                for (resources, stream) in zip(resources, page.streams) {
                    for kind in ["/Pattern", "/ExtGState", "/Font"] { unknown.formUnion(reached(from: objects.dictionary(resources[kind]) ?? [:], without: kind == "/Font")) }
                    let fonts = stream.resources?.dictionary("Font")
                    for case let (name, font as String) in objects.dictionary(resources["/Font"]) ?? [:] { known[font] = known[font] ?? fonts?.dictionary(String(name.dropFirst())) }
                }
                let own = page.fontNames.map { objects.dictionary(resources[$0.stream]["/Font"])?["/" + $0.name] as? String }
                for glyph in page.glyphs {
                    guard let reference = own[glyph.font], case let operand? = page.streams[glyph.stream].content.commands[glyph.command].operands.last else { continue }
                    var item = operand
                    if case .array(let list) = operand { item = list[glyph.piece] }
                    guard case .string(let bytes) = item else { continue }
                    codes[reference, default: []].insert(bytes[glyph.bytes].reduce(0) { $0 << 8 | Int($1) })
                }
            }
        }
        for group in groups where unknown.isDisjoint(with: group) {
            let uses = group.sorted().compactMap { reference in known[reference].map { Use(reference: reference, font: $0, codes: codes[reference] ?? []) } }
            if uses.count == group.count, try trim(uses, isLarge, &writer) { done.formUnion(group) }
        }
        withExtendedLifetime(pages) {}
        return done
    }

    /// A font as the pages use it.
    private struct Use {
        let reference: String
        let font: CGPDFDictionaryRef
        var codes: Set<Int>

        var inner: CGPDFDictionaryRef? { font.name("Subtype") == "Type0" ? font.array("DescendantFonts")?.dictionary(at: 0) : font }
        var isComposite: Bool { font.name("Subtype") == "Type0" }
    }

    private func descriptor(of font: String) -> (holder: String?, reference: String)? {
        let facts = objects.dictionary(font), inner = (objects.value(facts?["/DescendantFonts"]) as? [Any])?.first
        return (objects.dictionary(inner) ?? facts)?["/FontDescriptor"].flatMap { $0 as? String }.map { (inner as? String, $0) }
    }

    private func program(of font: String) -> String? { descriptor(of: font).flatMap { objects.dictionary($0.reference)?["/FontFile2"] as? String } }

    /// Fonts that something else than the commands of a page writes with.
    private var outside: Set<String> {
        var rest = objects.catalog
        rest["/Pages"] = nil
        return objects.pages.reduce(into: reached(from: rest)) { $0.formUnion(reached(from: objects.value(objects.dictionary($1)?["/Annots"]) ?? [])) }
    }

    func fonts(ofPage index: Int) -> Set<String> {
        reached(from: objects.resources(ofPage: objects.pages[index])).filter { font in
            guard let facts = objects.dictionary(font), facts["/CIDSystemInfo"] == nil else { return false }
            return facts["/Type"] as? String == "/Font" || ["/Type0", "/Type1", "/MMType1", "/TrueType", "/Type3"].contains(facts["/Subtype"] as? String)
        }
    }

    func name(of font: String) -> String { objects.dictionary(font)?["/BaseFont"] as? String ?? "" }

    /// Of a list of fonts, only what drawn letters are drawn with themselves.
    private func reached(from item: Any, without isFonts: Bool = false) -> Set<String> {
        // Pages are looked at one by one. The way up from them leads to all.
        var seen = tree, open: [Any] = [item]
        if isFonts, let fonts = item as? [String: Any] { open = fonts.values.compactMap { objects.dictionary($0)?["/Resources"] } }
        while let item = open.popLast() {
            switch item {
            case let text as String: if text.hasSuffix(" R"), seen.insert(text).inserted, let value = objects.value(text), !(value is String) { open.append(value) }
            case let items as [Any]: open += items
            case let items as [String: Any]: open += items.values
            default: break
            }
        }
        return seen
    }

    /// The number of the letter each code stands for; nil when that is not
    /// certain.
    private func numbers(_ use: Use, _ font: inout TrueType) -> [Int: Set<Int>]? {
        if use.isComposite {
            let map = use.inner?.stream("CIDToGIDMap").flatMap(\.data).map([UInt8].init)
            return Dictionary(uniqueKeysWithValues: use.codes.map { code in (code, [map.map { code * 2 + 1 < $0.count ? Int($0[code * 2]) << 8 | Int($0[code * 2 + 1]) : 0 } ?? code]) })
        }
        var numbers: [Int: Set<Int>] = [:]
        for code in use.codes {
            // However a reader finds the letter.
            let letters = [String.Encoding.windowsCP1252, .macOSRoman].compactMap { String(bytes: [UInt8(code)], encoding: $0)?.utf16.first.map(Int.init) }
            let mac = letters.first.flatMap(Unicode.Scalar.init).flatMap { String(Character($0)).data(using: .macOSRoman)?.first.map(Int.init) }
            numbers[code] = Set(font.maps.flatMap { map in ([code, 0xF000 + code] + letters + [mac].compactMap { $0 }).compactMap { map.glyphs[$0] } })
            if numbers[code] == [], code != 32, code != 160 { return nil }
        }
        return numbers
    }

    /// Fonts with the same program.
    private func trim(_ uses: [Use], _ isLarge: Bool, _ writer: inout StreamWriter) throws -> Bool {
        var changes: [String: Any] = [:], program: String?
        let isEmbedded = self.program(of: uses[0].reference) != nil
        if isLarge, !isEmbedded { return false }
        for use in uses {
            guard let kind = use.font.name("Subtype"), kind != "Type3", let facts = objects.dictionary(use.reference) else { return false }
            let held = descriptor(of: use.reference), own = objects.dictionary(held?.reference) ?? [:], encoding = objects.value(facts["/Encoding"])
            guard own["/FontFile"] == nil, own["/FontFile3"] == nil, held != nil || use.inner?.dictionary("FontDescriptor") == nil else { return false }
            if use.isComposite {
                // Without a word on how its letters are numbered, every reader
                // has a way of its own.
                let inner = objects.dictionary(held?.holder)
                guard let inner, (encoding as? String)?.hasPrefix("/Identity") == true, inner["/CIDToGIDMap"] != nil || objects.text(objects.dictionary(inner["/CIDSystemInfo"])?["/Ordering"]) == "Identity" else { return false }
            } else if isEmbedded, encoding is [String: Any] { return false }
        }
        if isEmbedded {
            guard var font = uses[0].inner?.dictionary("FontDescriptor")?.stream("FontFile2")?.data.flatMap(TrueType.init) else { return false }
            var kept: Set<Int> = []
            for use in uses {
                guard let numbers = numbers(use, &font) else { return false }
                numbers.values.forEach { kept.formUnion($0) }
            }
            guard let small = font.keeping(kept, withCodes: uses.contains { !$0.isComposite }, isSecret: !isLarge), !isLarge || small.count < font.size * 9 / 10 else { return false }
            program = try writer.add(small, ["/Length1": small.count])
        }
        for use in uses {
            var facts = objects.dictionary(use.reference) ?? [:]
            let held = descriptor(of: use.reference)
            if use.isComposite, let holder = held?.holder {
                let codes = uses.filter { descriptor(of: $0.reference)?.holder == holder }.reduce(into: Set<Int>()) { $0.formUnion($1.codes) }
                var own = objects.dictionary(holder) ?? [:]
                own["/W"] = widths(own["/W"], of: codes)
                if let map = use.inner?.stream("CIDToGIDMap").flatMap(\.data).map([UInt8].init) {
                    var list = Data(count: ((codes.max() ?? 0) + 1) * 2)
                    for code in codes where code * 2 + 1 < map.count { (list[code * 2], list[code * 2 + 1]) = (map[code * 2], map[code * 2 + 1]) }
                    own["/CIDToGIDMap"] = try writer.add(list)
                }
                changes[holder] = own
            } else if let list = objects.value(facts["/Widths"]) as? [Any] {
                let first = objects.value(facts["/FirstChar"]) as? Int ?? 0, codes = use.codes.filter { list.indices.contains($0 - first) }
                let own = (codes.min() ?? first)...(codes.max() ?? first)
                facts["/Widths"] = own.map { codes.contains($0) ? list[$0 - first] : 0 }
                (facts["/FirstChar"], facts["/LastChar"]) = (own.lowerBound, own.upperBound)
            }
            if var encoding = objects.dictionary(facts["/Encoding"]) {
                var code = 0
                encoding["/Differences"] = (objects.value(encoding["/Differences"]) as? [Any])?.flatMap { item -> [Any] in
                    if let start = item as? Int { code = start } else {
                        defer { code += 1 }
                        if use.codes.contains(code) { return [code, item] }
                    }
                    return []
                }
                facts["/Encoding"] = encoding
            }
            if let old = use.font.stream("ToUnicode").flatMap(\.data) { facts["/ToUnicode"] = try writer.add(Self.words(CMap(old).texts.filter { use.codes.contains($0.key) }, digits: use.isComposite ? 4 : 2)) }
            changes[use.reference] = facts
            if let held {
                var own = objects.dictionary(held.reference) ?? [:]
                own["/CIDSet"] = nil
                if let program { own["/FontFile2"] = program }
                changes[held.reference] = own
            }
        }
        for (reference, item) in changes { writer.changes[reference] = .value(item) }
        return true
    }

    /// The table that says which letters codes stand for.
    private static func words(_ texts: [Int: String], digits: Int) -> Data {
        func code(_ value: Int, _ digits: Int) -> String { String(format: "%0\(digits)X", value) }
        let lines = texts.sorted { $0.key < $1.key }.map { "<\(code($0.key, digits))> <\($0.value.utf16.map { code(Int($0), 4) }.joined())>" }
        let lists = stride(from: 0, to: lines.count, by: 100).map { "\(min(100, lines.count - $0)) beginbfchar\n\(lines[$0..<min($0 + 100, lines.count)].joined(separator: "\n"))\nendbfchar\n" }.joined()
        return Data("""
            /CIDInit /ProcSet findresource begin 12 dict begin begincmap
            /CIDSystemInfo <</Registry (Adobe) /Ordering (UCS) /Supplement 0>> def /CMapName /Adobe-Identity-UCS def /CMapType 2 def
            1 begincodespacerange <\(String(repeating: "0", count: digits))> <\(String(repeating: "F", count: digits))> endcodespacerange
            \(lists)endcmap CMapName currentdict /CMap defineresource pop end end

            """.utf8)
    }

    /// Only those of the letters that are used.
    private func widths(_ list: Any?, of codes: Set<Int>) -> [Any] {
        guard let list = objects.value(list) as? [Any] else { return [] }
        var found: [Int: Any] = [:], index = 0
        while index + 1 < list.count, let first = objects.value(list[index]) as? Int {
            if let own = objects.value(list[index + 1]) as? [Any] {
                for (offset, width) in own.enumerated() where codes.contains(first + offset) { found[first + offset] = width }
                index += 2
            } else {
                guard index + 2 < list.count, let last = objects.value(list[index + 1]) as? Int else { break }
                for code in codes where first <= last && (first...last).contains(code) { found[code] = list[index + 2] }
                index += 3
            }
        }
        return found.sorted { $0.key < $1.key }.flatMap { [$0.key, [$0.value]] as [Any] }
    }
}
