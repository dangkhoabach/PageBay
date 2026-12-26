import CoreGraphics
import CoreText
import Foundation

/// Finds the ink on a page that the recogniser passed over: a number alone in
/// a cell, a short last line, the dots one writes on in a form.
struct Missed {
    private let width: Int, height: Int
    /// What was read, and the lines of tables, turn to paper.
    private var grey: [UInt8]

    /// A picture in grey, a byte for each pixel.
    init?(_ image: CGImage) {
        (width, height) = (image.width, image.height)
        guard image.bitsPerPixel == 8, let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return nil }
        let rowBytes = image.bytesPerRow
        grey = [UInt8](unsafeUninitializedCapacity: width * height) { [width, height] grey, count in
            for row in 0..<height { grey.baseAddress!.advanced(by: row * width).initialize(from: bytes + row * rowBytes, count: width) }
            count = width * height
        }
    }

    private func isDark(_ place: Int) -> Bool { grey[place] < 150 }

    /// Places that look like words and rows of dots, from 0 to 1, outside the
    /// boxes of the lines that were read.
    mutating func places(beside boxes: [CGRect]) -> (words: [CGRect], dots: [CGRect]) {
        let heights = boxes.map { $0.height * Double(height) }.sorted()
        guard !heights.isEmpty else { return ([], []) }
        let usual = heights[heights.count / 2]
        clearLines(longerThan: Int(usual * 2.2))
        for box in boxes {
            let grown = CGRect(x: box.minX * Double(width), y: (1 - box.maxY) * Double(height), width: box.width * Double(width), height: box.height * Double(height)).insetBy(dx: -usual * 0.15, dy: -usual * 0.1)
            clear(Int(grown.minX)..<Int(grown.maxX.rounded(.up)), Int(grown.minY)..<Int(grown.maxY.rounded(.up)))
        }
        func share(_ left: Int, _ top: Int, _ right: Int, _ bottom: Int) -> CGRect { CGRect(x: Double(left) / Double(width), y: 1 - Double(bottom) / Double(height), width: Double(right - left) / Double(width), height: Double(bottom - top) / Double(height)) }
        let words = groups(reach: max(2, Int(usual * 0.45))).filter { group in
            let (high, wide) = (Double(group.bottom - group.top), Double(group.right - group.left))
            return high > usual * 0.3 && high < usual * (wide > usual ? 1.7 : 1) && wide > usual * 0.12 && group.ink > Int(usual * usual * 0.03) && Double(group.ink) < high * wide * 0.75
                && Double(min(group.left, width - group.right)) > Double(width) * 0.03 && Double(min(group.top, height - group.bottom)) > Double(height) * 0.02
        }.map { share($0.left, $0.top, $0.right, $0.bottom) }.filter { place in
            // Right beside a line it is a letter of it that its box left out.
            place.width * Double(width) > usual * 2.5 || !boxes.contains { $0.minY < place.midY && $0.maxY > place.midY && max(place.minX - $0.maxX, $0.minX - place.maxX) * Double(width) < usual * 0.3 }
        }
        // As high as a line, with the dots at its foot.
        return (words, dots(usual).map { share($0.left, $0.bottom - Int(usual * 0.75), $0.right, $0.bottom + Int(usual * 0.25)) })
    }

    /// Small dots in a row, all as far from each other.
    private func dots(_ usual: Double) -> [(left: Int, right: Int, bottom: Int)] {
        let most = max(3, Int(usual * 0.22)), reach = Int(usual * 0.5)
        var specks: [(left: Int, right: Int, bottom: Int)] = [], isOpen: [Range<Int>: Int] = [:]
        for row in 0..<height {
            var next: [Range<Int>: Int] = [:], column = 0
            while column < width {
                guard grey[row * width + column] < 190 else { column += 1; continue }
                let start = column
                while column < width, grey[row * width + column] < 190 { column += 1 }
                let run = start..<column
                // How high the speck is by now; one that grows on is a letter.
                next[run] = (isOpen.first { $0.key.overlaps(run) }?.value ?? 0) + (run.count > most ? most : 1)
            }
            for (run, high) in isOpen where high <= most && !next.keys.contains(where: run.overlaps) { specks.append((run.lowerBound, run.upperBound, row)) }
            isOpen = next
        }
        var rows: [[(left: Int, right: Int, bottom: Int)]] = []
        for speck in specks.sorted(by: { $0.left < $1.left }) {
            if let index = rows.indices.last(where: { let last = rows[$0].last!; return speck.left - last.right < reach && speck.left >= last.right && abs(speck.bottom - last.bottom) < 3 }) { rows[index].append(speck) } else { rows.append([speck]) }
        }
        return rows.compactMap { row in
            guard row.count > 5 else { return nil }
            let steps = zip(row, row.dropFirst()).map { Double($1.left - $0.left) }, usual = steps.sorted()[steps.count / 2]
            guard steps.count(where: { abs($0 - usual) <= max(1.5, usual * 0.25) }) * 4 > steps.count * 3 else { return nil }
            return (row[0].left, row.last!.right, row.map(\.bottom).sorted()[row.count / 2])
        }
    }

    private mutating func clear(_ columns: Range<Int>, _ rows: Range<Int>) {
        let columns = columns.clamped(to: 0..<width)
        for row in rows.clamped(to: 0..<height) { for column in columns { grey[row * width + column] = 255 } }
    }

    /// The lines of tables, level and upright.
    private mutating func clearLines(longerThan length: Int) {
        func sweep(_ rows: Int, _ columns: Int, _ step: Int, _ next: Int) -> [Range<Int>] {
            var found: [Range<Int>] = []
            for row in 0..<rows {
                var start = -1, last = -1
                for column in 0...columns {
                    if column < columns, isDark(row * next + column * step) { if start < 0 { start = column }; last = column } else if start >= 0, column - last > 2 || column == columns {
                        if last - start >= length { found.append((row * columns + start)..<(row * columns + last + 1)) }
                        start = -1
                    }
                }
            }
            return found
        }
        let level = sweep(height, width, 1, width), upright = sweep(width, height, width, 1)
        // With the soft edge of the line.
        for run in level { clear(run.lowerBound % width..<run.upperBound - run.lowerBound / width * width, max(0, run.lowerBound / width - 1)..<run.lowerBound / width + 2) }
        for run in upright { clear(max(0, run.lowerBound / height - 1)..<run.lowerBound / height + 2, run.lowerBound % height..<run.upperBound - run.lowerBound / height * height) }
    }

    private typealias Group = (left: Int, top: Int, right: Int, bottom: Int, ink: Int)

    /// Letters next to each other, and the marks above and below them.
    private func groups(reach: Int) -> [Group] {
        let cell = 3, columns = width / cell + 1, rows = height / cell + 1, across = max(1, reach / cell), up = max(1, reach / cell / 3)
        var counts = [UInt8](repeating: 0, count: columns * rows)
        for row in 0..<height { for column in 0..<width where isDark(row * width + column) { counts[row / cell * columns + column / cell] += 1 } }
        var found: [Group] = [], waiting: [Int] = []
        for first in counts.indices where counts[first] > 1 {
            var group = Group(columns, rows, 0, 0, 0)
            waiting.append(first)
            group.ink += Int(counts[first])
            counts[first] = 0
            while let place = waiting.popLast() {
                let (row, column) = (place / columns, place % columns)
                group = (min(group.left, column), min(group.top, row), max(group.right, column + 1), max(group.bottom, row + 1), group.ink)
                for near in max(0, row - up)...min(rows - 1, row + up) {
                    for beside in max(0, column - across)...min(columns - 1, column + across) where counts[near * columns + beside] > 1 {
                        group.ink += Int(counts[near * columns + beside])
                        counts[near * columns + beside] = 0
                        waiting.append(near * columns + beside)
                    }
                }
            }
            found.append((group.left * cell, group.top * cell, min(width, group.right * cell), min(height, group.bottom * cell), group.ink))
        }
        return found
    }

    /// The places below each other on a sheet of their own, twice as large. A
    /// recogniser overlooks a lone digit, but not one that ends a line: each
    /// follows the same word.
    func sheet(of places: [CGRect]) -> (image: CGImage, rows: [CGRect])? {
        guard let data = CGDataProvider(data: Data(grey) as CFData), let image = CGImage(width: self.width, height: self.height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: self.width, space: CGColorSpaceCreateDeviceGray(),
                                                                                         bitmapInfo: [], provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        let size = CGSize(width: image.width, height: image.height), start = 170.0
        let parts = places.map { CGRect(x: $0.minX * size.width, y: (1 - $0.maxY) * size.height, width: $0.width * size.width, height: $0.height * size.height).insetBy(dx: -3, dy: -3).integral.intersection(CGRect(origin: .zero, size: size)) }
        let width = start + parts.map(\.width).max()! * 2 + 40, height = parts.reduce(40) { $0 + max(60, $1.height * 2) + 40 }
        guard let context = CGContext(data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        let word = CTLineCreateWithAttributedString(NSAttributedString(string: Self.word, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Times New Roman" as CFString, 56, nil)]))
        var top = height - 40, rows: [CGRect] = []
        for part in parts {
            guard let cut = image.cropping(to: part) else { return nil }
            let high = max(60, part.height * 2), place = CGRect(x: start, y: top - high / 2 - part.height, width: part.width * 2, height: part.height * 2)
            context.draw(cut, in: place)
            context.textPosition = CGPoint(x: 30, y: top - high / 2 - 18)
            context.setFillColor(gray: 0, alpha: 1)
            CTLineDraw(word, context)
            rows.append(CGRect(x: place.minX / width, y: place.minY / height, width: place.width / width, height: place.height / height))
            top -= high + 40
        }
        return context.makeImage().map { ($0, rows) }
    }

    private static let word = "STT"

    /// What the lines beside one of the rows say after the first word, if that
    /// is more than a speck.
    static func words(_ lines: [(text: String, from: Double)], in row: CGRect) -> String? {
        var words = lines.sorted { $0.from < $1.from }.flatMap { $0.text.replacingOccurrences(of: "×", with: "x").split(separator: " ").dropFirst($0.from < row.minX * 0.6 ? 1 : 0) }
        func isWord(_ word: Substring) -> Bool { word.contains { $0.isLetter || $0.isNumber } }
        while let last = words.last, !isWord(last) { words.removeLast() }
        guard let first = words.first, isWord(first) else { return nil }
        // What is left of a line or a stamp looks like many a letter, but not
        // like the ones that stand alone in a table.
        if words.count == 1, first.count(where: \.isLetter) == 1, first.count < 3, !"xXABCD".contains(first.first(where: \.isLetter)!) { return nil }
        if words.count == 1 {
            let signs = first.count { !$0.isLetter && !$0.isNumber }
            // Specks beside a number are read as points.
            if first.contains(where: \.isNumber), first.count <= 3, signs == 1, !first.hasSuffix("."), !first.hasSuffix(")") { return first.filter { $0.isLetter || $0.isNumber } }
            if signs * 3 > first.count { return first.hasSuffix(".") && signs == 1 ? String(first) : nil }
        }
        // The number eleven is taken for letters.
        if words.count == 1, first.count == 2, first != "II", first.allSatisfy({ "Il1i".contains($0) }) { return "11" }
        return words.joined(separator: " ")
    }
}
