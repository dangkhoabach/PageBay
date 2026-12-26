import CoreGraphics
import Foundation

/// What stands on a page, as pieces of a text document. Frames are on the
/// upright page, from the lower left, in points.
struct StoryItem {
    enum Content {
        case text(StoryText)
        case table(StoryTable)
        case picture(name: String)
        /// A line across.
        case rule(width: Double, ink: [Double])
    }

    var content: Content
    var frame: CGRect
    /// Not in the order of reading: over or under other things.
    var isFloating = false
    /// In front of the words.
    var isOver = false

    var text: StoryText? { if case .text(let text) = content { text } else { nil } }
}

struct StoryRun: Equatable {
    var text: String
    var style: TextStyle
    var link: String?
    /// The number of a footnote, once it is known to be one.
    var note: Int?
    /// The colour of a marker over it.
    var shade: [Double] = []
    var isStruck = false
}

struct StoryText {
    var runs: [StoryRun]
    var alignment: PageLayout.Alignment
    /// Where its letters begin and end.
    var inkLeft: Double
    var inkRight: Double
    /// The room of its lines, and how much further in the first begins.
    var left: Double
    var right: Double
    var indent: Double
    var leading: Double
    var size: Double
    var lineCount: Int
    /// Where the first and the last line stand.
    var firstBase: Double
    var lastBase: Double
    /// The last line ends where others are broken.
    var isFull: Bool
    /// Before the text of a list, and how far in that begins.
    var hanging: Double?
    /// Upwards or downwards, in a cell.
    var angle: Double
    /// Pictures that lie over or under it.
    var floats: [StoryItem] = []
    /// May say which page it is.
    var isNumber = true
    var isInCell = false
    /// How many letters each of its lines had.
    var lengths: [Int] = []
    /// Room after each letter, in points, to break where the page does.
    var spacing = 0.0

    var string: String { runs.map(\.text).joined() }
}

struct StoryTable {
    struct Cell {
        var row: Int
        var column: Int
        var rows: Int
        var columns: Int
        var frame: CGRect
        var items: [StoryItem] = []
        /// Left, top, right, bottom: how thick, or nil.
        var borders: [Double?]
        var shade: [Double]?
    }

    /// The places of the lines, from the left and from the top.
    var columns: [Double]
    var rows: [Double]
    var cells: [Cell]
    /// Said again at the top of each page.
    var headRows = 0
}

/// Reads the pieces of one page.
struct PageStory {
    let size: CGSize
    private(set) var items: [StoryItem] = []
    /// Below the line that parts them from the page: footnotes.
    private(set) var notes: [StoryItem] = []
    /// The page is a picture with recognised words over it.
    let isScan: Bool
    private let layout: PageLayout
    private let page: PageGlyphs
    private let links: [(frame: CGRect, target: String)]
    private let marks: [PageNotes.Mark]

    /// `drawn` has what people drew on the page, by itself. Without `media`,
    /// only words count.
    init(_ source: CGPDFPage, scanFont: String?, notes: PageNotes.Page? = nil, drawn: CGPDFPage? = nil, media: ((PagePicture) throws -> String)?) throws {
        layout = PageLayout(source, scanFont: scanFont, isTurned: true)
        page = layout.page
        size = page.size
        let sheet = CGRect(origin: .zero, size: size)
        let hasHidden = layout.paragraphs.contains { $0.lines[0].isHidden }
        let isScan = hasHidden && page.pictures.reduce(0) { $0 + $1.frame.intersection(sheet).area } > sheet.area * 0.5
        self.isScan = isScan
        links = Self.links(of: source, page.transform)
        let transform = page.transform
        marks = (notes?.marks ?? []).map { PageNotes.Mark(kind: $0.kind, frame: $0.frame.applying(transform), ink: $0.ink) }

        var usedRules = Set(layout.underlines.keys)
        let grids = Self.tables(of: layout, isScan: isScan, &usedRules)
        var texts = layout.paragraphs.flatMap(halves).compactMap { paragraph -> StoryItem? in
            // Words behind a picture of something else say nothing. A mark
            // across the page is not part of its text.
            guard isScan || !paragraph.lines[0].isHidden, Int(paragraph.angle.rounded()) % 90 == 0 else { return nil }
            let cell = isScan ? nil : grids.lazy.flatMap(\.table.cells).first { $0.frame.contains(CGPoint(x: (paragraph.lines[0].left + paragraph.lines[0].right) / 2, y: paragraph.lines[0].base)) }
            return text(paragraph, in: cell?.frame)
        }
        var marks: [CGRect] = []
        if isScan {
            let wide = texts.filter { $0.frame.width > size.width * 0.4 }, left = wide.map(\.frame.minX).min() ?? 0, right = wide.map(\.frame.maxX).max() ?? size.width
            func isFree(_ item: StoryItem) -> Bool { item.text!.angle == 0 && !grids.contains { $0.frame.intersects(item.frame) } }
            // Lies on the page as a picture: a mark in the margin that reaches
            // into the text, and what a pen wrote. That is not words, whatever
            // was read from it.
            func take(_ item: StoryItem, _ area: CGRect) {
                texts.removeAll { $0.frame == item.frame }
                var area = area
                while let index = marks.firstIndex(where: { $0.intersects(area) }) { area = area.union(marks.remove(at: index)) }
                marks.append(area)
            }
            for item in texts where isFree(item) && item.frame.minX < left - 12 && item.frame.maxX > left + 2 && item.frame.width < size.width * 0.3 { take(item, item.frame.insetBy(dx: -4, dy: -6)) }
            for item in texts where isFree(item) && item.text!.size > layout.scanSize * 1.6 && item.text!.string.count < 13 && (item.text!.string.contains(where: \.isLowercase) || !item.text!.string.contains(where: \.isLetter)) {
                take(item, item.frame.insetBy(dx: -item.frame.height * 0.5, dy: -item.frame.height * 0.3))
            }
            // Single words of the seal around it.
            for item in texts where isFree(item) && item.text!.string.count < 8 && !item.text!.string.contains(" ") && item.text!.string.allSatisfy(\.isUppercase) && marks.contains(where: { $0.insetBy(dx: -40, dy: -40).intersects(item.frame) }) { take(item, item.frame.insetBy(dx: -2, dy: -2)) }
            for area in marks.map({ $0.intersection(sheet) }) {
                guard let media, let picture = PagePicture(area, of: source, transform: page.transform) else { continue }
                items.append(StoryItem(content: .picture(name: try media(picture)), frame: area, isFloating: true))
            }
            // Pieces of a stamp or of the next sheet at the side.
            texts.removeAll { $0.frame.width < 60 && isFree($0) && !wide.isEmpty && ($0.frame.minX > right - 2 || $0.frame.maxX < left + 2) }
        }

        // Drawings: what lies close together is one picture, with its words.
        var drawings: [CGRect] = []
        // The line around a box is not worth more than the words in it.
        let boxes = (notes?.boxes ?? []).map { $0.applying(page.transform).insetBy(dx: -3, dy: -3) }
        if !isScan {
            for curve in page.curves where !boxes.contains(where: { $0.contains(curve) }) && !grids.contains(where: { $0.frame.insetBy(dx: -4, dy: -4).contains(curve) }) && curve.width < size.width * 0.95 {
                var area = curve.insetBy(dx: -3, dy: -3)
                while let index = drawings.firstIndex(where: { $0.intersects(area) }) { area = area.union(drawings.remove(at: index)) }
                drawings.append(area)
            }
            drawings = drawings.map { $0.intersection(sheet) }.filter { area in
                guard area.width > 20, area.height > 12, area.area < sheet.area * 0.6 else { return false }
                return texts.filter { area.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }.reduce(0) { $0 + ($1.text?.string.count ?? 0) } < 250
            }
        }
        for area in drawings {
            guard let media, let picture = PagePicture(area, of: source, transform: page.transform) else { continue }
            texts.removeAll { area.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
            items.append(StoryItem(content: .picture(name: try media(picture)), frame: area))
        }
        if !isScan, let media {
            for picture in page.pictures {
                let frame = picture.frame.intersection(sheet)
                guard frame.width > 4, frame.height > 4, !drawings.contains(where: { $0.contains(CGPoint(x: frame.midX, y: frame.midY)) }), items.count < 400 else { continue }
                guard let made = PagePicture(picture) ?? PagePicture(frame, of: source, transform: page.transform) else { continue }
                // Text over it: a background, a stamp or a signature.
                let isCrossed = texts.contains { $0.frame.insetBy(dx: 2, dy: 2).intersects(picture.frame.insetBy(dx: 1, dy: 1)) }
                items.append(StoryItem(content: .picture(name: try media(made)), frame: picture.frame, isFloating: isCrossed))
            }
        }

        for grid in grids {
            var table = grid.table
            for index in table.cells.indices {
                let frame = table.cells[index].frame
                func isInside(_ item: StoryItem) -> Bool { frame.contains(CGPoint(x: item.frame.midX, y: item.frame.midY)) }
                let words = texts.filter(isInside)
                table.cells[index].items = (isScan ? Self.settled(words, in: frame) : words) + items.filter(isInside)
                texts.removeAll(where: isInside)
                items.removeAll(where: isInside)
                let shade = page.boxes.last { $0.frame.insetBy(dx: -2, dy: -2).contains(frame.insetBy(dx: 2, dy: 2)) && $0.frame.area < sheet.area * 0.9 }
                table.cells[index].shade = shade.flatMap { $0.ink == [1] || $0.ink == [1, 1, 1] || $0.ink == [0, 0, 0, 0] ? nil : $0.ink }
            }
            items.append(StoryItem(content: .table(table), frame: grid.frame))
        }
        items += texts.filter { Int($0.text!.angle.rounded()) == 0 }

        // What people drew is one picture where it overlaps.
        if let drawn, let notes, let media {
            var areas: [CGRect] = []
            for drawing in notes.drawings {
                var area = drawing.applying(page.transform)
                while let index = areas.firstIndex(where: { $0.intersects(area) }) { area = area.union(areas.remove(at: index)) }
                areas.append(area)
            }
            for area in areas.map({ $0.intersection(sheet) }) where area.width > 1 && area.height > 1 {
                guard let picture = PagePicture(area, of: drawn, transform: page.transform) else { continue }
                items.append(StoryItem(content: .picture(name: try media(picture)), frame: area, isFloating: true, isOver: true))
            }
        }

        for (index, rule) in layout.rules.enumerated() where !usedRules.contains(index) && rule.isLevel && abs(rule.start.x - rule.end.x) > 12 {
            let frame = CGRect(x: min(rule.start.x, rule.end.x), y: rule.start.y, width: abs(rule.start.x - rule.end.x), height: 0.5)
            guard sheet.contains(frame), !(drawings + marks).contains(where: { $0.intersects(frame) }) else { continue }
            if items.contains(where: { if case .rule = $0.content { abs($0.frame.minY - frame.minY) < 0.8 && $0.frame.minX < frame.maxX + 2 && $0.frame.maxX > frame.minX - 2 } else { false } }) { continue }
            items.append(StoryItem(content: .rule(width: rule.width, ink: rule.ink), frame: frame))
        }
        takeNotes()
    }

    // MARK: - Text

    /// The two names at the head of an official letter may stand no further
    /// apart than words do.
    private func halves(of paragraph: PageLayout.Paragraph) -> [PageLayout.Paragraph] {
        guard paragraph.lines.count == 1, paragraph.angle == 0 else { return [paragraph] }
        let line = paragraph.lines[0], glyphs = line.glyphs.filter { !page.glyphs[$0].text.allSatisfy(\.isWhitespace) }
        let words = glyphs.map { page.glyphs[$0].text }.joined().precomposedStringWithCanonicalMapping
        guard let range = words.firstRange(of: /CỘNG(HÒA|HOÀ)XÃHỘICHỦNGHĨA/), range.lowerBound > words.startIndex else { return [paragraph] }
        var before = words[..<range.lowerBound].count, start = 0
        while start < glyphs.count, before > 0 { (before, start) = (before - page.glyphs[glyphs[start]].text.count, start + 1) }
        guard start > 0, start < glyphs.count, let place = line.glyphs.firstIndex(of: glyphs[start]) else { return [paragraph] }
        return [(0..<place, line.left, page.glyphs[glyphs[start - 1]].end.x), (place..<line.glyphs.count, page.glyphs[glyphs[start]].origin.x, line.right)].map { range, left, right in
            var half = paragraph
            half.lines[0].glyphs = Array(line.glyphs[range])
            (half.lines[0].left, half.lines[0].right, half.left, half.right, half.indent, half.alignment) = (left, right, left, right, 0, .left)
            return half
        }
    }

    private func text(_ paragraph: PageLayout.Paragraph, in cell: CGRect?) -> StoryItem? {
        var paragraph = paragraph
        // Lines as wide as each other do not tell that they are in the middle;
        // the cell around them does.
        if let cell, paragraph.angle == 0, paragraph.lines.allSatisfy({ $0.left - cell.minX > 10 && abs($0.left - cell.minX - cell.maxX + $0.right) < 5 }) { paragraph.alignment = .center }
        var runs: [StoryRun] = [], lengths = paragraph.lines.map { _ in 0 }
        let letters = layout.letters(of: paragraph), size = paragraph.lines.map(\.size).sorted()[paragraph.lines.count / 2]
        for (index, letter) in letters.enumerated() where letter.text != "\u{FFFD}" {
            var style = letter.style, letter = letter
            // Titles are broken where someone wanted them to be.
            if paragraph.alignment == .center, letter.text == " ", index + 1 < letters.count, letters[index + 1].line != letter.line { letter.text = "\n" }
            style.paint = nil
            lengths[letter.line] += letter.text.unicodeScalars.count { !$0.properties.isWhitespace }
            var run = StoryRun(text: letter.text, style: style)
            if let glyph = letter.glyphs.first.map({ page.glyphs[$0] }), !(links.isEmpty && marks.isEmpty) {
                let middle = CGPoint(x: (glyph.origin.x + glyph.end.x) / 2, y: glyph.origin.y + glyph.size * 0.2)
                run.link = links.first { $0.frame.contains(middle) }?.target
                for mark in marks where mark.frame.contains(middle) {
                    switch mark.kind {
                    case .highlight: run.shade = mark.ink
                    case .underline: run.style.isUnderlined = true
                    case .strike: run.isStruck = true
                    }
                }
            } else if let last = runs.last {
                // A space that is only a distance is like the words around it.
                (run.shade, run.isStruck) = (last.shade, last.isStruck)
            }
            if var last = runs.last, last.link == run.link, last.shade == run.shade, last.isStruck == run.isStruck, last.style == run.style || (letter.text == " " || letter.text == "\n") && last.style.isUnderlined == run.style.isUnderlined {
                last.text += letter.text
                runs[runs.count - 1] = last
            } else { runs.append(run) }
        }
        guard runs.contains(where: { !$0.text.allSatisfy(\.isWhitespace) }) else { return nil }
        let left = paragraph.lines.map(\.left).min()!, right = paragraph.lines.map(\.right).max()!
        let frame = CGRect(x: left, y: paragraph.bottom, width: right - left, height: paragraph.top - paragraph.bottom).applying(CGAffineTransform(rotationAngle: paragraph.angle * .pi / 180))
        var text = StoryText(runs: runs, alignment: paragraph.alignment, inkLeft: left, inkRight: right, left: paragraph.left, right: paragraph.right, indent: paragraph.indent, leading: paragraph.leading, size: size, lineCount: paragraph.lines.count,
                             firstBase: paragraph.lines[0].base, lastBase: paragraph.lines.last!.base, isFull: paragraph.lines.last!.right > paragraph.right - size * 3, angle: paragraph.angle)
        text.lengths = lengths
        // As far as all of them go together: a little too much on each line
        // would push the last one off the page.
        let mean = (text.firstBase - text.lastBase) / Double(max(1, text.lineCount - 1))
        if text.lineCount > 1, abs(mean / text.leading - 1) < 0.08 { text.leading = mean }
        return StoryItem(content: .text(text), frame: frame)
    }

    /// What a scan shows of a cell is not even; it is one of two kinds.
    private static func settled(_ items: [StoryItem], in cell: CGRect) -> [StoryItem] {
        // Lines below each other that begin alike were not put in the middle.
        let isLeft = items.contains { one in items.contains { abs($0.frame.minX - one.frame.minX) < 3 && abs($0.frame.width - one.frame.width) > 12 } }
        return items.map { settled($0, in: cell, isLeft: isLeft) }
    }

    private static func settled(_ item: StoryItem, in cell: CGRect, isLeft: Bool) -> StoryItem {
        guard case .text(var text) = item.content else { return item }
        let before = text.inkLeft - cell.minX, after = cell.maxX - text.inkRight
        (text.inkLeft, text.inkRight) = (max(text.inkLeft, cell.minX + 3), min(text.inkRight, cell.maxX - 3))
        if !isLeft, before > 6, after > 6, abs(before - after) < max(8, cell.width * 0.1) { text.alignment = .center } else if before < 10 { text.left = cell.minX + 3 }
        text.right = cell.maxX - 3
        text.indent = 0
        return StoryItem(content: .text(text), frame: item.frame)
    }

    private static func links(of page: CGPDFPage, _ transform: CGAffineTransform) -> [(frame: CGRect, target: String)] {
        guard let list = page.dictionary?.array("Annots") else { return [] }
        return (0..<min(list.count, 5000)).compactMap { index in
            guard let note = list.dictionary(at: index), note.name("Subtype") == "Link", let action = note.dictionary("A"), action.name("S") == "URI", let target = action.string("URI"), let box = note.array("Rect"), box.count == 4,
                  let url = URL(string: target), ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            let n = (0..<4).map { box.number(at: $0) ?? 0 }
            return (CGRect(x: min(n[0], n[2]), y: min(n[1], n[3]), width: abs(n[2] - n[0]), height: abs(n[3] - n[1])).applying(transform), target)
        }
    }

    // MARK: - Tables

    private struct Line { var place: Double, from: Double, to: Double, width: Double, rules: [Int] }

    /// Lines that meet and make cells.
    static func tables(of layout: PageLayout, isScan: Bool, _ used: inout Set<Int>) -> [(frame: CGRect, table: StoryTable)] {
        let size = layout.page.size
        func lines(isLevel: Bool) -> [Line] {
            var lines: [Line] = []
            let found = layout.rules.indices.filter { !used.contains($0) && (isLevel ? layout.rules[$0].isLevel : layout.rules[$0].isUpright) }.map { index -> Line in
                let rule = layout.rules[index]
                return isLevel ? Line(place: rule.start.y, from: min(rule.start.x, rule.end.x), to: max(rule.start.x, rule.end.x), width: rule.width, rules: [index])
                    : Line(place: rule.start.x, from: min(rule.start.y, rule.end.y), to: max(rule.start.y, rule.end.y), width: rule.width, rules: [index])
            }.sorted { ($0.place, $0.from) < ($1.place, $1.from) }
            // Drawn piece by piece for each cell. Those of a scan have holes.
            let gap: Double = isScan ? 12 : 4
            for line in found {
                if let index = lines.indices.reversed().prefix(200).first(where: { abs(lines[$0].place - line.place) < 1.6 && line.from < lines[$0].to + gap && line.to > lines[$0].from - gap }) {
                    lines[index].from = min(lines[index].from, line.from)
                    lines[index].to = max(lines[index].to, line.to)
                    lines[index].rules += line.rules
                    lines[index].width = max(lines[index].width, line.width)
                } else { lines.append(line) }
            }
            return lines.filter { $0.to - $0.from > 5 }
        }
        let levels = lines(isLevel: true), uprights = lines(isLevel: false)
        guard levels.count > 1, uprights.count > 1 else { return [] }
        let near: Double = isScan ? 6 : 3
        var group = Array(0..<levels.count + uprights.count)
        func root(_ index: Int) -> Int {
            var index = index
            while group[index] != index { index = group[index] }
            return index
        }
        for (i, row) in levels.enumerated() {
            for (j, column) in uprights.enumerated() where column.place > row.from - near && column.place < row.to + near && row.place > column.from - near && row.place < column.to + near { group[root(levels.count + j)] = root(i) }
        }
        var found: [(frame: CGRect, table: StoryTable)] = []
        for (_, members) in Dictionary(grouping: group.indices, by: root) {
            let rows = members.filter { $0 < levels.count }.map { levels[$0] }, columns = members.filter { $0 >= levels.count }.map { uprights[$0 - levels.count] }
            guard rows.count > 1, columns.count > 0 else { continue }
            func places(_ values: [Double]) -> [Double] { values.sorted().reduce(into: []) { found, value in if value - (found.last ?? -.infinity) > near { found.append(value) } } }
            // A side that is left open ends where the lines across do.
            let xs = places(columns.map(\.place) + [rows.map(\.from).min()!, rows.map(\.to).max()!]), ys = Array(places(rows.map(\.place)).reversed())
            guard xs.count > 1, ys.count > 1, xs.count < 64, ys.count < 400 else { continue }
            let frame = CGRect(x: xs[0], y: ys.last!, width: xs.last! - xs[0], height: ys[0] - ys.last!)
            // A frame around the whole page is not a table.
            let count = (xs.count - 1) * (ys.count - 1)
            // On a scan, the small ones are stamps.
            guard frame.width > (isScan ? size.width * 0.3 : 20), frame.height > 8, count > 1 || frame.area < size.width * size.height * 0.5 else { continue }
            func wall(_ x: Double, _ row: Int) -> Double? { columns.first { abs($0.place - x) < near && $0.from < (ys[row] + ys[row + 1]) / 2 && $0.to > (ys[row] + ys[row + 1]) / 2 }?.width }
            func edge(_ y: Double, _ column: Int) -> Double? { rows.first { abs($0.place - y) < near && $0.from < (xs[column] + xs[column + 1]) / 2 && $0.to > (xs[column] + xs[column + 1]) / 2 }?.width }
            var taken = Set<Int>(), cells: [StoryTable.Cell] = []
            for row in 0..<ys.count - 1 {
                for column in 0..<xs.count - 1 where !taken.contains(row * 1000 + column) {
                    var last = column, bottom = row
                    while last + 2 < xs.count, !taken.contains(row * 1000 + last + 1), wall(xs[last + 1], row) == nil { last += 1 }
                    while bottom + 2 < ys.count, (column...last).allSatisfy({ edge(ys[bottom + 1], $0) == nil && !taken.contains((bottom + 1) * 1000 + $0) }), last == column || (column + 1...last).allSatisfy({ wall(xs[$0], bottom + 1) == nil }) { bottom += 1 }
                    for y in row...bottom { for x in column...last { taken.insert(y * 1000 + x) } }
                    cells.append(StoryTable.Cell(row: row, column: column, rows: bottom - row + 1, columns: last - column + 1, frame: CGRect(x: xs[column], y: ys[bottom + 1], width: xs[last + 1] - xs[column], height: ys[row] - ys[bottom + 1]),
                                                 borders: [wall(xs[column], row), edge(ys[row], column), wall(xs[last + 1], row), edge(ys[bottom + 1], column)]))
                }
            }
            // Two lines beside a word, or a box to tick.
            guard cells.count > 1 || layout.paragraphs.contains(where: { frame.contains(CGPoint(x: ($0.left + $0.right) / 2, y: ($0.top + $0.bottom) / 2)) }) else { continue }
            used.formUnion((rows + columns).flatMap(\.rules))
            found.append((frame, StoryTable(columns: xs, rows: ys, cells: cells)))
        }
        // One in a cell of another goes into it.
        found.sort { $0.frame.area < $1.frame.area }
        var result: [(frame: CGRect, table: StoryTable)] = []
        for (index, inner) in found.enumerated() {
            if let outer = found.indices.first(where: { $0 > index && found[$0].frame.insetBy(dx: -1, dy: -1).contains(inner.frame) }),
               let cell = found[outer].table.cells.firstIndex(where: { $0.frame.insetBy(dx: -2, dy: -2).contains(inner.frame) }) { found[outer].table.cells[cell].items.append(StoryItem(content: .table(inner.table), frame: inner.frame)) } else { result.append(inner) }
        }
        return result
    }

    // MARK: - Footnotes

    /// A short line at the left with smaller text below, down to the end of
    /// the page.
    private mutating func takeNotes() {
        let texts = items.filter { $0.text != nil }
        var sizes: [Double: Int] = [:]
        for item in texts { sizes[item.text!.size, default: 0] += item.text!.string.count }
        guard let usual = sizes.max(by: { ($0.value, $0.key) < ($1.value, $1.key) })?.key, let left = texts.filter({ $0.text!.lineCount > 1 }).map(\.frame.minX).min() ?? texts.map(\.frame.minX).min() else { return }
        for (index, item) in items.enumerated() {
            guard case .rule = item.content, item.frame.minX < left + 6, (40...260).contains(item.frame.width), item.frame.minY < size.height * 0.75 else { continue }
            let below = items.filter { $0.frame.maxY < item.frame.minY + 3 && $0.frame.midY > size.height * 0.05 && $0.text != nil }
            let small = below.filter { $0.text!.size < usual * 0.93 || $0.text!.runs[0].style.rise > 0 }
            guard let first = small.max(by: { $0.frame.maxY < $1.frame.maxY }), item.frame.minY - first.frame.maxY < usual * 2.5, small.count * 2 > below.count else { continue }
            let frames = small.map(\.frame)
            notes = small.sorted { ($0.frame.maxY, -$0.frame.minX) > ($1.frame.maxY, -$1.frame.minX) }
            // The number may stand apart from its note.
            for index in notes.indices.reversed() where index + 1 < notes.count {
                guard case .text(let mark) = notes[index].content, case .text(var text) = notes[index + 1].content, mark.string.count < 5, abs(mark.firstBase + mark.runs[0].style.rise - text.firstBase - text.size * 0.2) < text.size * 0.4, mark.inkRight < text.inkLeft else { continue }
                text.runs = [StoryRun(text: mark.string.trimmingCharacters(in: .whitespaces) + " ", style: text.runs[0].style)] + text.runs
                notes[index + 1].content = .text(text)
                notes.remove(at: index)
            }
            items.remove(at: index)
            items.removeAll { $0.text != nil && frames.contains($0.frame) }
            return
        }
    }
}

extension CGRect {
    var area: Double { isNull ? 0 : width * height }
}
