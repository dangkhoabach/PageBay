import CoreGraphics
import Foundation

extension Workspace {
    /// Where a form on paper wants to be filled in, page by page in the order
    /// one reads. What has a box already is left out.
    func suggestBoxes(_ file: OpenedPDF, pages: [Int]?, progress: (Int, Int) -> Void) throws -> [FormBox] {
        guard let document = CGPDFDocument(file.url as CFURL) else { throw Failure(.damaged) }
        let numbers = pages ?? Array(1...file.pageCount)
        guard numbers.allSatisfy({ (1...file.pageCount).contains($0) }) else { throw Failure(.badRange) }
        var found: [FormBox] = [], names: Set<String> = []
        for (index, number) in numbers.enumerated() {
            autoreleasepool {
                guard let page = document.page(at: number) else { return }
                var group: String?
                for var box in BlankFinder(page).boxes(on: number) {
                    let base = box.name.isEmpty ? "Field" : box.name
                    // Those of one choice share their name.
                    if case .radio = box.kind, base == group, let last = found.last { (box.name, group) = (last.name, nil) } else {
                        var count = 1
                        box.name = base
                        while !names.insert(box.name).inserted { (count, box.name) = (count + 1, "\(base) \(count + 1)") }
                        if case .radio = box.kind { group = base } else { group = nil }
                    }
                    found.append(box)
                }
            }
            progress(index + 1, numbers.count)
        }
        return found
    }
}

/// Reads a page as one who has to fill it in: where are the dots, the lines
/// with nothing on them and the empty squares, and what do they ask for?
struct BlankFinder {
    private struct Letter {
        var text: String
        var left: Double
        var right: Double
        /// Smaller than the line: the number of a note.
        var isNote: Bool
    }

    /// Letters beside each other, with no wide gap.
    private struct Row {
        var letters: [Letter]
        var base: Double
        var size: Double
        var left: Double { letters[0].left }
        var right: Double { letters[letters.count - 1].right }
        var text: String { letters.map(\.text).joined() }
    }

    private struct Blank {
        var frame: CGRect
        var kind: FormBox.Kind = .text
        /// What it asks for, as the paper says it.
        var label: String
        /// What a choice is about.
        var group: String?
        /// Of the line it is in; nil in a table.
        var base: Double?
    }

    private let size: CGSize
    private let rows: [Row]
    private let layout: PageLayout
    private let isScan: Bool
    private var taken: [CGRect] = []

    init(_ page: CGPDFPage) {
        layout = PageLayout(page)
        size = layout.page.size
        let glyphs = layout.page.glyphs, layout = layout
        isScan = layout.page.isScan
        rows = layout.paragraphs.filter { $0.angle == 0 && ($0.lines[0].isHidden == layout.page.isScan) }.flatMap(\.lines).map { line in
            var letters: [Letter] = []
            for index in line.glyphs where layout.doubles[index] == nil && !glyphs[index].text.isEmpty {
                let glyph = glyphs[index]
                letters.append(Letter(text: Self.square(glyph, layout.page.fonts) ?? glyph.text, left: glyph.origin.x, right: max(glyph.origin.x, glyph.end.x), isNote: glyph.size < line.size * 0.8 || glyph.rise > line.size * 0.2))
                if layout.spaceAfter.contains(index) { letters.append(Letter(text: " ", left: glyph.end.x, right: glyph.end.x, isNote: false)) }
            }
            return Row(letters: letters, base: line.base, size: line.size)
        }.filter { !$0.letters.isEmpty }.sorted { ($0.base, $1.left) > ($1.base, $0.left) }
        // Of a form that is one already.
        guard let list = page.dictionary?.array("Annots") else { return }
        taken = (0..<min(list.count, 5000)).compactMap { index in
            guard let note = list.dictionary(at: index), note.name("Subtype") == "Widget", let box = note.array("Rect"), box.count == 4 else { return nil }
            let n = (0..<4).map { box.number(at: $0) ?? 0 }
            return CGRect(x: min(n[0], n[2]), y: min(n[1], n[3]), width: abs(n[2] - n[0]), height: abs(n[3] - n[1])).applying(layout.page.transform)
        }
    }

    /// Signs that are an empty square, some only in the fonts for signs.
    private static func square(_ glyph: Glyph, _ fonts: [PDFFont]) -> String? {
        if ["☐", "□", "▢", "◻", "❑", "❒"].contains(glyph.text) { return "☐" }
        guard let sign = glyph.text.unicodeScalars.first else { return nil }
        // No font has this one, and the frame of a missing sign is shown.
        if sign.value == 0xF080 { return "☐" }
        guard fonts[glyph.font].name.lowercased().contains("wingdings") else { return nil }
        return [0x6F, 0x71, 0x72, 0xA8].contains(sign.value & 0xFF) ? "☐" : nil
    }

    // MARK: - All of a page

    func boxes(on number: Int) -> [FormBox] {
        var used = Set(layout.underlines.keys)
        let grids = PageStory.tables(of: layout, isScan: isScan, &used)
        let (squares, combs) = squares(grids, &used)
        var blanks = combs + ticks(squares) + cells(grids.map(\.table))
        // On a scan, the line below a cell is read as dots behind its words.
        blanks += dotted().filter { blank in
            !isScan || blank.frame.height > 7 && !(grids.contains { $0.frame.contains(CGPoint(x: blank.frame.midX, y: blank.frame.midY)) } && layout.rules.contains { $0.isLevel && abs($0.start.y - blank.frame.minY) < 4 && min($0.start.x, $0.end.x) < blank.frame.minX && max($0.start.x, $0.end.x) > blank.frame.midX })
        }
        blanks += ruled(used, isScan ? grids.map(\.frame) : [], blanks)
        blanks += open(grids.map(\.frame))
        blanks.removeAll { $0.label.firstMatch(of: /(?i)(^|\s)(chữ ký|ký tên|signature|signed)/) != nil }
        // A line over or under dots, or a cell with dots in it.
        blanks = blanks.enumerated().filter { index, blank in
            let area = blank.frame.area
            return !taken.contains { $0.intersection(blank.frame).area > min(area, $0.area) * 0.3 } && !blanks.enumerated().contains { other, item in
                other != index && item.frame.intersection(blank.frame).area > min(area, item.frame.area) * 0.5 && (item.base != nil && blank.base == nil || (item.base == nil) == (blank.base == nil) && other < index)
            }
        }.map(\.element)
        blanks.sort { a, b in abs(a.frame.midY - b.frame.midY) < min(a.frame.height, b.frame.height) / 2 ? a.frame.minX < b.frame.minX : a.frame.midY > b.frame.midY }
        return blanks.map { blank in
            var box = FormBox(page: number, frame: CGRect(x: blank.frame.minX / size.width, y: blank.frame.minY / size.height, width: blank.frame.width / size.width, height: blank.frame.height / size.height),
                              kind: blank.kind, name: Self.short(blank.group ?? blank.label), hint: blank.label.isEmpty ? nil : blank.label)
            if case .cells(let count) = box.kind { box.maximum = count }
            return box
        }
    }

    // MARK: - Rows of dots

    private static let dots: [String: Int] = [".": 1, "…": 3, "‥": 2, "_": 2, "․": 1, "·": 1, "⋯": 3, "\u{F0BC}": 1]

    /// Where dots stand in a row, as numbers of letters.
    private static func runs(_ row: Row) -> [Range<Int>] {
        var runs: [Range<Int>] = [], start: Int?, end = 0, weight = 0
        func close() {
            defer { (start, weight) = (nil, 0) }
            guard let first = start else { return }
            let width = row.letters[end - 1].right - row.letters[first].left, own = row.letters[first..<end]
            // Single points far apart lead the eye to something.
            let isLeader = own.allSatisfy { $0.text == "." || $0.text == " " } && width > Double(weight) * row.size * 0.36
            guard !isLeader else { return }
            // "v.v..." and "(…)" are words; after "ngày" or a colon they are not.
            let before = row.letters[..<first].map(\.text).joined().trimmingCharacters(in: .whitespaces), after = row.letters[end...].map(\.text).joined().trimmingCharacters(in: .whitespaces)
            let isAsked = before.firstMatch(of: /(?i)(^|[\s,(.…])(ngày|tháng|năm(\s*(20|19)\d?)?|số|giờ|phút|quý)$|:$|[….]\/$/) != nil || before.isEmpty && after.firstMatch(of: /^,\s*ngày/) != nil
            if weight > 5 && width > row.size || weight > 3 && !before.isEmpty && !",;v".contains(before.last!) && !after.hasPrefix(")") || weight > 2 && isAsked { runs.append(first..<end) }
        }
        for (index, letter) in row.letters.enumerated() {
            // The point of "1." is not one of them.
            let isMarker = start == nil && letter.text == "." && index > 0 && row.letters[index - 1].text.first?.isNumber == true && index + 1 < row.letters.count && row.letters[index + 1].text == " "
            if !isMarker, let count = dots[letter.text] {
                if start == nil { start = index }
                (end, weight) = (index + 1, weight + count)
            } else if !letter.text.allSatisfy(\.isWhitespace) || start == nil || index > end + 1 { close() }
        }
        close()
        return runs
    }

    /// So that what is written stands on the line.
    private func line(from left: Double, to right: Double, base: Double, size: Double) -> CGRect {
        let bottom = base - size * 0.38
        // Never over the words above.
        let above = rows.filter { $0.base > base + size * 0.5 && $0.base < base + size * 1.6 && $0.left < right && $0.right > left }.map { $0.base - $0.size * 0.22 }.min() ?? .infinity
        return CGRect(x: left, y: bottom, width: right - left, height: max(size, min(size * 1.45, above - bottom)))
    }

    private func dotted() -> [Blank] {
        var blanks: [Blank] = []
        for (index, row) in rows.enumerated() {
            let runs = Self.runs(row)
            guard !runs.isEmpty else { continue }
            let beside = rows.enumerated().filter { $0.offset != index && abs($0.element.base - row.base) < row.size * 0.3 }.map(\.element)
            // The contents of a book: a title, dots, a page.
            let after = row.letters[runs.last!.upperBound...], next = beside.filter { $0.left >= row.right - 1 }.min { $0.left < $1.left }
            let rest = (after.map(\.text).joined() + (after.allSatisfy { $0.text.allSatisfy(\.isWhitespace) } ? next?.text ?? "" : "")).trimmingCharacters(in: .whitespaces)
            if rest.wholeMatch(of: /\d{1,4}[a-z]?|[ivxlIVXL]{1,6}/) != nil, !after.contains(where: \.isNote), rows[index].letters[..<runs.last!.lowerBound].contains(where: { $0.text.first?.isLetter == true }) || !beside.isEmpty { continue }

            var parts: [Blank] = [], from = 0, strokes = 0
            for (count, run) in runs.enumerated() {
                let own = row.letters[from..<run.lowerBound], label = own.filter { !$0.isNote }.map(\.text).joined()
                var end = row.letters[run.upperBound - 1].right
                // "Địa chỉ: …" means the rest of the line.
                if row.letters[run.upperBound...].allSatisfy({ $0.text.allSatisfy(\.isWhitespace) }), end - row.letters[run.lowerBound].left < row.size * 3, label.trimmingCharacters(in: .whitespaces).hasSuffix(":") { end = max(end, room(after: row)) }
                let frame = line(from: row.letters[run.lowerBound].left, to: end, base: row.base, size: row.size)
                defer { from = run.upperBound }
                let between = label.trimmingCharacters(in: .whitespaces)
                if count > 0, let last = parts.last {
                    // "…/…/…" is one day, "…/…" the number of a letter, and
                    // "…(1)…" one thing to say.
                    strokes = between.wholeMatch(of: /[\/-]\s*(20|19)?/) == nil ? 0 : strokes + 1
                    if strokes == 2, parts.count > 1 {
                        parts[parts.count - 2].frame = parts[parts.count - 2].frame.union(frame)
                        parts[parts.count - 2].kind = .date
                        parts.removeLast()
                        continue
                    }
                    if strokes == 1 {
                        parts.append(Blank(frame: frame, label: last.label, base: row.base))
                        continue
                    }
                    if between.isEmpty || between.wholeMatch(of: /\(?\[?\d{1,2}\]?\)?/) != nil {
                        if frame.width > last.frame.width { parts[parts.count - 1].frame = frame }
                        continue
                    }
                }
                var name = Self.clean(label)
                if name.isEmpty, count == 0 { name = self.label(before: row, beside, blanks, frame) }
                parts.append(Blank(frame: frame, label: name, base: row.base))
            }
            // A line of signs below a title, for its looks.
            if parts.count == 1, runs[0].count > row.letters.count - 2, row.letters[runs[0].lowerBound].text == "_", isOrnament(parts[0].frame) { continue }
            for index in parts.indices where parts[index].kind == .text && Self.isDate(parts[index].label) && parts[index].frame.width > row.size * 3 { parts[index].kind = .date }
            blanks += parts
        }
        return blanks
    }

    /// How far one can write behind a line.
    private func room(after row: Row) -> Double {
        let beside: [Double] = rows.filter { abs($0.base - row.base) < row.size * 0.6 && $0.left > row.right - 1 }.map { $0.left - row.size * 0.5 }
        let walls: [Double] = layout.rules.filter { $0.isUpright && $0.start.x > row.right - 1 && min($0.start.y, $0.end.y) < row.base + 2 && max($0.start.y, $0.end.y) > row.base + 2 }.map { $0.start.x - 2 }
        return (beside + walls + [rows.map(\.right).max() ?? size.width]).min()!
    }

    /// Several lines below each other that end in a colon, with nothing
    /// behind it.
    private func open(_ grids: [CGRect]) -> [Blank] {
        let asking = rows.filter { row in
            let text = row.text.trimmingCharacters(in: .whitespaces)
            return text.hasSuffix(":") && text.count < 80 && text.firstMatch(of: /(?i)(sau|gồm|nhận|gửi|following):$/) == nil && !row.text.contains("☐") && room(after: row) - row.right > 90 && !grids.contains { $0.contains(CGPoint(x: row.right, y: row.base + 2)) }
        }
        func isNext(_ row: Row, _ other: Row) -> Bool {
            let step = row.base - other.base
            return step > row.size * 0.9 && step < row.size * 2.6 && abs(row.left - other.left) < row.size * 3 && !rows.contains { $0.base < row.base - 2 && $0.base > other.base + 2 && $0.left < row.right && $0.right > row.left }
        }
        var groups: [[Row]] = []
        for row in asking { if let index = groups.firstIndex(where: { isNext($0.last!, row) }) { groups[index].append(row) } else { groups.append([row]) } }
        // The title of a list asks for nothing itself.
        func isTitle(_ row: Row, _ next: Row) -> Bool { row.text.first?.isNumber == true && next.text.first.map("-–+•abc".contains) == true && !row.text.hasPrefix("-") }
        var found = groups.filter { $0.count > 2 }.flatMap { group in group.enumerated().filter { $0.offset == group.count - 1 || !isTitle($0.element, group[$0.offset + 1]) }.map(\.element) }
        // "Điện thoại:    Fax:"
        found += asking.filter { row in !found.contains { $0.base == row.base && $0.left == row.left } && found.contains { abs($0.base - row.base) < 2 } }
        return found.map { row in
            let label = Self.clean(row.text)
            return Blank(frame: line(from: row.right + row.size * 0.25, to: room(after: row), base: row.base, size: row.size), kind: Self.isDate(label) ? .date : .text, label: label, base: row.base)
        }
    }

    private func isOrnament(_ frame: CGRect) -> Bool {
        frame.width < size.width * 0.45 && rows.contains { $0.base > frame.midY && $0.base - frame.midY < $0.size * 2.2 && abs(($0.left + $0.right) / 2 - frame.midX) < 8 && $0.right - $0.left > frame.width * 0.8 }
    }

    /// For dots that begin a line: what stands to the left of them, what the
    /// line above asked for, or the words over them.
    private func label(before row: Row, _ beside: [Row], _ blanks: [Blank], _ frame: CGRect) -> String {
        if let left = beside.filter({ $0.right <= frame.minX + 1 && frame.minX - $0.right < 60 }).max(by: { $0.right < $1.right }), Self.runs(left).isEmpty { return Self.clean(left.text) }
        if let last = blanks.last(where: { $0.base.map { $0 > row.base + 1 && $0 - row.base < row.size * 2.6 } == true && $0.frame.minX < frame.maxX && $0.frame.maxX > frame.minX }), last.frame.maxX > frame.maxX - 40 { return last.label }
        guard let above = rows.last(where: { $0.base > row.base + 1 && $0.base - row.base < row.size * 2.2 && $0.left < frame.maxX && $0.right > frame.minX }), Self.runs(above).isEmpty else { return "" }
        return Self.clean(above.text)
    }

    // MARK: - Lines

    /// Drawn lines with nothing on them, after a word that asks for something.
    private func ruled(_ used: Set<Int>, _ grids: [CGRect], _ others: [Blank]) -> [Blank] {
        var blanks: [Blank] = []
        let levels = layout.rules.enumerated().filter { !used.contains($0.offset) && $0.element.isLevel && abs($0.element.end.x - $0.element.start.x) > 24 }.map(\.element).sorted { $0.start.y > $1.start.y }
        for rule in levels {
            let left = min(rule.start.x, rule.end.x), right = max(rule.start.x, rule.end.x), y = rule.start.y
            // Lines of a table that does not lie straight.
            guard !grids.contains(where: { $0.insetBy(dx: -6, dy: -6).contains(CGPoint(x: (left + right) / 2, y: y)) }) else { continue }
            guard !rows.contains(where: { row in row.base > y - 1 && row.base < y + row.size && row.letters.contains { $0.right > left + 3 && $0.left < right - 3 && !$0.text.allSatisfy(\.isWhitespace) } }) else { continue }
            let row = rows.filter { $0.base > y - 2 && $0.base < y + $0.size * 0.45 && $0.right < left + 4 && left - $0.right < $0.size * 2 }.max { $0.right < $1.right }
            if let row {
                let label = Self.clean(row.text)
                guard label.count(where: \.isLetter) > 1, label.count < 40 || row.text.trimmingCharacters(in: .whitespaces).hasSuffix(":") else { continue }
                blanks.append(Blank(frame: line(from: left, to: right, base: max(y + 1, row.base), size: row.size), kind: Self.isDate(label) ? .date : .text, label: label, base: row.base))
            } else if let last = (others + blanks).last(where: { blank in blank.base.map { $0 - y > 8 && $0 - y < 34 } == true && abs(blank.frame.maxX - right) < 6 && left <= blank.frame.minX + 4 }) {
                blanks.append(Blank(frame: line(from: left, to: right, base: y + 1.5, size: min(13, last.frame.height / 1.45)), label: last.label, base: y + 1.5))
            }
        }
        return blanks
    }

    // MARK: - Squares

    private func isEmpty(_ frame: CGRect) -> Bool {
        // Not all that is on a scan was recognised.
        if isScan, layout.picture?.isBlank(frame.insetBy(dx: min(5, frame.width / 4), dy: min(5, frame.height / 4))) == false { return false }
        return !rows.contains { row in row.base > frame.minY - row.size * 0.2 && row.base < frame.maxY && row.letters.contains { !$0.text.allSatisfy(\.isWhitespace) && ($0.left + $0.right) / 2 > frame.minX && ($0.left + $0.right) / 2 < frame.maxX } }
    }

    /// Small empty squares that stand alone, and those side by side for one
    /// letter each.
    private func squares(_ grids: [(frame: CGRect, table: StoryTable)], _ used: inout Set<Int>) -> (alone: [CGRect], combs: [Blank]) {
        let small = 5.0...24.0
        var found: [CGRect] = []
        for grid in grids where grid.table.rows.count == 2 && grid.table.cells.allSatisfy({ (7...26).contains($0.frame.width) && (8...30).contains($0.frame.height) && isEmpty($0.frame) }) { found += grid.table.cells.map(\.frame) }
        let rules = layout.rules.enumerated().filter { !used.contains($0.offset) && small.contains(max(abs($0.element.start.x - $0.element.end.x), abs($0.element.start.y - $0.element.end.y))) }
        let uprights = rules.filter(\.element.isUpright)
        for (index, level) in rules where level.isLevel {
            let left = min(level.start.x, level.end.x), right = max(level.start.x, level.end.x), y = level.start.y
            func side(_ x: Double) -> Int? { uprights.first { abs($0.element.start.x - x) < 1.5 && abs(min($0.element.start.y, $0.element.end.y) - y) < 1.5 }?.offset }
            guard let first = side(left), let second = side(right), first != second else { continue }
            let height = abs(layout.rules[first].start.y - layout.rules[first].end.y), frame = CGRect(x: left, y: y, width: right - left, height: height)
            guard height > 5, abs(height - frame.width) < 0.35 * max(height, frame.width), isEmpty(frame), !found.contains(where: { $0.intersection(frame).area > frame.area * 0.5 }) else { continue }
            used.formUnion([index, first, second])
            found.append(frame)
        }
        // The same signs in a font, or made of brackets.
        for row in rows {
            for (index, letter) in row.letters.enumerated() where letter.text == "[" {
                let rest = row.letters[(index + 1)...].drop { $0.text.allSatisfy(\.isWhitespace) }
                if let end = rest.first, end.text == "]", end.right - letter.left < row.size * 2 { found.append(CGRect(x: letter.left, y: row.base - row.size * 0.2, width: end.right - letter.left, height: row.size)) }
            }
            for letter in row.letters where letter.text == "☐" {
                let side = min(max(6, letter.right - letter.left), row.size), middle = (letter.left + letter.right) / 2
                found.append(CGRect(x: middle - side / 2, y: row.base + row.size * 0.33 - side / 2, width: side, height: side))
            }
        }
        found.sort { abs($0.midY - $1.midY) < 3 ? $0.minX < $1.minX : $0.midY > $1.midY }
        var groups: [[CGRect]] = []
        for frame in found {
            if let last = groups.last?.last, abs(last.midY - frame.midY) < 3, abs(last.width - frame.width) < 2.5, frame.minX - last.maxX < frame.width * 0.45 { groups[groups.count - 1].append(frame) } else { groups.append([frame]) }
        }
        let combs = groups.filter { $0.count > 1 }.map { group -> Blank in
            let frame = group.reduce(group[0]) { $0.union($1) }
            return Blank(frame: frame, kind: .cells(group.count), label: label(left: frame) ?? "", base: frame.minY)
        }
        return (groups.filter { $0.count == 1 }.map { $0[0] }, combs)
    }

    /// The words up to `frame` in its line, from the last thing to fill in on.
    private func label(left frame: CGRect) -> String? {
        rows.filter { $0.base > frame.minY - $0.size * 0.3 && $0.base < frame.maxY }.map { row -> (text: String, end: Double) in
            let letters = row.letters.filter { $0.right < frame.minX + 2 }, start = letters.lastIndex { $0.text == "☐" || Self.dots[$0.text] != nil && letters.count > 3 && Self.dots[$0.text]! > 1 }.map { $0 + 1 } ?? 0
            return (Self.clean(letters[start...].filter { !$0.isNote }.map(\.text).joined()), letters.last?.right ?? 0)
        }.filter { !$0.text.isEmpty && frame.minX - $0.end < 90 }.max { $0.end < $1.end }?.text
    }

    private func label(right frame: CGRect) -> String? {
        rows.filter { $0.base > frame.minY - $0.size * 0.3 && $0.base < frame.maxY }.map { row -> (text: String, start: Double) in
            let letters = row.letters.filter { $0.left > frame.maxX - 2 }, end = letters.firstIndex { $0.text == "☐" } ?? letters.count
            return (Self.clean(letters[..<end].filter { !$0.isNote }.map(\.text).joined()), letters.first?.left ?? .infinity)
        }.filter { !$0.text.isEmpty && $0.start - frame.maxX < 24 }.min { $0.start < $1.start }?.text
    }

    private func ticks(_ squares: [CGRect]) -> [Blank] {
        // In one line, all have their words on the same side.
        var lines: [[CGRect]] = []
        for square in squares { if let last = lines.last?.last, abs(last.midY - square.midY) < 3 { lines[lines.count - 1].append(square) } else { lines.append([square]) } }
        return lines.flatMap { line -> [Blank] in
            let isAfter = label(left: line[0]) != nil && (label(right: line[line.count - 1]) == nil || line.count > 1 && label(right: line[0]) == nil)
            let blanks = line.compactMap { square in (isAfter ? label(left: square) : label(right: square) ?? label(left: square)).map { Blank(frame: square, kind: .check, label: $0, base: square.minY) } }
            // Yes or no, he or she: only one of the two. The first may follow
            // what is asked: "Giới tính: Nam ☐ Nữ ☐".
            guard blanks.count == 2 else { return blanks }
            let first = blanks[0].label.split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }, words = [first.last ?? "", blanks[1].label]
            let pairs = [["nam", "nữ"], ["có", "không"], ["đạt", "không đạt"], ["yes", "no"], ["male", "female"]], own = words.map { $0.lowercased() }
            guard pairs.contains(where: { $0 == own || $0.reversed() == own }) else { return blanks }
            let group = first.count > 1 ? first.dropLast().joined(separator: " ") : (isAfter ? nil : label(left: line[0])) ?? words.joined(separator: "/")
            return zip(blanks, words).map { blank, word in
                var blank = blank
                (blank.kind, blank.label, blank.group) = (.radio(value: word), word, group)
                return blank
            }
        }
    }

    // MARK: - Tables

    /// The space between the boxes of a drawing.
    private func isDrawn(_ frame: CGRect) -> Bool {
        layout.page.curves.contains { $0.area < size.width * size.height * 0.3 && $0.intersection(frame).width > 4 && $0.intersection(frame).height > 4 }
    }

    /// Empty cells of tables that say what goes into them.
    private func cells(_ tables: [StoryTable]) -> [Blank] {
        tables.flatMap { table -> [Blank] in
            let inner = table.cells.flatMap(\.items).compactMap { item -> StoryTable? in if case .table(let inner) = item.content { inner } else { nil } }
            func words(_ frame: CGRect) -> String {
                Self.clean(rows.filter { $0.base > frame.minY - 1 && $0.base < frame.maxY - 1 }.map { row in row.letters.filter { !$0.isNote && ($0.left + $0.right) / 2 > frame.minX && ($0.left + $0.right) / 2 < frame.maxX }.map(\.text).joined() }.joined(separator: " "))
            }
            let texts = table.cells.map { words($0.frame) }, empty = table.cells.indices.filter { texts[$0].isEmpty && isEmpty(table.cells[$0].frame) && table.cells[$0].items.isEmpty && !isDrawn(table.cells[$0].frame) && table.cells[$0].frame.height > 9 && table.cells[$0].frame.width > (isScan ? 24 : 14) }
            // Below its heading, a column to fill in has nothing yet. One with
            // a gap here and there belongs to a table that is finished.
            func isWord(_ index: Int) -> Bool { texts[index].count { $0.isLetter } > 1 && texts[index].wholeMatch(of: /[IVX]+/) == nil }
            let open = (0..<table.columns.count - 1).filter { column in
                let own = table.cells.indices.filter { table.cells[$0].column == column && table.cells[$0].columns == 1 }.sorted { table.cells[$0].row < table.cells[$1].row }
                let below = own.drop { !texts[$0].isEmpty || isScan && !isEmpty(table.cells[$0].frame) }
                return below.count * 3 > own.count && below.allSatisfy { texts[$0].isEmpty && (!isScan || isEmpty(table.cells[$0].frame)) }
            }
            let headings = open.compactMap { column in table.cells.indices.first { table.cells[$0].column == column && isWord($0) }.map { texts[$0].lowercased() } }
            // A long table that only wants its reasons is finished as well.
            guard open.count > 1 || !open.isEmpty && table.columns.count < 5, headings.isEmpty || headings.contains(where: { !$0.hasPrefix("ghi chú") && $0 != "note" && $0 != "notes" }) else { return cells(inner) }
            var blanks: [Blank] = [], labels: [Int: String] = [:]
            for index in empty where open.contains(table.cells[index].column) {
                let cell = table.cells[index]
                let left = table.cells.indices.filter { table.cells[$0].row <= cell.row && table.cells[$0].row + table.cells[$0].rows > cell.row && table.cells[$0].column < cell.column && isWord($0) }.sorted { table.cells[$0].column < table.cells[$1].column }
                let above = table.cells.indices.last { table.cells[$0].column <= cell.column && table.cells[$0].column + table.cells[$0].columns > cell.column && table.cells[$0].row < cell.row && isWord($0) }
                // A row that goes on from the page before has no number.
                if let above, texts[above].wholeMatch(of: /(?i)s?tt|số tt|no\.?/) != nil, table.cells.indices.contains(where: { table.cells[$0].row == cell.row && isWord($0) }) { continue }
                let own = [above == nil ? left.last : left.first, above].compactMap { $0.map { texts[$0] } }.joined(separator: " – ")
                let label = own.isEmpty ? labels[cell.column] ?? "" : own
                guard !label.isEmpty else { continue }
                labels[cell.column] = label
                let frame = cell.frame.insetBy(dx: 2, dy: 1.5)
                blanks.append(Blank(frame: frame, kind: Self.isDate(label) ? .date : frame.height > 34 && frame.width > 90 ? .paragraph : .text, label: label))
            }
            return blanks + cells(inner)
        }
    }

    // MARK: - Words

    private static func isDate(_ label: String) -> Bool {
        label.firstMatch(of: /(?i)(ngày,? ?(tháng,? ?năm )?(sinh|cấp|hết hạn|bắt đầu|kết thúc|nộp|vào|ký|nhận)|sinh ngày|cấp ngày|ngày, ?tháng, ?năm( sinh)?|date of (birth|issue|expiry)|birth ?date|^(ngày|date))$/) != nil && label.lowercased() != "ngày"
    }

    /// Without the number of a list, notes in brackets and what ends it.
    private static func clean(_ text: String) -> String {
        var text = text.filter { !"☐\u{FFFD}".contains($0) }.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while let marker = PageLayout.marker(in: text), marker.first?.isLetter != true || marker.count < 4 { text = String(text.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces) }
        // Behind dots that were too few to write on.
        if let last = text.split(separator: /…|\.{2,}/).last, last.contains(where: \.isLetter) { text = last.trimmingCharacters(in: .whitespaces) }
        let bare = text.replacing(/\s*[(\[][^()\[\]]*[)\]]?\s*[:.]?$/, with: "")
        if bare.contains(where: \.isLetter) { text = bare }
        text = text.replacing(/(ngày|tháng|năm)\s*\d+$/) { $0.1 }
        return text.trimmingCharacters(in: CharacterSet(charactersIn: " :;,.…_-–—/\\*+|\"“”'()[]"))
    }

    /// As the name of a field: the last words of a sentence that leads there.
    private static func short(_ label: String) -> String {
        guard label.count > 50 else { return label }
        let last = label.split(whereSeparator: { ",;:.".contains($0) }).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? label
        let words = (last.count > 5 ? last : label).split(separator: " ")
        var name = ""
        for word in words.reversed() {
            guard name.count + word.count < 50 else { break }
            name = word + (name.isEmpty ? "" : " " + name)
        }
        return name.isEmpty ? String(label.prefix(50)) : name
    }

    // MARK: - Boxes drawn by hand

    /// Names for boxes someone put somewhere, by their `id`.
    static func names(for boxes: [FormBox], in document: CGPDFDocument) -> [String: String] {
        var names: [String: String] = [:]
        for (number, boxes) in Dictionary(grouping: boxes, by: \.page) {
            guard let page = document.page(at: number) else { continue }
            let finder = BlankFinder(page)
            for box in boxes {
                let frame = CGRect(x: box.frame.minX * finder.size.width, y: box.frame.minY * finder.size.height, width: box.frame.width * finder.size.width, height: box.frame.height * finder.size.height)
                let above = finder.rows.last { $0.base > frame.maxY - 2 && $0.base < frame.maxY + $0.size * 2 && $0.left < frame.maxX && $0.right > frame.minX }.map { clean($0.text) }
                let name = box.kind == .check ? finder.label(right: frame) ?? finder.label(left: frame) : finder.label(left: frame) ?? above
                names[box.id] = short(name ?? "")
            }
        }
        return names
    }
}
