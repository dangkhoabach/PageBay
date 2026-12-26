import CoreGraphics
import Foundation

/// A document as headings, paragraphs, lists and tables, for kinds of files
/// that say what something is and not where it stands.
class StoryOutline: StoryBook {
    enum Node {
        case heading(level: Int, StoryText)
        case paragraph(StoryText)
        /// With the number of its first entry, or nil for points.
        case list(start: Int?, [StoryText])
        case table(StoryTable)
        /// Side by side, with how much of the width each part has.
        case beside([[Node]], widths: [Double])
        case picture(name: String, frame: CGRect)
        case rule
    }

    private struct Rank: Hashable { var size: Double, isCentred: Bool }
    private var ranks: [Rank: Int] = [:]

    func outline() -> [Node] {
        let pieces = blocks()
        // The largest are the highest, and those in the middle stand above
        // those at the side.
        var found: Set<Rank> = []
        for piece in pieces { if case .text(let text) = piece.block, let rank = rank(of: text) { found.insert(rank) } }
        for (index, rank) in found.sorted(by: { ($0.size, $0.isCentred ? 1 : 0) > ($1.size, $1.isCentred ? 1 : 0) }).enumerated() { ranks[rank] = min(6, index + 1) }
        return nodes(of: pieces.map(\.block), floats: pieces.map(\.floats))
    }

    private func rank(of text: StoryText) -> Rank? {
        let words = text.string.trimmingCharacters(in: .whitespacesAndNewlines), runs = text.runs.filter { !$0.text.allSatisfy(\.isWhitespace) }, size = (text.size * 2).rounded() / 2
        guard text.lineCount < 5, words.count < 250, words.count(where: \.isLetter) > 2, let last = words.last, !";,:".contains(last), !words.hasPrefix("-"), text.hanging == nil || size > usual.size else { return nil }
        guard size >= usual.size * 1.15 || size >= usual.size * 0.95 && runs.allSatisfy(\.style.isBold) else { return nil }
        return Rank(size: size, isCentred: text.alignment == .center)
    }

    /// Of a page or of a cell, where nothing is a heading.
    func nodes(of blocks: [StoryBlock], floats: [[StoryItem]] = [], isInCell: Bool = false) -> [Node] {
        var result: [Node] = []
        for (index, block) in blocks.enumerated() {
            switch block {
            case .text(let text):
                if !isInCell, let level = rank(of: text).flatMap({ ranks[$0] }) { result.append(.heading(level: level, text)) } else if let entry = Self.entry(text) {
                    if case .list(let start, let entries)? = result.last, entry.number == start.map({ $0 + entries.count }) { result[result.count - 1] = .list(start: start, entries + [entry.text]) } else { result.append(.list(start: entry.number, [entry.text])) }
                } else { result.append(.paragraph(text)) }
            case .line(let texts):
                // Room left for a pen parts no sentence.
                if zip(texts, texts.dropFirst()).allSatisfy({ $1.inkLeft - $0.inkRight < 150 }) {
                    var line = texts[0]
                    for text in texts.dropFirst() { line.runs += [StoryRun(text: " ", style: TextStyle())] + text.runs }
                    result.append(.paragraph(line))
                } else { result.append(.beside(texts.map { [.paragraph($0)] }, widths: Self.shares(texts.map(\.inkLeft) + [texts.map(\.inkRight).max()!]))) }
            case .table(let table): result.append(.table(table))
            case .beside(let rows, let edges, let frame):
                // Lines of three columns and more are a table without lines
                // around its cells.
                if rows.count > 2, edges.count > 3 {
                    let height = frame.height / Double(rows.count)
                    let cells = rows.enumerated().flatMap { row, parts in parts.enumerated().map { column, blocks in
                        StoryTable.Cell(row: row, column: column, rows: 1, columns: 1, frame: .zero, items: blocks.flatMap(Self.items), borders: [nil, nil, nil, nil])
                    } }
                    result.append(.table(StoryTable(columns: edges, rows: (0...rows.count).map { frame.maxY - Double($0) * height }, cells: cells)))
                } else { result += rows.map { .beside($0.map { nodes(of: $0, isInCell: true) }, widths: Self.shares(edges)) } }
            case .columns(let parts, _): for part in parts { result += nodes(of: part, isInCell: isInCell) }
            case .picture(let name, let frame): if !name.isEmpty { result.append(.picture(name: name, frame: frame)) }
            case .rule(_, _, let frame): if !isInCell, frame.width > 200 { result.append(.rule) }
            }
            // What lies behind a whole page is its paper.
            for float in floats.indices.contains(index) ? floats[index] : [] {
                if case .picture(let name) = float.content, float.isOver || float.frame.area < 200_000 { result.append(.picture(name: name, frame: float.frame)) }
            }
        }
        return result
    }

    func nodes(of cell: StoryTable.Cell) -> [Node] {
        nodes(of: cell.items.sorted { ($0.frame.maxY, -$0.frame.minX) > ($1.frame.maxY, -$1.frame.minX) }.map { item in
            switch item.content {
            case .text(let text): .text(text)
            case .table(let table): .table(table)
            case .picture(let name): .picture(name: name, frame: item.frame)
            case .rule(let width, let ink): .rule(width: width, ink: ink, frame: item.frame)
            }
        }, isInCell: true)
    }

    private static func items(_ block: StoryBlock) -> [StoryItem] {
        switch block {
        case .text(let text): [StoryItem(content: .text(text), frame: text.frame)]
        case .line(let texts): texts.map { StoryItem(content: .text($0), frame: $0.frame) }
        case .table(let table): [StoryItem(content: .table(table), frame: block.frame)]
        case .beside(let rows, _, _): rows.joined().joined().flatMap(items)
        case .columns(let parts, _): parts.joined().flatMap(items)
        case .picture(let name, let frame): [StoryItem(content: .picture(name: name), frame: frame)]
        case .rule: []
        }
    }

    private static func shares(_ edges: [Double]) -> [Double] { zip(edges, edges.dropFirst()).map { max(0.05, ($1 - $0) / max(1, edges.last! - edges[0])) } }

    /// An entry of a list without its mark. "a)" and "1.2." stay in the text,
    /// as no list of these files counts like that.
    private static func entry(_ text: StoryText) -> (number: Int?, text: StoryText)? {
        guard text.alignment != .center, let mark = text.string.prefixMatch(of: /\s*(?:[-–—•●○▪■◦*+·]|(\d{1,3})[.)])\s+/) else { return nil }
        var text = text, left = text.string.distance(from: mark.range.lowerBound, to: mark.range.upperBound)
        while left > 0, !text.runs.isEmpty {
            let count = min(left, text.runs[0].text.count)
            text.runs[0].text.removeFirst(count)
            left -= count
            if text.runs[0].text.isEmpty { text.runs.removeFirst() }
        }
        return text.runs.isEmpty ? nil : (mark.1.flatMap { Int($0) }, text)
    }

    /// The first heading, or the first words.
    static func title(of nodes: [Node]) -> String {
        var first = ""
        for node in nodes {
            switch node {
            case .heading(_, let text): return line(text.string)
            case .paragraph(let text): if first.isEmpty { first = String(line(text.string).prefix(80)) }
            default: break
            }
        }
        return first
    }

    static func line(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    /// What parts of a text have to say apart from their words.
    static func isRaised(_ run: StoryRun, in text: StoryText) -> Bool { abs(run.style.rise) > text.size * 0.08 && run.style.size < text.size * 0.87 }
}
