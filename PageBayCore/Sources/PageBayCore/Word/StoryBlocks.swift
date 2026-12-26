import CoreGraphics
import Foundation

/// The pieces of a page in the order of a text document.
indirect enum StoryBlock {
    case text(StoryText)
    /// Words of one line that stand apart.
    case line([StoryText])
    case table(StoryTable)
    /// Side by side without lines around: each row has as many parts as there
    /// are places between `edges`.
    case beside(rows: [[[StoryBlock]]], edges: [Double], frame: CGRect)
    /// Columns of a newspaper.
    case columns([[StoryBlock]], frame: CGRect)
    case picture(name: String, frame: CGRect)
    case rule(width: Double, ink: [Double], frame: CGRect)

    var frame: CGRect {
        switch self {
        case .text(let text): text.frame
        case .line(let texts): texts.map(\.frame).reduce(.null) { $0.union($1) }
        case .table(let table): CGRect(x: table.columns[0], y: table.rows.last!, width: table.columns.last! - table.columns[0], height: table.rows[0] - table.rows.last!)
        case .beside(_, _, let frame), .columns(_, let frame), .picture(_, let frame), .rule(_, _, let frame): frame
        }
    }
}

extension StoryText {
    /// With the room lines have above and below their letters.
    var frame: CGRect { CGRect(x: inkLeft, y: lastBase - size * 0.25, width: inkRight - inkLeft, height: firstBase - lastBase + leading) }

    /// Each of its lines by itself.
    var lines: [StoryText] {
        guard lineCount > 1, lengths.count == lineCount, lengths.reduce(0, +) == string.unicodeScalars.count(where: { !$0.properties.isWhitespace }) else { return [self] }
        var result: [StoryText] = [], runs = runs[...]
        for (index, length) in lengths.enumerated() {
            var line = self, left = length
            line.runs = []
            while left > 0, var run = runs.first {
                let end = run.text.indices.first { index in
                    if left <= 0 { return true }
                    left -= run.text[index].unicodeScalars.count { !$0.properties.isWhitespace }
                    return false
                } ?? run.text.endIndex
                let rest = String(run.text[end...].drop(while: \.isWhitespace))
                run.text = String(run.text[..<end])
                line.runs.append(run)
                runs.removeFirst()
                if !rest.isEmpty {
                    run.text = rest
                    runs.insert(run, at: runs.startIndex)
                }
            }
            (line.firstBase, line.lineCount, line.lengths, line.indent) = (firstBase - Double(index) * leading, 1, [length], 0)
            line.lastBase = line.firstBase
            result.append(line)
        }
        return result
    }
}

/// Puts items in order: down the page, and across where some stand beside
/// others.
struct StoryArranger {
    /// Things that belong together: a line below a title is part of it.
    private struct Unit {
        var items: [StoryItem]
        var frame: CGRect
        var lines: Int { items.reduce(0) { $0 + ($1.text?.lineCount ?? 1) } }
        var single: StoryText? { items.count == 1 && items[0].text?.lineCount == 1 ? items[0].text : nil }
    }

    private struct Row { var parts: [[Unit]], ranges: [(left: Double, right: Double)], frame: CGRect }

    let pageHeight: Double

    func blocks(of items: [StoryItem], left: Double, right: Double) -> [StoryBlock] {
        var units: [Unit] = [], floats: [StoryItem] = []
        for item in items where !item.isFloating {
            if case .rule = item.content { continue }
            units.append(Unit(items: [item], frame: item.frame))
        }
        for item in items {
            if item.isFloating { floats.append(item) }
            guard case .rule = item.content else { continue }
            let above = units.indices.filter { units[$0].frame.minX < item.frame.midX && units[$0].frame.maxX > item.frame.midX && units[$0].frame.minY > item.frame.minY - 3 && units[$0].frame.minY < item.frame.minY + 16 && units[$0].items.last?.text != nil }
            if item.frame.width < (right - left) * 0.6, let index = above.min(by: { units[$0].frame.minY < units[$1].frame.minY }) {
                units[index].items.append(item)
                units[index].frame = units[index].frame.union(item.frame)
            } else { units.append(Unit(items: [item], frame: item.frame)) }
        }
        for float in floats {
            // With the text that is closest, so that they stay together.
            let texts = units.indices.filter { units[$0].items[0].text != nil }
            if let index = texts.min(by: { abs(units[$0].frame.maxY - float.frame.maxY) < abs(units[$1].frame.maxY - float.frame.maxY) }), case .text(var text) = units[index].items[0].content {
                text.floats.append(float)
                units[index].items[0].content = .text(text)
            } else { units.append(Unit(items: [float], frame: float.frame)) }
        }
        return blocks(of: units, left: left, right: right)
    }

    private func blocks(of units: [Unit], left: Double, right: Double) -> [StoryBlock] {
        // Bands of what stands at the same height.
        var bands: [(units: [Unit], frame: CGRect)] = []
        for unit in units.sorted(by: { ($0.frame.maxY, -$0.frame.minX) > ($1.frame.maxY, -$1.frame.minX) }) {
            if let band = bands.last {
                let shared = min(band.frame.maxY, unit.frame.maxY) - max(band.frame.minY, unit.frame.minY)
                if shared > 0.35 * min(band.frame.height, unit.frame.height), unit.frame.height > 1 {
                    bands[bands.count - 1] = (band.units + [unit], band.frame.union(unit.frame))
                    continue
                }
            }
            bands.append(([unit], unit.frame))
        }

        var result: [StoryBlock] = [], rows: [Row] = []
        func flush() {
            defer { rows = [] }
            guard let first = rows.first else { return }
            let texts = rows.count == 1 ? first.parts.compactMap { $0.count == 1 ? $0[0].single : nil } : []
            if rows.count == 1, texts.count == first.parts.count { return result.append(.line(texts)) }
            let count = first.parts.count, middles = (0..<count - 1).map { part in (rows.map { $0.ranges[part].right }.max()! + rows.map { $0.ranges[part + 1].left }.min()!) / 2 }
            let edges = [min(left, first.ranges[0].left)] + middles + [max(right, rows.map { $0.ranges[count - 1].right }.max()! + 8)]
            let made = rows.map { row in row.parts.indices.map { blocks(of: row.parts[$0], left: edges[$0], right: edges[$0 + 1]) } }
            result.append(.beside(rows: made, edges: edges, frame: made.joined().joined().map(\.frame).reduce(.null) { $0.union($1) }))
        }
        for band in bands {
            var parts: [(units: [Unit], left: Double, right: Double)] = []
            for unit in band.units.sorted(by: { $0.frame.minX < $1.frame.minX }) {
                if let last = parts.last, unit.frame.minX < last.right + 2 { parts[parts.count - 1] = (last.units + [unit], last.left, max(last.right, unit.frame.maxX)) } else { parts.append(([unit], unit.frame.minX, unit.frame.maxX)) }
            }
            if let row = under(rows, parts, band.frame) {
                rows[rows.count - 1] = row
                continue
            }
            guard parts.count > 1 else {
                flush()
                result += band.units.flatMap { $0.items.map(Self.block) }
                continue
            }
            // "•" or "1." and then the text.
            if parts.count == 2, let mark = parts[0].units.first?.single, parts[0].units.count == 1, parts[1].units.count == 1, var text = parts[1].units[0].items[0].text, mark.string.count < 9,
               PageLayout.marker(in: mark.string.trimmingCharacters(in: .whitespaces)) == mark.string.trimmingCharacters(in: .whitespaces), parts[1].left - parts[0].right < text.size * 4, abs(mark.firstBase - text.firstBase) < 2 {
                flush()
                text.runs = mark.runs + [StoryRun(text: "\t", style: text.runs[0].style)] + text.runs
                let start = text.left + max(0, text.lineCount == 1 ? text.indent : 0)
                (text.hanging, text.left, text.indent) = (start - mark.frame.minX, start, mark.frame.minX + (mark.indent > 0 ? mark.indent : 0) - start)
                result += [.text(text)] + parts[1].units[0].items.dropFirst().map(Self.block)
                continue
            }
            if let table = Self.rows(of: parts) {
                flush()
                rows = table
                continue
            }
            let lines = parts.map { $0.units.reduce(0) { $0 + $1.lines } }
            if parts.count < 4, lines.min()! > 7, band.frame.height > pageHeight * 0.3, zip(parts, parts.dropFirst()).allSatisfy({ $1.left - $0.right < 60 }), parts.map({ $0.right - $0.left }).min()! > (right - left) / Double(parts.count) * 0.7 {
                flush()
                result.append(.columns(parts.map { blocks(of: $0.units, left: $0.left, right: $0.right) }, frame: band.frame))
                continue
            }
            let row = Row(parts: parts.map(\.units), ranges: parts.map { ($0.left, $0.right) }, frame: band.frame)
            // A table of contents is lines, not a table.
            let isEntry = row.parts.last!.count == 1 && row.parts.last![0].single?.string.wholeMatch(of: /\s*\d{1,4}\s*/) != nil && row.parts.allSatisfy { $0.count == 1 && $0[0].single != nil }
            let fits = rows.last.map { last in
                last.parts.count == parts.count && last.frame.minY - band.frame.maxY < 40 && (0..<parts.count - 1).allSatisfy { part in
                    max(rows.map { $0.ranges[part].right }.max()!, parts[part].right) + 3 < min(rows.map { $0.ranges[part + 1].left }.min()!, parts[part + 1].left)
                }
            } ?? true
            if isEntry || !fits { flush() }
            rows.append(row)
            if isEntry { flush() }
        }
        flush()
        return result
    }

    /// A table without lines around its cells is not a few paragraphs side by
    /// side: its lines stand at the same heights, and say little.
    private static func rows(of parts: [(units: [Unit], left: Double, right: Double)]) -> [Row]? {
        let columns = parts.map { $0.units.flatMap { $0.items.compactMap(\.text) }.flatMap(\.lines).sorted { $0.firstBase > $1.firstBase } }
        guard parts.count > 2, parts.allSatisfy({ $0.units.allSatisfy { $0.items.count == 1 && $0.items[0].text != nil } }), let most = columns.max(by: { $0.count < $1.count }), most.count > 2 else { return nil }
        let sizes = columns.map { Double($0.reduce(0) { $0 + $1.string.count }) / Double($0.count) }.sorted()
        guard sizes[0] < 14, sizes[sizes.count - 2] < 22 else { return nil }
        var found = most.map { _ in [[Unit]](repeating: [], count: parts.count) }
        for (column, lines) in columns.enumerated() {
            for line in lines {
                guard let row = most.firstIndex(where: { abs($0.firstBase - line.firstBase) < line.size * 0.3 }) else { return nil }
                found[row][column].append(Unit(items: [StoryItem(content: .text(line), frame: line.frame)], frame: line.frame))
            }
        }
        return zip(found, most).map { units, line in Row(parts: units, ranges: parts.map { ($0.left, $0.right) }, frame: units.joined().map(\.frame).reduce(line.frame) { $0.union($1) }) }
    }

    /// What stands below one side only of things side by side, as the lines of
    /// a letterhead and of a signature do.
    private func under(_ rows: [Row], _ parts: [(units: [Unit], left: Double, right: Double)], _ frame: CGRect) -> Row? {
        guard var row = rows.last, rows[0].parts.count == 2, parts.count != 2, row.frame.minY - frame.maxY < (parts.count == 1 ? 14 : 24) else { return nil }
        let columns = (0..<2).map { side in (left: rows.map { $0.ranges[side].left }.min()!, right: rows.map { $0.ranges[side].right }.max()!) }
        let isBlock = rows.count > 1 || rows[0].parts.contains { $0.reduce(0) { $0 + $1.lines } > 1 }
        row.frame = row.frame.union(frame)
        for part in parts {
            let side = part.right < columns[1].left - 3 && part.left < columns[0].right ? 0 : part.left > columns[0].right + 3 && part.right > columns[1].left ? 1 : nil
            // A table has its own width.
            guard let side, !part.units.contains(where: { if case .table = $0.items[0].content { true } else { false } }) else { return nil }
            let isCentred = abs(part.left + part.right - columns[side].left - columns[side].right) < 12, isAligned = abs(part.left - columns[side].left) < 3
            guard isCentred || isBlock && (isAligned || parts.count > 1) else { return nil }
            row.parts[side] += part.units
            row.ranges[side] = (min(row.ranges[side].left, part.left), max(row.ranges[side].right, part.right))
        }
        return row
    }

    private static func block(_ item: StoryItem) -> StoryBlock {
        switch item.content {
        case .text(let text): .text(text)
        case .table(let table): .table(table)
        case .picture(let name): .picture(name: name, frame: item.frame)
        case .rule(let width, let ink): .rule(width: width, ink: ink, frame: item.frame)
        }
    }
}
