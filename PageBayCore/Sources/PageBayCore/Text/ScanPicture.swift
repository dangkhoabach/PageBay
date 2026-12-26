import CoreGraphics
import Foundation

/// What the picture of a scanned page tells about its words, which a
/// recogniser does not: where they stand, how they lean, and their colours.
final class ScanPicture {
    private let context: CGContext
    private let bytes: UnsafeMutablePointer<UInt8>
    private let width: Int
    private let height: Int
    private let scale: Double
    /// How light each pixel is, row by row from the top.
    private let greys: [UInt8]

    init?(_ page: CGPDFPage, size: CGSize, transform: CGAffineTransform) {
        scale = min(2, 3000 / max(size.width, size.height, 1))
        (width, height) = (Int(size.width * scale), Int(size.height * scale))
        guard width > 8, height > 8, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), let data = context.data else { return nil }
        self.context = context
        bytes = data.assumingMemoryBound(to: UInt8.self)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.concatenate(transform)
        context.drawPDFPage(page)
        greys = [UInt8](unsafeUninitializedCapacity: width * height) { [bytes, width, height] greys, count in
            for index in 0..<width * height { greys[index] = UInt8((Int(bytes[index * 4]) + Int(bytes[index * 4 + 1]) + Int(bytes[index * 4 + 2])) / 3) }
            count = width * height
        }
    }

    /// The pixels of a part of the page, rows from the top.
    private func area(_ frame: CGRect) -> (columns: Range<Int>, rows: Range<Int>)? {
        let left = max(0, Int(frame.minX * scale)), right = min(width, Int(frame.maxX * scale)), top = max(0, height - Int(frame.maxY * scale)), bottom = min(height, height - Int(frame.minY * scale))
        return right - left > 4 && bottom - top > 4 ? (left..<right, top..<bottom) : nil
    }

    private func darkness(_ column: Int, _ row: Int) -> Int {
        765 - Int(greys[row * width + column]) * 3
    }

    /// Nothing but paper, or a speck on it.
    func isBlank(_ frame: CGRect) -> Bool {
        guard let (columns, rows) = area(frame) else { return true }
        let dark = rows.reduce(0) { count, row in count + columns.count { greys[row * width + $0] < 140 } }
        return dark * 100 < rows.count * columns.count
    }

    /// The lines drawn on the paper, level and upright, as if the paper had
    /// lain straight.
    lazy var rules: [Rule] = {
        let rules = lines(isLevel: true) + lines(isLevel: false), middle = CGPoint(x: Double(width) / scale / 2, y: Double(height) / scale / 2)
        func isLevel(_ rule: Rule) -> Bool { abs(rule.end.x - rule.start.x) > abs(rule.end.y - rule.start.y) }
        func length(_ rule: Rule) -> Double { hypot(rule.end.x - rule.start.x, rule.end.y - rule.start.y) }
        func lean(_ rule: Rule) -> Double { isLevel(rule) ? (rule.end.y - rule.start.y) / (rule.end.x - rule.start.x) : (rule.end.x - rule.start.x) / (rule.start.y - rule.end.y) }
        // Short ones are too coarse to tell.
        let long = rules.filter { length($0) > 100 }.sorted { lean($0) < lean($1) }, whole = long.reduce(0) { $0 + length($1) }
        var seen = 0.0
        let tilt = long.first { seen += length($0); return seen >= whole / 2 }.map(lean) ?? 0
        let levels = rules.filter(isLevel)
        // Letters below each other can look like a line. One of a table meets
        // those across it.
        return rules.filter { rule in
            isLevel(rule) || length(rule) > 40 || levels.contains { level in
                level.start.x < rule.start.x + 8 && level.end.x > rule.start.x - 8 && level.start.y < max(rule.start.y, rule.end.y) + 8 && level.start.y > min(rule.start.y, rule.end.y) - 8
            }
        }.map { rule in
            var rule = rule
            let x = (rule.start.x + rule.end.x) / 2, y = (rule.start.y + rule.end.y) / 2
            if isLevel(rule) { (rule.start.y, rule.end.y) = (y - (x - middle.x) * tilt, y - (x - middle.x) * tilt) } else { (rule.start.x, rule.end.x) = (x + (y - middle.y) * tilt, x + (y - middle.y) * tilt) }
            return rule
        }
    }()

    private func lines(isLevel: Bool) -> [Rule] {
        let along = isLevel ? width : height, across = isLevel ? height : width
        // The page on its side, so that upright lines lie in one piece too.
        let map = isLevel ? greys : [UInt8](unsafeUninitializedCapacity: width * height) { [greys, width, height] map, count in
            greys.withUnsafeBufferPointer { greys in
                for top in stride(from: 0, to: height, by: 32) {
                    for column in 0..<width { for row in top..<min(top + 32, height) { map[column * height + row] = greys[row * width + column] } }
                }
            }
            count = width * height
        }
        return map.withUnsafeBufferPointer { map in
            Self.chains(in: map, along: along, across: across, scale: scale).compactMap { chain -> Rule? in
                let length = chain.to - chain.from, thickness = Double(chain.pixels) / Double(length)
                // The feet of letters can make a short line, the edge of the
                // paper a long one.
                guard length >= Int((isLevel ? 28 : 14) * scale), thickness <= 3.2 * scale, abs(chain.first - chain.last) < Double(length) * 0.05 + 3,
                      min(chain.first, Double(across) - chain.first) > 10 * scale else { return nil }
                let lean = (chain.last - chain.first) / Double(length)
                guard length > Int(100 * scale) || Self.isFree(chain, lean, in: map, along: along, across: across) else { return nil }
                func end(_ place: Int, _ row: Double, by way: Int) -> Int { Self.end(from: place, row, lean, by: way, in: map, along: along, across: across, span: Int(8 * scale)) }
                let from = end(chain.from, chain.first, by: -1), to = end(chain.to - 1, chain.last, by: 1) + 1
                func point(_ place: Int, _ row: Double) -> CGPoint {
                    isLevel ? CGPoint(x: Double(place) / scale, y: (Double(height) - row) / scale) : CGPoint(x: row / scale, y: Double(height - place) / scale)
                }
                return Rule(start: point(from, chain.first + Double(from - chain.from) * lean), end: point(to, chain.last + Double(to - chain.to) * lean), width: max(0.5, thickness / scale), ink: [0], stream: 0, commands: nil)
            }
        }
    }

    /// Dark pixels in a row, on one row of the map or a few below each other.
    private struct Chain { var from: Int, to: Int, first: Double, last: Double, row: Int, pixels: Int }

    private static func chains(in map: UnsafeBufferPointer<UInt8>, along: Int, across: Int, scale: Double) -> [Chain] {
        let reach = max(4, Int(4 * scale)) * along, shortest = Int(14 * scale)
        var open: [Chain] = [], done: [Chain] = [], runs: [(from: Int, to: Int)] = []
        for row in 0..<across {
            runs.removeAll(keepingCapacity: true)
            var start = -1, last = -1, place = 0, offset = row * along
            while place < along {
                let own = map[offset]
                // Paper on one side of it is enough: words may touch the other.
                // Letters are left out by their length, dark areas by how thick
                // they are.
                if own < 187, offset < reach || offset + reach >= map.count || map[offset - reach] > own + 30 || map[offset + reach] > own + 30 {
                    if start < 0 { start = place }
                    last = place
                } else if start >= 0, place - last > 2 {
                    if last + 1 - start >= shortest { runs.append((start, last + 1)) }
                    start = -1
                }
                place += 1
                offset += 1
            }
            if start >= 0, last + 1 - start >= shortest { runs.append((start, last + 1)) }
            if let first = open.first, row - first.row > 2 || !runs.isEmpty {
                done += open.filter { row - $0.row > 2 }
                open.removeAll { row - $0.row > 2 }
            }
            for run in runs {
                let middle = Double(row) + 0.5
                guard let index = open.firstIndex(where: { run.from < $0.to + 8 && run.to > $0.from - 8 }) else {
                    open.append(Chain(from: run.from, to: run.to, first: middle, last: middle, row: row, pixels: run.to - run.from))
                    continue
                }
                // A tilted line goes on a row further at one of its ends.
                if run.from < open[index].from - 3 { (open[index].from, open[index].first) = (run.from, middle) }
                if run.to > open[index].to + 3 { (open[index].to, open[index].last) = (run.to, middle) }
                open[index].row = row
                open[index].pixels += run.to - run.from
            }
        }
        return done + open
    }

    /// Feet and heads of letters in a row have the rest of the letters on one
    /// side.
    private static func isFree(_ chain: Chain, _ lean: Double, in map: UnsafeBufferPointer<UInt8>, along: Int, across: Int) -> Bool {
        let length = chain.to - chain.from, beside = 4 + chain.pixels / length / 2
        var free = 0
        for place in chain.from..<chain.to {
            let row = Int(chain.first + Double(place - chain.from) * lean)
            if row >= beside, row + beside < across, map[(row - beside) * along + place] > 187, map[(row + beside) * along + place] > 187 { free += 1 }
        }
        return free * 4 > length * 3
    }

    /// A worn line goes on as long as more than half of it is there.
    private static func end(from place: Int, _ row: Double, _ lean: Double, by way: Int, in map: UnsafeBufferPointer<UInt8>, along: Int, across: Int, span: Int) -> Int {
        var end = place, seen = [Bool](repeating: true, count: span), dark = span, step = 0
        while true {
            step += 1
            let own = place + step * way, middle = Int(row + Double(step * way) * lean)
            guard own >= 0, own < along, middle >= 2, middle + 2 < across else { return end }
            var isDark = false
            for row in middle - 2...middle + 2 where map[row * along + own] < 200 { isDark = true }
            dark += (isDark ? 1 : 0) - (seen[step % span] ? 1 : 0)
            seen[step % span] = isDark
            if dark * 5 < span * 3 { return end }
            if isDark { end = own }
        }
    }

    /// How much higher than its box says a line really stands: below the feet
    /// of its letters is hardly any ink.
    func lift(_ left: Double, _ right: Double, base: Double, size: Double) -> Double {
        guard let (columns, rows) = area(CGRect(x: left, y: base - size * 0.4, width: right - left, height: size * 1.3)) else { return 0 }
        let sums = rows.map { row in columns.reduce(0) { $0 + darkness($1, row) } }
        let least = sums.min()!, most = sums.max()!
        guard most > least, let foot = sums.lastIndex(where: { Double($0 - least) > Double(most - least) * 0.45 }) else { return 0 }
        let lift = Double(height - rows.lowerBound - foot - 1) / scale - base
        return abs(lift) < size * 0.3 ? lift : 0
    }

    /// How thick its strokes are for its size: ink for each edge.
    func stroke(_ left: Double, _ right: Double, base: Double, size: Double) -> Double {
        guard let (columns, rows) = area(CGRect(x: left, y: base, width: right - left, height: size * 0.68)) else { return 0 }
        var ink = 0, edges = 0
        for row in rows {
            var before = 0
            for column in columns {
                let dark = darkness(column, row)
                ink += dark < 150 ? 0 : dark
                edges += abs(dark - before) < 60 ? 0 : abs(dark - before)
                before = dark
            }
        }
        return edges == 0 ? 0 : Double(ink) / Double(edges) / scale / size
    }

    /// Stems of upright letters fall on few columns; those of italic ones do
    /// once the line is pushed back.
    func isItalic(_ left: Double, _ right: Double, base: Double, size: Double) -> Bool {
        guard right - left > size * 2, let (columns, rows) = area(CGRect(x: left, y: base, width: right - left, height: size * 0.68)) else { return false }
        func sharpness(_ lean: Double) -> Double {
            var sums = [Int](repeating: 0, count: columns.count + rows.count)
            for row in rows {
                let shift = Int((Double(rows.upperBound - row) * lean).rounded())
                for column in columns { sums[column - columns.lowerBound + rows.count - shift] += darkness(column, row) }
            }
            return zip(sums, sums.dropFirst()).reduce(0) { $0 + pow(Double($1.0 - $1.1), 2) }
        }
        return max(sharpness(0.24), sharpness(0.3)) > sharpness(0) * 1.15
    }

    /// The colours of the paper and of the ink.
    func shades(_ frame: CGRect) -> (paper: CGColor, ink: [Double]) {
        guard let (columns, rows) = area(frame) else { return (CGColor(gray: 1, alpha: 1), [0]) }
        // Counted by how dark they are, with their sum for each colour.
        var counts = [Int](repeating: 0, count: 766), sums = [SIMD3<Int>](repeating: .zero, count: 766)
        for row in rows {
            for column in columns {
                let place = (row * width + column) * 4, dark = darkness(column, row)
                counts[dark] += 1
                sums[dark] &+= SIMD3(Int(bytes[place]), Int(bytes[place + 1]), Int(bytes[place + 2]))
            }
        }
        /// Of the pixels from one share of them to another, the darkest first.
        func mean(_ from: Double, _ to: Double) -> [Double] {
            let total = Double(columns.count * rows.count)
            var seen = 0.0, sum = SIMD3<Int>.zero, count = 0
            for dark in counts.indices.reversed() where counts[dark] > 0 {
                if seen >= from * total || seen + Double(counts[dark]) > from * total {
                    sum &+= sums[dark]
                    count += counts[dark]
                }
                seen += Double(counts[dark])
                if seen >= to * total { break }
            }
            return (0..<3).map { Double(sum[$0]) / Double(max(1, count)) / 255 }
        }
        let paper = mean(0.55, 0.85), ink = mean(0, 0.02)
        return (CGColor(srgbRed: paper[0], green: paper[1], blue: paper[2], alpha: 1), ink.max()! - ink.min()! < 0.12 ? [ink.reduce(0, +) / 3] : ink)
    }
}
