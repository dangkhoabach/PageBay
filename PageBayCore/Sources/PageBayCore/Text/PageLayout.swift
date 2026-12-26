import CoreGraphics
import Foundation

/// The letters of a page as lines and paragraphs. All measures are along and
/// across the direction of the text, which for most of it are x and y.
struct PageLayout {
    struct Line {
        /// In the order one reads them, spaces and hidden doubles included.
        var glyphs: [Int]
        var left: Double
        var right: Double
        var base: Double
        /// Of most of its letters.
        var size: Double
        var isBold: Bool
        var isHidden: Bool
        /// Seen in the picture of a scan; elsewhere the font says it.
        var isItalic = false
        var top: Double { base + size * 0.78 }
        var bottom: Double { base - size * 0.24 }
        var middle: Double { (left + right) / 2 }
        var width: Double { right - left }
    }

    enum Alignment: String, Codable, Sendable { case left, center, right, justified }

    struct Paragraph {
        var lines: [Line]
        /// Degrees against the clock.
        var angle: Double
        var alignment: Alignment
        /// Where its lines may begin and end; the first one starts further in
        /// by `indent`, or further out when that is negative.
        var left: Double
        var right: Double
        var indent: Double
        /// From one line to the next.
        var leading: Double
        /// Of the group of paragraphs it stands among.
        var group: Int
        var top: Double { lines[0].top }
        var bottom: Double { lines[lines.count - 1].bottom }
    }

    let page: PageGlyphs
    private(set) var paragraphs: [Paragraph] = []
    private(set) var underlined: Set<Int> = []
    /// Rules that underline text, and which letters.
    private(set) var underlines: [Int: [Int]] = [:]
    /// Letters after which one reads a space the file does not have.
    private(set) var spaceAfter: Set<Int> = []
    /// Letters drawn a second time to look bold, with the first one.
    private(set) var doubles: [Int: Int] = [:]
    /// Of most words of a scan.
    private(set) var scanSize = 12.0
    /// nil where too few lines tell.
    private(set) var scanFont: String?
    private let knownFont: String?
    /// Lines the page draws, and then those in the picture of a scan.
    let rules: [Rule]

    /// Only of a page with words that one does not see.
    let picture: ScanPicture?

    /// The font of a scan is better told by more than one page of it. A page
    /// whose text lies on its side can be turned to read it.
    init(_ source: CGPDFPage, scanFont: String? = nil, isTurned: Bool = false) {
        let own = PageGlyphs(source)
        page = isTurned && own.quarter != 0 ? PageGlyphs(source, turnedBy: own.quarter) : own
        picture = page.pictures.isEmpty || !page.glyphs.contains(where: \.isHidden) ? nil : ScanPicture(source, size: page.size, transform: page.transform)
        knownFont = scanFont
        rules = page.rules + (page.isScan ? picture?.rules ?? [] : [])
        var groups: [Int: [Int]] = [:]
        for (index, glyph) in page.glyphs.enumerated() where glyph.size > 0.5 && glyph.size.isFinite {
            groups[Int((glyph.angle / 3).rounded()) * 3, default: []].append(index)
        }
        var count = 0
        for (angle, glyphs) in groups.sorted(by: { ($0.value.count, $1.key) > ($1.value.count, $0.key) }) {
            let turn = CGAffineTransform(rotationAngle: -Double(angle) * .pi / 180)
            let lines = lines(of: glyphs, turn)
            for group in Self.stacked(lines, rules: Self.turned(rules.indices.filter { underlines[$0] == nil }.map { rules[$0] }, turn)) {
                paragraphs += Self.paragraphs(in: group, angle: Double(angle), group: count) { firstWord(of: $0, turn) } goesOn: { goesOn(from: $0, to: $1) } changesWeight: { changesWeight($0, $1) } startsList: { startsList($0) } ends: { endsSentence($0) }
                count += 1
            }
        }
        widen()
    }

    // MARK: - Lines

    private static func turned(_ rules: [Rule], _ turn: CGAffineTransform) -> [Rule] {
        rules.map { rule in
            var rule = rule
            (rule.start, rule.end) = (rule.start.applying(turn), rule.end.applying(turn))
            return rule
        }
    }

    private mutating func lines(of indices: [Int], _ turn: CGAffineTransform) -> [Line] {
        struct Chunk { var glyphs: [Int], left: Double, right: Double, base: Double, size: Double }
        let glyphs = page.glyphs
        func place(_ index: Int) -> (start: Double, end: Double, base: Double) {
            let start = glyphs[index].origin.applying(turn), end = glyphs[index].end.applying(turn)
            return (start.x, max(start.x, end.x), start.y - glyphs[index].rise)
        }
        // A letter close to its double is there to make it bold.
        var seen: [String: [Int]] = [:]
        for index in indices where !glyphs[index].text.allSatisfy(\.isWhitespace) {
            let glyph = glyphs[index], key = "\(glyph.text)|\(Int(glyph.origin.x / 40))|\(Int(glyph.origin.y / 40))"
            if let first = seen[key]?.first(where: { abs(glyphs[$0].origin.x - glyph.origin.x) + abs(glyphs[$0].origin.y - glyph.origin.y) < glyph.size * 0.12 }) { doubles[index] = first } else { seen[key, default: []].append(index) }
        }

        var chunks: [Chunk] = []
        for index in indices {
            let glyph = glyphs[index], (start, end, base) = place(index)
            if var last = chunks.last, abs(last.base - base) < 0.2 * max(last.size, glyph.size), abs(last.size - glyph.size) < 0.3 * max(last.size, glyph.size), start > last.right - 0.5 * glyph.size || doubles[index] != nil, start < last.right + 1.2 * glyph.size {
                last.glyphs.append(index)
                last.right = max(last.right, end)
                chunks[chunks.count - 1] = last
            } else { chunks.append(Chunk(glyphs: [index], left: start, right: end, base: base, size: glyph.size)) }
        }

        // Raised and lowered figures belong to the line they stand at.
        let order = chunks.indices.sorted { chunks[$0].size > chunks[$1].size }
        var rows: [(base: Double, size: Double, chunks: [Int])] = []
        for index in order {
            let chunk = chunks[index]
            let fitting = rows.indices.filter { row in
                let (base, size) = (rows[row].base, rows[row].size)
                if abs(base - chunk.base) < 0.2 * chunk.size { return true }
                guard chunk.size < size * 0.85, chunk.base > base - size * 0.35, chunk.base < base + size * 0.65,
                      !rows[row].chunks.contains(where: { min(chunk.right, chunks[$0].right) - max(chunk.left, chunks[$0].left) > chunk.size * 0.6 }) else { return false }
                return rows[row].chunks.contains { chunk.left < chunks[$0].right + size * 0.35 && chunk.right > chunks[$0].left - size * 0.35 && chunks[$0].size > chunk.size * 1.15 }
            }
            if let row = fitting.min(by: { abs(rows[$0].base - chunk.base) < abs(rows[$1].base - chunk.base) }) { rows[row].chunks.append(index) } else { rows.append((chunk.base, chunk.size, [index])) }
        }

        let reach: Double = picture == nil ? 1 : 6
        let upright = Self.turned(rules, turn).filter { abs($0.start.x - $0.end.x) < 1 && abs($0.start.y - $0.end.y) > 4 }
        var lines: [Line] = []
        for row in rows {
            let sorted = row.chunks.sorted { chunks[$0].left < chunks[$1].left }.flatMap { chunks[$0].glyphs }
            // By place, but never a double before its letter.
            let ordered = sorted.enumerated().sorted { (place($0.element).start, $0.offset) < (place($1.element).start, $1.offset) }.map(\.element)
            var current: [Int] = [], right = -Double.infinity, hasSpace = false, last: Int?
            func close() {
                let visible = current.filter { !glyphs[$0].text.allSatisfy(\.isWhitespace) }
                guard let first = visible.first else { return }
                let shown = visible.filter { doubles[$0] == nil }
                var sizes: [Double: Int] = [:]
                for index in shown { sizes[(glyphs[index].size * 4).rounded() / 4, default: 0] += 1 }
                let size = sizes.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key ?? glyphs[first].size
                let bold = shown.count { page.fonts[glyphs[$0].font].isBold }
                lines.append(Line(glyphs: current, left: place(first).start, right: visible.map { place($0).end }.max()!, base: shown.filter { abs(glyphs[$0].size - size) < 0.5 }.first.map { place($0).base } ?? row.base,
                                  size: size, isBold: bold * 2 > shown.count || visible.count - shown.count > shown.count / 2, isHidden: shown.allSatisfy { glyphs[$0].isHidden }))
            }
            for index in ordered {
                let glyph = glyphs[index], (start, end, base) = place(index)
                if glyph.text.allSatisfy(\.isWhitespace) {
                    if !current.isEmpty { current.append(index) }
                    hasSpace = hasSpace || !glyph.text.isEmpty
                    continue
                }
                // Two pieces of a scan may reach a little over the line between
                // their cells.
                let isPiece = hasSpace && last.map { picture != nil && glyphs[$0].command != glyph.command } ?? false
                if let last, start - right > (isPiece ? -8 : 0) {
                    let gap = start - right, size = min(glyph.size, glyphs[last].size)
                    let isApart = gap > size * (hasSpace ? 2.4 : 1.3) || (isPiece || gap > 0.2 * size) && upright.contains { rule in
                        rule.start.x > right - reach && rule.start.x < start + reach && min(rule.start.y, rule.end.y) < base + size * 0.5 && max(rule.start.y, rule.end.y) > base + size * 0.2
                    }
                    if isApart {
                        close()
                        current = []
                    } else if !hasSpace, gap > size * 0.17 { spaceAfter.insert(last) }
                }
                current.append(index)
                right = current.count == 1 ? end : max(right, end)
                if doubles[index] == nil { last = index }
                hasSpace = false
            }
            close()
        }
        underline(&lines, turn)
        measureScan(&lines, isLevel: turn.b == 0)
        return lines.sorted { ($0.base, $1.left) > ($1.base, $0.left) }
    }

    /// The words of a scan say nothing about their font, and boxes around
    /// them are as high as their accents. Most papers are in Times, and the
    /// size follows from how long the lines are.
    private mutating func measureScan(_ lines: inout [Line], isLevel: Bool) {
        let scanned = lines.indices.filter { lines[$0].isHidden }
        guard !scanned.isEmpty else { return }
        let words = lines.map { text(of: $0).trimmingCharacters(in: .whitespaces) }
        func size(_ index: Int, _ font: String) -> Double {
            let width = Typesetter.width(of: words[index], font, 100)
            return width > 0 ? lines[index].width / width * 100 : lines[index].size
        }
        /// The lines close above and below.
        let near = Dictionary(uniqueKeysWithValues: scanned.map { index in
            (index, scanned.filter { other in
                let step = abs(lines[other].base - lines[index].base), size = max(lines[other].size, lines[index].size)
                return step > 0.5 * size && step < 2 * size && min(lines[other].right, lines[index].right) > max(lines[other].left, lines[index].left)
            })
        })
        // Gaps are wider in a line that fills its room.
        let filled = Set(scanned.filter { index in near[index]!.contains { abs(lines[$0].right - lines[index].right) < 4 } })
        func isBody(_ index: Int) -> Bool { filled.contains(index) || near[index]!.contains { filled.contains($0) && abs(lines[$0].left - lines[index].left) < 4 } }
        let loose = scanned.filter { !filled.contains($0) && words[$0].count > 14 }
        func middle(_ values: [Double], _ share: Double = 0.5) -> Double { values.sorted()[Int(Double(values.count - 1) * share)] }
        /// Of most of the text, not of most lines: those of a list are short.
        func size(of indices: [Int], _ share: Double) -> Double {
            let order = indices.sorted { sizes[$0]! < sizes[$1]! }, whole = order.reduce(0) { $0 + lines[$1].width }
            var seen = 0.0
            return sizes[order.first { seen += lines[$0].width; return seen >= whole * share } ?? order[0]]!
        }
        // In the right font, the lines agree on their size.
        let times = (plain: "TimesNewRomanPSMT", bold: "TimesNewRomanPS-BoldMT")
        scanFont = knownFont
        if scanFont == nil, loose.count > 5 {
            func spread(_ font: String) -> Double {
                let sizes = loose.map { size($0, font) }, usual = middle(sizes)
                return middle(sizes.map { abs($0 / usual - 1) })
            }
            scanFont = spread("ArialMT") < spread(times.plain) * 0.7 ? "Arial" : "Times New Roman"
        }
        let faces = scanFont == "Arial" ? (plain: "ArialMT", bold: "Arial-BoldMT") : times
        var sizes = Dictionary(uniqueKeysWithValues: scanned.map { ($0, size($0, faces.plain)) })
        // Filled lines come out a little too large, but tell which of the
        // others are the same text.
        let rough = size(of: scanned, 0.5), alike = loose.filter { (0.85...1.03).contains(sizes[$0]! / rough) }
        scanSize = ((alike.count > 1 ? size(of: alike, 0.5) : size(of: scanned, scanned.count > 5 ? 0.25 : 0.5)) * 2).rounded() / 2
        if isLevel, let picture {
            var strokes: [Int: Double] = [:]
            for index in scanned {
                let line = lines[index]
                lines[index].base += picture.lift(line.left, line.right, base: line.base, size: sizes[index]!)
                lines[index].isItalic = picture.isItalic(line.left, line.right, base: lines[index].base, size: sizes[index]!)
                strokes[index] = picture.stroke(line.left, line.right, base: lines[index].base, size: sizes[index]!)
            }
            // As thick as in most lines of the page.
            let byStroke = strokes.sorted { $0.value < $1.value }, whole = byStroke.reduce(0) { $0 + lines[$1.key].width }
            var seen = 0.0
            let usual = byStroke.first { seen += lines[$0.key].width; return seen >= whole * 0.4 }?.value ?? 0
            func isThick(_ index: Int, _ share: Double) -> Bool { usual > 0 && strokes[index]! > usual * share }
            for index in scanned { lines[index].isBold = isThick(index, words[index].count > 14 ? 1.22 : 1.3) }
            // A few letters do not tell; they look like the lines around them.
            for index in scanned where words[index].count < 8 {
                let around = near[index]!.filter { words[$0].count > 7 }
                lines[index].isBold = around.isEmpty ? words[index].count > 2 && isThick(index, 1.45) : around.count { lines[$0].isBold } * 2 > around.count
            }
            // A sentence does not change its look at the end of a line.
            var run: [Int] = []
            func settle() {
                let whole = run.reduce(0) { $0 + lines[$1].width }
                let isBold = run.reduce(0) { $0 + (lines[$1].isBold ? lines[$1].width : 0) } * 2 > whole, isItalic = run.reduce(0) { $0 + (lines[$1].isItalic ? lines[$1].width : 0) } * 2 > whole
                for index in run { (lines[index].isBold, lines[index].isItalic) = (isBold, isItalic) }
            }
            for index in scanned.sorted(by: { (lines[$0].base, -lines[$0].left) > (lines[$1].base, -lines[$1].left) }) {
                if let last = run.last, near[index]!.contains(last), abs(lines[last].left - lines[index].left) < 4 * scanSize, goesOn(from: lines[last], to: lines[index]) { run.append(index) } else {
                    settle()
                    run = [index]
                }
            }
            settle()
            for index in scanned where lines[index].isBold { sizes[index] = size(index, faces.bold) }
        }
        for index in scanned {
            // The box around a few letters is hardly as exact as that.
            let share = sizes[index]! / scanSize, count = words[index].count
            let isUsual = abs(share - 1) < (count > 20 ? 0.05 : count > 10 ? 0.1 : count > 3 ? 0.25 : 1) || share > 0.88 && share < 1.5 && isBody(index)
            lines[index].size = isUsual ? scanSize : (sizes[index]! * 2).rounded() / 2
        }
    }

    private mutating func underline(_ lines: inout [Line], _ turn: CGAffineTransform) {
        for (number, rule) in Self.turned(rules, turn).enumerated() where abs(rule.start.y - rule.end.y) < 0.5 {
            let left = min(rule.start.x, rule.end.x), right = max(rule.start.x, rule.end.x), y = rule.start.y
            for line in lines where y < line.base - line.size * 0.03 && y > line.base - line.size * 0.24 && left > line.left - 2.5 && right < line.right + line.size * 0.6 && rule.width < line.size * 0.15 {
                let under = line.glyphs.filter { index in
                    let start = page.glyphs[index].origin.applying(turn).x, end = page.glyphs[index].end.applying(turn).x
                    return (start + end) / 2 > left - 0.5 && (start + end) / 2 < right + 0.5
                }
                guard !under.isEmpty else { continue }
                underlined.formUnion(under)
                underlines[number, default: []] += under
            }
        }
    }

    // MARK: - Groups

    /// Lines that stand below each other, each group from top to bottom.
    private static func stacked(_ lines: [Line], rules: [Rule]) -> [[Line]] {
        var groups: [[Line]] = [], isOpen: [Bool] = []
        let level = rules.filter { abs($0.start.y - $0.end.y) < 0.5 && abs($0.start.x - $0.end.x) > 8 }
        func overlap(_ a: Line, _ b: Line) -> Double { min(a.right, b.right) - max(a.left, b.left) }
        for (index, line) in lines.enumerated() {
            let above = groups.indices.filter { group in
                guard isOpen[group], let last = groups[group].last, last.isHidden == line.isHidden else { return false }
                let step = last.base - line.base
                guard step > 0.6 * min(line.size, last.size), step < 2.3 * max(line.size, last.size), overlap(last, line) > min(2, line.width / 2) else { return false }
                return !level.contains { rule in
                    rule.start.y < last.base - last.size * (line.isHidden ? -0.15 : 0.1) && rule.start.y > line.base + line.size * (line.isHidden ? 0.3 : 0.5)
                        && min(rule.start.x, rule.end.x) < max(last.left, line.left) + 2 && max(rule.start.x, rule.end.x) > min(last.right, line.right) - 2
                }
            }
            // Below two groups at once, or beside another line below the same
            // one: something new begins.
            let sameRow = lines.indices.filter { $0 != index && abs(lines[$0].base - line.base) < 0.3 * line.size }
            if above.count == 1, let last = groups[above[0]].last {
                if sameRow.contains(where: { overlap(lines[$0], last) > 2 }) {
                    groups.append([line])
                    isOpen.append(true)
                } else { groups[above[0]].append(line) }
            } else {
                above.forEach { isOpen[$0] = false }
                groups.append([line])
                isOpen.append(true)
            }
        }
        return groups
    }

    private func firstWord(of line: Line, _ turn: CGAffineTransform) -> Double {
        // A row of dots to write on may end anywhere.
        guard text(of: line).contains(where: { !".…_ ".contains($0) }) else { return 0 }
        var width = 0.0
        for index in line.glyphs {
            if page.glyphs[index].text.allSatisfy(\.isWhitespace) { break }
            width = page.glyphs[index].end.applying(turn).x - line.left
            if spaceAfter.contains(index) { break }
        }
        return width
    }

    func text(of line: Line) -> String {
        var text = ""
        for index in line.glyphs where doubles[index] == nil {
            text += page.glyphs[index].text
            if spaceAfter.contains(index) { text += " " }
        }
        return text
    }

    /// "1.", "a)", "-", "IV.", "Điều 5." at the start of a line.
    static func marker(in text: String) -> String? {
        text.prefixMatch(of: /(?:[-–—•●○▪■◦*+·]|\(?(?:\d{1,3}(?:\.\d{1,3}){0,4}|[a-zđA-ZĐ]|[ivxlIVXL]{1,6})[.)]|(?:Điều|Chương|Mục|Phần|Khoản|Phụ lục) [\dIVXL]+[.:]?)(?=\s|$)/).map { String($0.0) }
    }

    private func startsList(_ line: Line) -> Bool { Self.marker(in: text(of: line).trimmingCharacters(in: .whitespaces)) != nil }

    /// In the middle of a sentence, or of a title in capitals.
    private func goesOn(from above: Line, to line: Line) -> Bool {
        guard !endsSentence(above), !startsList(line) else { return false }
        let first = text(of: above), second = text(of: line)
        func isTitle(_ text: String) -> Bool { text.count { $0.isLetter } > 9 && !text.contains(where: \.isLowercase) }
        return second.first { !$0.isWhitespace }?.isLowercase == true || abs(above.middle - line.middle) < 5 && isTitle(first) && isTitle(second) && Self.marker(in: first.trimmingCharacters(in: .whitespaces)) == nil
    }

    /// A heading and the text below it: bold up to the end of a line.
    private func changesWeight(_ above: Line, _ line: Line) -> Bool {
        func isBold(_ index: Int?) -> Bool { index.map { page.fonts[page.glyphs[$0].font].isBold || page.glyphs[$0].outline > 0 } ?? false }
        func isWord(_ index: Int) -> Bool { !page.glyphs[index].text.allSatisfy(\.isWhitespace) }
        return isBold(above.glyphs.last(where: isWord)) != isBold(line.glyphs.first(where: isWord))
    }

    private func endsSentence(_ line: Line) -> Bool {
        text(of: line).last { !$0.isWhitespace }.map { ".;:!?…”\"".contains($0) } ?? true
    }

    private static func paragraphs(in lines: [Line], angle: Double, group: Int, firstWord: (Line) -> Double, goesOn: (Line, Line) -> Bool, changesWeight: (Line, Line) -> Bool, startsList: (Line) -> Bool, ends: (Line) -> Bool) -> [Paragraph] {
        let left = lines.map(\.left).min()!, right = lines.map(\.right).max()!
        // The side most lines begin at.
        let body = lines.map { line in (line.left, lines.count { abs($0.left - line.left) < 1.5 }) }.max { ($0.1, -$0.0) < ($1.1, -$1.0) }!.0
        let steps = zip(lines, lines.dropFirst()).map { $0.base - $1.base }.sorted(), usual = steps.isEmpty ? 0 : steps[(steps.count - 1) / 2]
        let isCentered = lines.count > 1 && (right - left) > 0 && lines.allSatisfy { abs($0.middle - (left + right) / 2) < (lines[0].isHidden ? 5 : 2.5) } && lines.contains { $0.left - left > 4 }

        // What a scan shows is never quite even.
        let slack = lines[0].isHidden ? 4 : 1.5
        // Lines of their own, one of which is the longest.
        let isRagged = lines[0].isHidden && lines.count { $0.right > right - 5 } == 1
        var parts: [[Line]] = []
        for (index, line) in lines.enumerated() {
            guard index > 0, let above = parts.last?.last else {
                parts.append([line])
                continue
            }
            let step = above.base - line.base, size = max(line.size, above.size)
            let room = (isCentered ? right - left - above.width : right - above.right) - line.size * (lines[0].isHidden ? 0.5 : 0.25)
            let isNew = abs(line.size - above.size) > 0.05 * size || step > max(usual * 1.22, usual + slack) || lines.count == 2 && step > 1.9 * size
                || (firstWord(line) < room || isRagged && above.right == right && ends(above)) && !goesOn(above, line)
                || !isCentered && line.left - body > 0.8 * line.size && abs(line.left - above.left) > 0.8 * line.size
                // Further in than the text or the line above, after a sentence.
                || !isCentered && line.left - min(body, startsList(above) ? body : above.left) > 0.8 * line.size && ends(above)
                || startsList(line) && (ends(above) || abs(line.left - above.left) > slack || abs(line.left - body) > slack)
                || line.isBold != above.isBold && (ends(above) || changesWeight(above, line))
            if isNew { parts.append([line]) } else { parts[parts.count - 1].append(line) }
        }
        let made = parts.map { part -> Paragraph in
            var steps = zip(part, part.dropFirst()).map { $0.base - $1.base }.sorted()
            if steps.isEmpty { steps = [usual > 0 && usual < part[0].size * 1.9 ? usual : part[0].size * 1.2] }
            let rest = part.dropFirst(), restLeft = rest.map(\.left).min() ?? part[0].left
            let isLeftEven = rest.allSatisfy { abs($0.left - restLeft) < slack }, isRightEven = part.dropLast().allSatisfy { abs($0.right - right) < slack * 1.5 }
            let isMiddleEven = part.allSatisfy { abs($0.middle - part[0].middle) < slack * 1.3 }
            let alignment: Alignment = if isCentered { .center } else if part.count == 1 { .left }
            else if isMiddleEven, part.contains(where: { abs($0.left - part[0].left) > slack * 2 }) { .center }
            else if isLeftEven, isRightEven { .justified } else if !isLeftEven, part.allSatisfy({ abs($0.right - part[0].right) < slack }) { .right } else { .left }
            return Paragraph(lines: part, angle: angle, alignment: alignment, left: rest.isEmpty ? min(part[0].left, body) : min(restLeft, alignment == .center ? left : restLeft), right: max(right, part.map(\.right).max()!),
                             indent: 0, leading: steps[(steps.count - 1) / 2], group: group)
        }
        let isJustified = made.contains { $0.alignment == .justified && $0.lines.count > 2 } || made.count { $0.alignment == .justified } > 1
        return made.map { paragraph in
            var paragraph = paragraph
            if paragraph.lines.count == 1 {
                let line = paragraph.lines[0], isInMiddle = line.left - left > 3 * line.size && abs(line.middle - (left + right) / 2) < 3
                if isInMiddle { (paragraph.alignment, paragraph.left) = (.center, left) } else if isJustified { paragraph.alignment = .justified }
            }
            if paragraph.alignment == .left || paragraph.alignment == .justified { paragraph.indent = paragraph.lines[0].left - paragraph.left }
            return paragraph
        }
    }

    // MARK: - Room

    /// A line that stands alone may grow up to what is beside it. One in the
    /// middle of the page, or at its right edge, stays there as it grows.
    private mutating func widen() {
        let all = paragraphs, usual = all.filter { $0.angle == 0 }
        guard !usual.isEmpty else { return }
        let sheet = (left: usual.map(\.left).min()!, right: usual.map { $0.lines.map(\.right).max()! }.max()!)
        let upright = rules.filter(\.isUpright)
        for index in paragraphs.indices where paragraphs[index].angle == 0 {
            let paragraph = paragraphs[index], isAlone = !all.enumerated().contains { $0.offset != index && $0.element.group == paragraph.group }
            guard paragraph.lines.count == 1 || isAlone && paragraph.alignment != .justified else { continue }
            let top = paragraph.top, bottom = paragraph.bottom, own = (left: paragraph.lines.map(\.left).min()!, right: paragraph.lines.map(\.right).max()!), gap = paragraph.lines[0].size * 0.6
            var low = min(own.left, sheet.left), high = max(own.right, sheet.right)
            for (other, line) in all.enumerated().flatMap({ item in item.element.lines.map { (item.offset, $0) } }) where other != index && line.bottom < top && line.top > bottom {
                if line.left >= own.right - 1 { high = min(high, line.left - gap) } else if line.right <= own.left + 1 { low = max(low, line.right + gap) }
            }
            for rule in upright where min(rule.start.y, rule.end.y) < top - 2 && max(rule.start.y, rule.end.y) > bottom + 2 {
                if rule.start.x >= own.right - 1 { high = min(high, rule.start.x - 2) } else if rule.start.x <= own.left + 1 { low = max(low, rule.start.x + 2) }
            }
            high = max(high, own.right)
            low = min(low, own.left)
            let before = own.left - low, after = high - own.right
            if paragraph.lines.count == 1, isAlone, before > 6 {
                if abs(before - after) < max(6, (high - low) * 0.03) { paragraphs[index].alignment = .center } else if before > (high - low) * 0.3, after < 2 { paragraphs[index].alignment = .right }
            }
            switch paragraphs[index].alignment {
            case .center:
                let half = min(own.left + own.right - 2 * low, 2 * high - own.left - own.right) / 2
                (paragraphs[index].left, paragraphs[index].right) = ((own.left + own.right) / 2 - half, (own.left + own.right) / 2 + half)
            case .right: (paragraphs[index].left, paragraphs[index].right) = (low, own.right)
            case .left, .justified: paragraphs[index].right = max(high, own.right)
            }
        }
    }
}
