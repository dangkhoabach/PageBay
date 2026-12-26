import CoreGraphics
import Foundation

extension CGPDFPage {
    /// From shares of the upright page, from the lower left, to the page's own
    /// measures.
    func own(_ share: CGRect) -> CGRect {
        let size = Recogniser.uprightSize(of: self)
        return CGRect(x: share.minX * size.width, y: share.minY * size.height, width: share.width * size.width, height: share.height * size.height)
            .applying(getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true).inverted())
    }
}

/// Finds what a document would list in its table of contents.
struct Headings {
    struct Piece {
        var page: Int
        /// In the page's own measures.
        var top: Double
        var bottom: Double
        var isHidden: Bool
        /// On the upright page, for what stands at the same place everywhere.
        var place: CGPoint
        var text: String
        /// Its first words, as far as they are bold.
        var boldPart: String
        var size: Double
        var isBold: Bool
        var isCentered: Bool
    }

    private static func isBlank(_ text: String) -> Bool { text.allSatisfy(\.isWhitespace) }

    static func pieces(of page: CGPDFPage, number: Int) -> [Piece] {
        PageLayout(page).blocks.filter { abs($0.angle) < 1 && !isBlank($0.text) }.map { block in
            // Small raised figures point to the foot of the page.
            let all = block.runs.filter { $0.style.rise <= 0 }, runs = all.filter { !isBlank($0.text) }, bold = all.prefix { $0.style.isBold || isBlank($0.text) }.map(\.text).joined()
            let size = Dictionary(grouping: runs, by: \.style.size).max { $0.value.reduce(0) { $0 + $1.text.count } < $1.value.reduce(0) { $0 + $1.text.count } }?.key ?? 12
            let top = page.own(CGRect(x: block.frame.minX, y: block.frame.maxY, width: 0, height: 0))
            let isUpright = page.rotationAngle % 360 == 0
            return Piece(page: number, top: isUpright ? top.minY : page.getBoxRect(.cropBox).maxY, bottom: isUpright ? page.own(block.frame).minY : 0, isHidden: block.isHidden, place: CGPoint(x: block.frame.midX, y: block.frame.midY), text: line(all.map(\.text).joined()), boldPart: line(bold), size: size,
                         isBold: runs.allSatisfy(\.style.isBold), isCentered: block.alignment == .center || abs(block.frame.midX - 0.5) < 0.04 && block.frame.width < 0.7)
        }
    }

    private static func line(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ").precomposedStringWithCanonicalMapping }

    /// Named parts first: "Phần", "Chương", "Mục", "Điều" of a law or contract.
    /// A document without them has titles that are larger, bold or numbered.
    static func outline(_ pieces: [Piece], pages: Int) -> [OutlineItem] {
        // What is on many pages at the same height is no title but a heading
        // of the paper; a line of dots is a table of contents already.
        var places: [String: Set<Int>] = [:]
        func key(_ piece: Piece) -> String { piece.text.filter { !$0.isNumber } + "|\(Int(piece.place.y * 40))" }
        for piece in pieces { places[key(piece), default: []].insert(piece.page) }
        let own = pieces.filter { piece in
            places[key(piece)]!.count <= max(2, pages / 10) && !piece.text.contains(/(\.\s?){5,}|…{2,}/) && piece.text.contains(where: \.isLetter)
        }
        let named = named(own)
        return tree(named.count > 1 ? named : titles(own))
    }

    private typealias Found = (level: Int, piece: Piece, title: String)

    private static func named(_ pieces: [Piece]) -> [Found] {
        let names = [["phần", "part"], ["chương", "chapter"], ["mục", "section"], ["tiểu mục"], ["điều", "article"]]
        var found: [Found] = [], index = 0
        while index < pieces.count {
            let piece = pieces[index]
            index += 1
            guard let match = piece.text.firstMatch(of: /^(?i)(phần|chương|mục|tiểu mục|điều|part|chapter|section|article)\s+(thứ\s+\p{L}+|[IVXLCDM]+|\d+[a-zđ]?|[A-Z])(?=[\s.:\-–—]|$)\s*([.:\-–—])?\s*(.*)$/) else { continue }
            let name = match.1.lowercased(), rest = String(match.4), level = names.firstIndex { $0.contains(name) }!
            // "Điều 5 của Luật này quy định …" only speaks of one.
            guard rest.isEmpty || match.3 != nil || piece.isBold || piece.boldPart.count > match.1.count + match.2.count else { continue }
            guard rest.first.map({ !$0.isLowercase || piece.isBold }) ?? true else { continue }
            var title = piece.boldPart.count > match.0.count - rest.count && !piece.isBold ? piece.boldPart : piece.text
            // The title below the number, and what does not fit on its line.
            var above = piece, isFirst = rest.isEmpty
            while level < 4, index < pieces.count, case let next = pieces[index], next.page == piece.page, next.text.count < 300, next.isBold || next.isCentered, abs(next.size - above.size) < 1.5,
                  next.text.firstMatch(of: /^(?i)(phần|chương|mục|tiểu mục|điều|part|chapter|section|article)\s+[\dIVX]/) == nil,
                  isFirst ? next.text.first?.isLowercase == false : next.text == next.text.uppercased() && title.dropFirst(match.0.count - rest.count).contains(where: \.isUppercase), above.bottom - next.top < next.size * 1.2 {
                title += (isFirst && match.3 == nil ? ". " : " ") + next.text
                (above, isFirst) = (next, false)
                index += 1
            }
            found.append((level, piece, title))
        }
        return found
    }

    private static func titles(_ pieces: [Piece]) -> [Found] {
        var letters: [Double: Int] = [:]
        for piece in pieces { letters[(piece.size * 2).rounded() / 2, default: 0] += piece.text.count }
        guard let body = letters.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key else { return [] }
        let short = pieces.filter { $0.text.count { $0.isLetter } > 3 && $0.text.count < 160 && !($0.text.hasSuffix(".") && $0.text.count > 70) && !$0.text.hasSuffix(",") && !$0.text.hasSuffix(";") }
        func isLarge(_ piece: Piece) -> Bool { piece.size > body * (piece.isHidden ? 1.35 : 1.12) }
        let large = short.filter(isLarge), sizes = Array(Set(large.map { $0.size.rounded() })).sorted(by: >).prefix(3)
        var found: [Found] = []
        for piece in short {
            if isLarge(piece) {
                found.append((sizes.firstIndex { $0 <= piece.size.rounded() } ?? sizes.count - 1, piece, piece.text))
            } else if piece.isBold, let number = piece.text.firstMatch(of: /^(\d+(?:\.\d+)*|[IVX]+|[A-Z])[.)]?\s+\S/) {
                found.append((sizes.count + number.1.count { $0 == "." }, piece, piece.text))
            }
        }
        return found
    }

    private static func tree(_ found: [Found]) -> [OutlineItem] {
        let found = Array(found.prefix(2000))
        func below(_ range: Range<Int>) -> [OutlineItem] {
            var items: [OutlineItem] = [], at = range.lowerBound
            while at < range.upperBound {
                let (level, piece, title) = found[at], end = found[(at + 1)..<range.upperBound].firstIndex { $0.level <= level } ?? range.upperBound
                items.append(OutlineItem(title: shortened(title), page: piece.page, top: piece.top + 4, isOpen: level < 2 || found.count < 60, kids: below((at + 1)..<end)))
                at = end
            }
            return items
        }
        return below(found.indices)
    }

    private static func shortened(_ title: String) -> String {
        guard title.count > 120 else { return title }
        return title.prefix(120).split(separator: " ").dropLast().joined(separator: " ") + "…"
    }
}

extension Workspace {
    func headings(of file: OpenedPDF, progress: (Int, Int) -> Void) throws -> [OutlineItem] {
        guard let document = CGPDFDocument(file.url as CFURL) else { throw Failure(.damaged) }
        var pieces: [Headings.Piece] = []
        for number in 1...max(1, file.pageCount) {
            autoreleasepool { if let page = document.page(at: number) { pieces += Headings.pieces(of: page, number: number) } }
            progress(number, file.pageCount)
        }
        return Headings.outline(pieces, pages: file.pageCount)
    }
}
