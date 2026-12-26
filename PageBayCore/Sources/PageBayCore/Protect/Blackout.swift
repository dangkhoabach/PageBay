import CoreGraphics
import Foundation
import PDFKit

extension StreamWriter {
    /// The boxes themselves, over a page that has nothing under them. A link
    /// there would tell what it led to.
    mutating func cover(_ number: Int, with blackout: Blackout) throws {
        guard case .value(var item as [String: Any])? = changes[objects.pages[number - 1]] else { throw Failure(.damaged) }
        let page = blackout.page
        let areas = blackout.boxes.map { "\($0.minX.written) \($0.minY.written) \($0.width.written) \($0.height.written) re f\n" }.joined()
        let own = item["/Contents"].map { objects.value($0) as? [Any] ?? [$0] } ?? []
        item["/Contents"] = own + [try add(Data("q\n\(page.transform.inverted().command)\n0 g\n\(areas)Q\n".utf8))]
        if let links = item["/Annots"] as? [[String: Any]] {
            item["/Annots"] = links.filter { link in
                guard let n = (objects.value(link["/Rect"]) as? [Any])?.compactMap({ (objects.value($0) as? NSNumber)?.doubleValue }), n.count == 4 else { return false }
                let frame = CGRect(x: min(n[0], n[2]), y: min(n[1], n[3]), width: abs(n[2] - n[0]), height: abs(n[3] - n[1])).applying(page.transform)
                return !blackout.boxes.contains { $0.intersects(frame) }
            }
        }
        changes[objects.pages[number - 1]] = .value(item)
    }
}

/// Takes what lies under black boxes out of a page and leaves the rest of the
/// page as it is. Nothing is made of a page of which it cannot be told for
/// certain what is under the boxes.
struct Blackout {
    /// What the pages that become pictures are drawn with. Letters after a gap
    /// are moved to its nearest dot: a place to a hundredth of a point would
    /// tell how wide the hidden words were.
    static let dot = 72.0 / 200

    /// Commands in the place of one, and whether they draw.
    private typealias Words = (data: Data, isDrawn: Bool)

    let page: PageGlyphs
    /// On the upright page, in points.
    let boxes: [CGRect]
    private var words: [Int: [Int: Words]] = [:]
    private var removed: Set<Int> = []
    private var images: [DrawnPicture] = []

    /// nil when the page has to become a picture.
    init?(_ source: CGPDFPage, _ shares: [CGRect]) {
        let size = Recogniser.uprightSize(of: source)
        boxes = shares.map { CGRect(x: $0.minX * size.width, y: $0.minY * size.height, width: $0.width * size.width, height: $0.height * size.height) }
        page = PageGlyphs(source, watching: boxes)
        guard !page.isUnsure, page.fontNames.allSatisfy({ !$0.name.isEmpty }), takeLetters(), takeShapes(), takePictures() else { return nil }
    }

    /// Fonts with letters that were only under the boxes, as far as this page
    /// goes, and whether something is still written with them.
    var tellingFonts: [String: Bool] {
        func signs(_ glyphs: some Sequence<Int>) -> Set<[Int]> {
            Set(glyphs.map { index in
                let glyph = page.glyphs[index]
                guard case let operand? = page.streams[glyph.stream].content.commands[glyph.command].operands.last else { return [] }
                var item = operand
                if case .array(let list) = operand { item = list[glyph.piece] }
                guard case .string(let bytes) = item else { return [] }
                return [glyph.font] + bytes[glyph.bytes].map(Int.init)
            })
        }
        let left = signs(page.glyphs.indices.filter { !removed.contains($0) }), fonts = Set(left.map(\.first))
        return signs(removed).subtracting(left).reduce(into: [:]) { telling, sign in
            guard let index = sign.first else { return }
            let place = page.fontNames[index], font = page.streams[place.stream].resources?.dictionary("Font")?.dictionary(place.name)
            let name = "/" + (font?.name("BaseFont") ?? "")
            telling[name] = telling[name] == true || fonts.contains(index)
        }
    }

    // MARK: - Letters

    private mutating func takeLetters() -> Bool {
        let sheet = CGRect(origin: .zero, size: page.size).insetBy(dx: -20, dy: -20)
        var base = 0, touched: Set<Int> = [], bases: [Int] = []
        for (index, glyph) in page.glyphs.enumerated() {
            if !page.accents.contains(index) { base = index }
            bases.append(base)
            // What nobody sees goes too, unless it is there to be searched.
            if boxes.contains(where: { isTouched(glyph, by: $0, isType3: page.fonts[glyph.font].isType3) }) || glyph.isHidden && !page.isScan || !sheet.contains(glyph.origin) { touched.insert(base) }
        }
        removed = Set(page.glyphs.indices.filter { touched.contains(bases[$0]) })
        guard !removed.isEmpty else { return true }
        let isDrawnByHand = page.glyphs.contains { glyph in page.fonts[glyph.font].isType3 && boxes.contains { isTouched(glyph, by: $0, isType3: true) } }
        return !isDrawnByHand && rewriteTexts()
    }

    /// The body of the letter counts, not a tail that reaches into the box from
    /// the line above: such a letter can be read beside it.
    private func isTouched(_ glyph: Glyph, by box: CGRect, isType3: Bool) -> Bool {
        let isLow = glyph.text.contains { ",;_„‚¸.…".contains($0) }
        let size = isType3 ? max(glyph.size, hypot(glyph.end.x - glyph.origin.x, glyph.end.y - glyph.origin.y)) : glyph.size
        var (low, high) = isType3 ? (-1.0, 1.5) : glyph.text.contains("\u{FFFD}") || glyph.text.isEmpty ? (-0.3, 1.0) : (isLow ? -0.22 : 0, 0.7)
        // Mirrored: up may be down.
        if glyph.isFixed { low = min(low, -high) }
        let up = CGVector(dx: -sin(glyph.angle * .pi / 180) * size, dy: cos(glyph.angle * .pi / 180) * size)
        func corner(_ base: CGPoint, _ share: Double) -> CGPoint { CGPoint(x: base.x + up.dx * share, y: base.y + up.dy * share) }
        return Self.touches([corner(glyph.origin, low), corner(glyph.end, low), corner(glyph.end, high), corner(glyph.origin, high)], box)
    }

    /// Whether a box and something with four straight sides have a part in
    /// common.
    static func touches(_ corners: [CGPoint], _ box: CGRect) -> Bool {
        let others = [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)]
        var sides = [CGVector(dx: 1, dy: 0), CGVector(dx: 0, dy: 1)]
        for number in 0..<4 {
            let (here, next) = (corners[number], corners[(number + 1) % 4])
            sides.append(CGVector(dx: here.y - next.y, dy: next.x - here.x))
        }
        return sides.allSatisfy { side in
            let length = hypot(side.dx, side.dy)
            guard length > 1e-9 else { return true }
            let one = corners.map { ($0.x * side.dx + $0.y * side.dy) / length }, other = others.map { ($0.x * side.dx + $0.y * side.dy) / length }
            return one.max()! > other.min()! + 0.05 && other.max()! > one.min()! + 0.05
        }
    }

    /// How far the letters after a gap move along their line.
    private func shifts() -> [Int: Double] {
        struct Line: Hashable { var angle: Int, base: Int }
        func place(_ glyph: Glyph) -> (along: Double, across: Double) {
            let angle = glyph.angle * .pi / 180
            return (glyph.origin.x * cos(angle) + glyph.origin.y * sin(angle), glyph.origin.y * cos(angle) - glyph.origin.x * sin(angle))
        }
        var lines: [Line: [Int]] = [:], shifts: [Int: Double] = [:]
        for (index, glyph) in page.glyphs.enumerated() {
            let (_, across) = place(glyph)
            lines[Line(angle: Int(glyph.angle.rounded()), base: Int((across / 2).rounded())), default: []].append(index)
        }
        for (line, members) in lines where members.contains(where: removed.contains) {
            // A raised letter counts to the line, wherever the two were parted.
            let near = members + (lines[Line(angle: line.angle, base: line.base - 1)] ?? []) + (lines[Line(angle: line.angle, base: line.base + 1)] ?? [])
            var isAfterGap = false, shift: Double?
            for index in near.sorted(by: { place(page.glyphs[$0]).along < place(page.glyphs[$1]).along }) {
                if removed.contains(index) { isAfterGap = true } else {
                    if isAfterGap {
                        let along = place(page.glyphs[index]).along
                        shift = (along / Self.dot).rounded() * Self.dot - along
                    }
                    isAfterGap = false
                    if let shift { shifts[index] = shift }
                }
            }
        }
        return shifts
    }

    /// Every text with a letter that goes or moves is written anew, each run of
    /// letters with a place of its own: the steps between the old ones would
    /// tell where the hidden words began and ended.
    private mutating func rewriteTexts() -> Bool {
        let shifts = shifts(), shows = Dictionary(uniqueKeysWithValues: page.shows.enumerated().map { ([$1.stream, $1.command], $0) })
        var glyphs: [[Int]: [Int]] = [:]
        for index in page.glyphs.indices { glyphs[[page.glyphs[index].stream, page.glyphs[index].command], default: []].append(index) }
        let changed = Set((Array(removed) + Array(shifts.keys)).map { [page.glyphs[$0].stream, page.glyphs[$0].command] })
        for (stream, commands) in Dictionary(grouping: changed, by: { $0[0] }) {
            let content = page.streams[stream].content
            var begun: Int?
            for (end, command) in content.commands.enumerated() {
                if command.name == "BT" { begun = end }
                guard command.name == "ET", let begin = begun else { continue }
                begun = nil
                guard commands.contains(where: { (begin...end).contains($0[1]) }) else { continue }
                var data = Data("BT\n".utf8), state = DrawingState(), isDrawn = false
                for number in begin + 1..<end {
                    let command = content.commands[number]
                    words[stream, default: [:]][number] = (Data(), false)
                    let isSetting = state.take(number, of: content)
                    switch command.name {
                    case "Tj", "TJ", "'", "\"":
                        guard let show = shows[[stream, number]], let written = written(page.shows[show], command, glyphs[[stream, number]] ?? [], shifts) else { return false }
                        if written.isEmpty { continue }
                        data += state.words + written
                        (state, isDrawn) = (DrawingState(), true)
                    case "Td", "Tm", "T*", "BMC", "BDC", "EMC", "MP", "DP": continue
                    default: guard isSetting, command.name != "cm" else { return false }
                    }
                }
                words[stream, default: [:]][begin] = (data + state.words + Data("ET".utf8), true)
                if !isDrawn { words[stream]?[begin] = (state.words, false) }
                words[stream, default: [:]][end] = (Data(), false)
            }
            // A text that never ends.
            if let begun, commands.contains(where: { $0[1] > begun }) { return false }
        }
        return true
    }

    /// The letters of a command that stay.
    private func written(_ show: Show, _ command: ContentStream.Command, _ glyphs: [Int], _ shifts: [Int: Double]) -> Data? {
        guard let operand = command.operands.last else { return Data() }
        let items: [ContentStream.Operand] = if case .array(let list) = operand { list } else { [operand] }
        let s = show.transform
        guard abs(s.a * s.d - s.b * s.c) > 1e-12 else { return nil }
        var text = "", place = 0.0, open: Double?, step = "", next = glyphs[...]
        for (piece, item) in items.enumerated() {
            switch item {
            case .number(let value):
                place -= value * show.unit
                // Told only between letters that both stay.
                if open != nil { step += value.written + " " }
            case .string(let bytes):
                while let index = next.first, page.glyphs[index].piece == piece {
                    next = next.dropFirst()
                    let glyph = page.glyphs[index]
                    defer { place += glyph.step * show.unit }
                    if removed.contains(index) {
                        if open != nil { text += "] TJ\n" }
                        (open, step) = (nil, "")
                        continue
                    }
                    let shift = shifts[index] ?? 0
                    if open != shift {
                        if open != nil { text += "] TJ\n" }
                        let angle = glyph.angle * .pi / 180, move = s.concatenating(CGAffineTransform(translationX: shift * cos(angle), y: shift * sin(angle))).concatenating(s.inverted())
                        let matrix = CGAffineTransform(translationX: place, y: 0).concatenating(show.matrix).concatenating(move)
                        text += "\(matrix.numbers) Tm ["
                        (open, step) = (shift, "")
                    }
                    text += step + Array(bytes[glyph.bytes]).hexadecimal
                    step = ""
                }
            default: continue
            }
        }
        if open != nil { text += "] TJ\n" }
        return next.isEmpty ? Data(text.utf8) : nil
    }

    // MARK: - Lines and areas

    private mutating func takeShapes() -> Bool {
        for shape in page.shapes {
            guard let new = cut(shape) else { return false }
            guard let new else { continue }
            let own: Set = ["m", "l", "h", "c", "v", "y", "re", "W", "W*", "n", "S", "s", "f", "F", "f*", "B", "B*", "b", "b*", "sh"], commands = page.streams[shape.stream].content.commands
            guard shape.commands.allSatisfy({ own.contains(commands[$0].name) }) else { return false }
            for number in shape.commands { words[shape.stream, default: [:]][number] = (Data(), false) }
            words[shape.stream, default: [:]][shape.commands.upperBound - 1] = (new, !new.isEmpty && !shape.isClip)
        }
        return true
    }

    /// nil when it cannot be told; a nil inside when nothing has to change.
    /// A straight line with both ends beside the boxes says nothing about what
    /// is under them: one sees where it goes in and comes out.
    private func cut(_ shape: Shape) -> Data?? {
        let hull = shape.hull
        // Of what is drawn in such a clip, nothing is seen beside the box.
        if boxes.contains(where: { $0.contains(hull) }) { return .some(.some(Data((shape.isClip ? "0 0 0 0 re W n" : "").utf8))) }
        if shape.isPattern { return nil }
        let touched = boxes.filter { $0.intersects(hull) }
        if shape.pieces.contains(where: { piece in piece.isCurved && touched.contains { $0.intersects(piece.hull.insetBy(dx: -shape.reach - 0.1, dy: -shape.reach - 0.1)) } }) { return nil }
        func isHidden(_ point: CGPoint) -> Bool { touched.contains { $0.insetBy(dx: 0.05, dy: 0.05).contains(point) } }
        let corners = shape.frames.flatMap(Self.corners) + shape.pieces.flatMap { [$0.from, $0.to] }
        guard corners.contains(where: isHidden) else { return .some(nil) }

        let t = shape.transform, isLevel = abs(t.b) + abs(t.c) < 1e-6 * (abs(t.a) + abs(t.d)) || abs(t.a) + abs(t.d) < 1e-6 * (abs(t.b) + abs(t.c))
        guard abs(t.a * t.d - t.b * t.c) > 1e-12, isLevel || shape.frames.isEmpty else { return nil }
        let back = t.inverted(), paint = page.streams[shape.stream].content.commands[shape.commands.upperBound - 1].name
        func written(_ points: [CGPoint]) -> String { points.enumerated().map { let point = $1.applying(back); return "\(point.x.written(6)) \(point.y.written(6)) \($0 == 0 ? "m" : "l") " }.joined() }

        if shape.isStroked {
            guard !shape.isFilled, !shape.isClip else { return nil }
            let sides = shape.pieces.map { ($0.from, $0.to) } + shape.frames.flatMap { frame in let c = Self.corners(frame); return (0..<4).map { (c[$0], c[($0 + 1) % 4]) } }
            var data = "", last: CGPoint?
            for (from, to) in sides {
                guard let (start, end) = Self.outside(from, to, touched) else { continue }
                data += start == last ? String(written([start, end]).drop { $0 != "m" }.dropFirst(2)) : written([start, end])
                last = end
            }
            return .some(.some(Data((data.isEmpty ? "" : data + "S").utf8)))
        }
        var frames = shape.frames
        if frames.isEmpty, let frame = Self.frame(shape.pieces) { frames = [frame] } else if !shape.pieces.isEmpty { return nil }
        if shape.isClip {
            // The clip grows to the edge of the box, where only black is seen.
            guard !shape.isFilled, frames.count == 1 else { return nil }
            var frame = frames[0]
            for box in touched {
                while let corner = Self.corners(frame).first(where: box.insetBy(dx: 0.05, dy: 0.05).contains) {
                    let isRight = corner.x == frame.maxX, isTop = corner.y == frame.maxY, across = isRight ? box.maxX - corner.x : corner.x - box.minX, up = isTop ? box.maxY - corner.y : corner.y - box.minY
                    frame = across < up ? CGRect(x: frame.minX - (isRight ? 0 : across), y: frame.minY, width: frame.width + across, height: frame.height) : CGRect(x: frame.minX, y: frame.minY - (isTop ? 0 : up), width: frame.width, height: frame.height + up)
                }
            }
            return .some(.some(Data((written(Self.corners(frame)) + "h W n").utf8)))
        }
        var data = ""
        for frame in frames {
            var areas = [frame], notches: [[CGPoint]] = []
            for box in touched {
                if notches.contains(where: { $0.contains(where: box.contains) }) { return nil }
                areas = areas.flatMap { area -> [CGRect] in
                    let inside = Self.corners(area).filter(box.insetBy(dx: 0.05, dy: 0.05).contains)
                    guard !inside.isEmpty else { return [area] }
                    if inside.count == 1 {
                        notches.append(Self.notched(area, box, inside[0]))
                        return []
                    }
                    if inside.count == 4 { return [] }
                    // One end of it: what is left has straight sides again.
                    let isAcross = inside[0].y != inside[1].y
                    if isAcross { return [inside[0].x == area.minX ? CGRect(x: box.maxX, y: area.minY, width: area.maxX - box.maxX, height: area.height) : CGRect(x: area.minX, y: area.minY, width: box.minX - area.minX, height: area.height)] }
                    return [inside[0].y == area.minY ? CGRect(x: area.minX, y: box.maxY, width: area.width, height: area.maxY - box.maxY) : CGRect(x: area.minX, y: area.minY, width: area.width, height: box.minY - area.minY)]
                }
            }
            for area in areas { data += written(Self.corners(area)) + "h " }
            for notch in notches { data += written(notch) + "h " }
        }
        return .some(.some(Data((data.isEmpty ? "" : data + paint).utf8)))
    }

    private static func corners(_ frame: CGRect) -> [CGPoint] {
        [CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.maxY), CGPoint(x: frame.minX, y: frame.maxY)]
    }

    /// The box that four or three straight lines draw.
    private static func frame(_ pieces: [Shape.Piece]) -> CGRect? {
        let drawn = pieces.filter { $0.from != $0.to }, points = drawn.map(\.from) + (drawn.last.map { [$0.to] } ?? [])
        guard (3...4).contains(drawn.count), zip(drawn, drawn.dropFirst()).allSatisfy({ $0.to == $1.from }), drawn.count == 3 || points[0] == points[4] else { return nil }
        let hull = drawn.reduce(CGRect.null) { $0.union($1.hull) }, corners = corners(hull)
        let isBox = corners.allSatisfy { corner in points.contains { abs($0.x - corner.x) + abs($0.y - corner.y) < 0.01 } } && drawn.allSatisfy { abs($0.from.x - $0.to.x) < 0.01 || abs($0.from.y - $0.to.y) < 0.01 }
        return isBox ? hull : nil
    }

    /// An area without one of its corners.
    private static func notched(_ area: CGRect, _ box: CGRect, _ corner: CGPoint) -> [CGPoint] {
        let x = corner.x == area.minX ? box.maxX : box.minX, y = corner.y == area.minY ? box.maxY : box.minY
        let corners = corners(area), index = corners.firstIndex(of: corner)!, before = corners[(index + 3) % 4], after = corners[(index + 1) % 4]
        let first = before.x == corner.x ? CGPoint(x: corner.x, y: y) : CGPoint(x: x, y: corner.y), last = after.x == corner.x ? CGPoint(x: corner.x, y: y) : CGPoint(x: x, y: corner.y)
        return [before, first, CGPoint(x: x, y: y), last, after, corners[(index + 2) % 4]]
    }

    /// A straight line without its ends that are under boxes.
    private static func outside(_ from: CGPoint, _ to: CGPoint, _ boxes: [CGRect]) -> (CGPoint, CGPoint)? {
        var (start, end) = (from, to)
        for _ in 0...boxes.count {
            guard let box = boxes.first(where: { $0.insetBy(dx: 0.05, dy: 0.05).contains(start) || $0.insetBy(dx: 0.05, dy: 0.05).contains(end) }) else { return (start, end) }
            if box.contains(start), box.contains(end) { return nil }
            let isStart = box.contains(start), inner = isStart ? start : end, outer = isStart ? end : start
            var share = 1.0
            if outer.x > box.maxX { share = min(share, (box.maxX - inner.x) / (outer.x - inner.x)) } else if outer.x < box.minX { share = min(share, (box.minX - inner.x) / (outer.x - inner.x)) }
            if outer.y > box.maxY { share = min(share, (box.maxY - inner.y) / (outer.y - inner.y)) } else if outer.y < box.minY { share = min(share, (box.minY - inner.y) / (outer.y - inner.y)) }
            let edge = CGPoint(x: inner.x + (outer.x - inner.x) * share, y: inner.y + (outer.y - inner.y) * share)
            if isStart { start = edge } else { end = edge }
        }
        return nil
    }

    // MARK: - Pictures

    private mutating func takePictures() -> Bool {
        for picture in page.pictures {
            let corners = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)].map { $0.applying(picture.transform) }
            guard boxes.contains(where: { Self.touches(corners, $0) }) else { continue }
            guard !picture.isFixed else { return false }
            if boxes.contains(where: { box in corners.allSatisfy(box.contains) }) { words[picture.place.stream, default: [:]][picture.place.command] = (Data(), false) } else {
                let t = picture.transform
                guard picture.stream != nil, abs(t.a * t.d - t.b * t.c) > 1e-6 else { return false }
                images.append(picture)
            }
        }
        return true
    }

    // MARK: - Proof

    /// Whether a page without what was under the boxes, but not black there
    /// yet, still looks the same beside them and shows nothing under them.
    func isTrue(_ before: CGPDFPage, _ after: CGPDFPage) -> Bool {
        let shares = boxes.map { CGRect(x: $0.minX / page.size.width, y: $0.minY / page.size.height, width: $0.width / page.size.width, height: $0.height / page.size.height) }
        guard let again = Blackout(after, shares), again.words.isEmpty, let old = Rendered(before, page), let new = Rendered(after, page) else { return false }
        var isOut = [Bool](repeating: true, count: new.pixels.count)
        // A dot of an image goes whole as well.
        let dots = images.map { picture in
            let facts = picture.stream.flatMap(CGPDFStreamGetDictionary), t = picture.transform
            return max((abs(t.a) + abs(t.b)) / max(1, facts?.number("Width") ?? 1), (abs(t.c) + abs(t.d)) / max(1, facts?.number("Height") ?? 1))
        }
        for box in boxes.map({ $0.insetBy(dx: -(dots.max() ?? 0), dy: -(dots.max() ?? 0)) }) {
            let area = new.area(of: box)
            for y in max(0, area.y.lowerBound - 3)..<min(new.height, area.y.upperBound + 3) { for x in max(0, area.x.lowerBound - 3)..<min(new.width, area.x.upperBound + 3) { isOut[y * new.width + x] = false } }
        }
        // A letter goes whole, with what of it was beside the box.
        for index in removed {
            let area = new.area(of: reach(of: page.glyphs[index]))
            for y in area.y { for x in area.x { isOut[y * new.width + x] = false } }
        }
        var sum = 0, far = 0
        for index in isOut.indices where isOut[index] {
            let gap = abs(Int(old.pixels[index]) - Int(new.pixels[index]))
            sum += gap
            if gap > 128 { far += 1 }
        }
        guard Double(sum) < Double(isOut.count) * 1.5, far * 2000 < isOut.count else { return false }

        // Letters that only reach in from outside may be seen.
        var isLetter = [Bool](repeating: false, count: isOut.count)
        for glyph in again.page.glyphs {
            let frame = reach(of: glyph)
            guard boxes.contains(where: frame.intersects) else { continue }
            let area = new.area(of: frame)
            for y in area.y { for x in area.x { isLetter[y * new.width + x] = true } }
        }
        let gap = again.images.isEmpty ? 24 : 60
        for box in boxes {
            let whole = new.area(of: box)
            guard whole.x.count > 5, whole.y.count > 5 else { continue }
            let xs = whole.x.lowerBound + 2..<whole.x.upperBound - 2, ys = whole.y.lowerBound + 2..<whole.y.upperBound - 2
            var strange = 0
            for y in ys {
                for x in xs where !isLetter[y * new.width + x] {
                    // Paper, and lines that go through from side to side.
                    let own = Int(new.pixels[y * new.width + x])
                    func isLike(_ x: Int, _ y: Int) -> Bool { abs(own - Int(new.pixels[y * new.width + x])) <= gap }
                    if !isLike(xs.lowerBound, y), !isLike(xs.upperBound - 1, y), !isLike(x, ys.lowerBound), !isLike(x, ys.upperBound - 1) { strange += 1 }
                }
            }
            if strange > 2 { return false }
        }
        return true
    }

    /// All that a letter may take, with room to spare.
    private func reach(of glyph: Glyph) -> CGRect {
        let across = abs(sin(glyph.angle * .pi / 180)), along = abs(cos(glyph.angle * .pi / 180))
        return CGRect(x: min(glyph.origin.x, glyph.end.x), y: min(glyph.origin.y, glyph.end.y), width: abs(glyph.origin.x - glyph.end.x), height: abs(glyph.origin.y - glyph.end.y))
            .insetBy(dx: -glyph.size * (0.2 * along + 1.2 * across), dy: -glyph.size * (1.2 * along + 0.2 * across))
    }

    /// Whether the finished page is black under the boxes and has no words
    /// there.
    func isBlack(_ result: PDFPage) -> Bool {
        guard let source = result.pageRef, let picture = Rendered(source, page) else { return false }
        let glyphs = PageGlyphs(source).glyphs, back = page.transform.inverted()
        return boxes.allSatisfy { box in
            let area = picture.area(of: box), words = result.selection(for: box.applying(back))?.string ?? ""
            let isDark = area.y.dropFirst().dropLast().allSatisfy { y in area.x.dropFirst().dropLast().allSatisfy { picture.pixels[y * picture.width + $0] < 8 } }
            return isDark && words.allSatisfy(\.isWhitespace) && !glyphs.contains { !$0.text.isEmpty && !$0.text.allSatisfy(\.isWhitespace) && isTouched($0, by: box, isType3: false) }
        }
    }

    private struct Rendered {
        let pixels: [UInt8], width: Int, height: Int, scale: Double

        init?(_ source: CGPDFPage, _ page: PageGlyphs) {
            scale = min(1.5, 3000 / max(page.size.width, page.size.height, 1))
            (width, height) = (max(1, Int(page.size.width * scale)), max(1, Int(page.size.height * scale)))
            var bytes = [UInt8](repeating: 255, count: width * height)
            let isDrawn = bytes.withUnsafeMutableBytes { [width, height, scale] bytes in
                guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
                context.scaleBy(x: scale, y: scale)
                context.concatenate(page.transform)
                context.drawPDFPage(source)
                return true
            }
            guard isDrawn else { return nil }
            pixels = bytes
        }

        /// Rows count from the top.
        func area(of box: CGRect) -> (x: Range<Int>, y: Range<Int>) {
            func whole(_ value: Double, _ end: Int) -> Int { max(0, min(end, Int(max(-1e6, min(1e6, value)).rounded()))) }
            let left = whole(box.minX * scale, width), top = whole(Double(height) - box.maxY * scale, height)
            return (left..<max(left, whole(box.maxX * scale, width)), top..<max(top, whole(Double(height) - box.minY * scale, height)))
        }
    }

    // MARK: - Writing

    private static let drawing: Set = ["Tj", "TJ", "'", "\"", "S", "s", "f", "F", "f*", "B", "B*", "b", "b*", "sh", "Do", "BI"]
    private static let known = drawing.union(["q", "Q", "cm", "w", "J", "j", "M", "d", "ri", "i", "gs", "m", "l", "c", "v", "y", "h", "re", "n", "W", "W*", "BT", "ET", "Tc", "Tw", "Tz", "TL", "Tf", "Tr", "Ts", "Td", "TD", "Tm", "T*",
                                              "CS", "cs", "SC", "SCN", "sc", "scn", "G", "g", "RG", "rg", "K", "k"])

    /// Gives the page its new commands and copies of what it draws with. Returns
    /// false when something of the old could still be reached from it.
    func write(_ number: Int, with writer: inout StreamWriter) throws -> Bool {
        let (resources, references) = writer.sources(of: page, number), streams = page.streams
        /// Copies by what they were made of: a drawing may be used often.
        var copies: [String: [Data: String]] = [:], old: Set<String> = [], isSure = true
        // Fonts that are only chosen now, and not written with.
        let fonts = Set(page.glyphs.indices.filter { !removed.contains($0) }.map { page.glyphs[$0].font }).map { page.fontNames[$0] }
        let used = Set(fonts.compactMap { writer.objects.dictionary(resources[$0.stream]["/Font"])?["/" + $0.name] as? String })
        let inner = Dictionary(uniqueKeysWithValues: streams.indices.dropFirst().map { ([streams[$0].path.last!.stream, streams[$0].path.last!.command], $0) })

        func written(_ stream: Int) throws -> (data: Data, resources: [String: Any]) {
            let content = streams[stream].content, strays = Set(content.strays), own = words[stream] ?? [:]
            var parts: [Words] = [], drawings: [String: Any] = [:], open: [(place: Int, isDrawn: Bool)] = []
            func name(_ reference: String) -> Data {
                let name = "/PageBay" + reference.prefix { $0 != " " }
                drawings[name] = reference
                return Data("\(name) Do".utf8)
            }
            for (number, command) in content.commands.enumerated() {
                var part: Words = (Data(), false)
                if let known = own[number] { part = known } else if !strays.contains(number), Self.known.contains(command.name) {
                    part = (Self.plain(number, content), Self.drawing.contains(command.name))
                    let operand = command.operands.last?.name ?? ""
                    if command.name == "Tf" {
                        let name = command.operands.first?.name ?? ""
                        if let font = writer.objects.dictionary(resources[stream]["/Font"])?["/" + name] as? String, !used.contains(font) { part = (Data(), false) }
                    } else if command.name == "Do", let drawing = inner[[stream, number]] {
                        let (data, own) = try written(drawing), source = references[drawing] ?? ""
                        guard !source.isEmpty else { isSure = false; continue }
                        old.insert(source)
                        if data.isEmpty { part = (Data(), false) } else {
                            let copy = try copies[source]?[data] ?? writer.copy(of: source, data, own, isBare: true)
                            copies[source, default: [:]][data] = copy
                            part = (name(copy), true)
                        }
                    } else if command.name == "Do", let image = images.first(where: { $0.place == (stream, number) }) {
                        let across = image.transform.inverted(), holes = boxes.map { Self.corners($0).map { $0.applying(across) } }
                        guard let source = writer.objects.dictionary(resources[stream]["/XObject"])?["/" + operand] as? String, let copy = try PaintedImage.copy(of: source, image.stream!, holes, &writer) else { isSure = false; continue }
                        old.insert(source)
                        part = (name(copy), true)
                    }
                }
                if command.name == "q", !strays.contains(number) { open.append((parts.count, false)) }
                parts.append(part)
                if command.name == "Q", let last = open.popLast() {
                    // Where something was drawn is told by what is left around it.
                    if !last.isDrawn { parts.removeSubrange(last.place...) } else if !open.isEmpty { open[open.count - 1].isDrawn = true }
                } else if part.isDrawn, !open.isEmpty { open[open.count - 1].isDrawn = true }
            }
            guard parts.contains(where: \.isDrawn) else { return (Data(), [:]) }
            let data = parts.reduce(into: Data()) { if !$1.data.isEmpty { $0 += $1.data + Data("\n".utf8) } }
            return (data, writer.objects.used(by: ContentStream(data), of: writer.extended(resources[stream], with: drawings)))
        }

        let (data, own) = try written(0)
        guard isSure else { return false }
        try writer.put(Data("q\n".utf8) + data + ContentStream(data).ending + Data("\n".utf8), own, on: number)
        for picture in page.pictures where words[picture.place.stream]?[picture.place.command] != nil {
            let name = page.streams[picture.place.stream].content.commands[picture.place.command].operands.last?.name ?? ""
            if let source = writer.objects.dictionary(resources[picture.place.stream]["/XObject"])?["/" + name] as? String { old.insert(source) }
        }
        // By way of something that shares its list of resources with the page.
        return writer.reached(from: number).isDisjoint(with: old)
    }

    /// A command without what does not belong to it: notes between its parts,
    /// and words it has no use for.
    private static func plain(_ number: Int, _ content: ContentStream) -> Data {
        let command = content.commands[number], isText = ["Tj", "TJ", "'", "\""].contains(command.name), count = command.name == "\"" ? 3 : 1
        guard command.name != "BI" else { return content.words(of: number) }
        func isWords(_ operand: ContentStream.Operand) -> Bool { if case .string = operand { true } else if case .dictionary = operand { true } else if case .array(let items) = operand { items.contains(where: isWords) } else { false } }
        let operands = isText ? command.operands.suffix(count) : command.operands.filter { !isWords($0) }[...]
        if operands.count == command.operands.count, !content.bytes[command.range].contains(UInt8(ascii: "%")) { return content.words(of: number) }
        return Data((operands.map { if case .number(let value) = $0 { value.written(8) } else { $0.written } } + [command.name]).joined(separator: " ").utf8)
    }
}
