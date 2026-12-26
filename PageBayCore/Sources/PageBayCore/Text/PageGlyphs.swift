import CoreGraphics
import Foundation

/// What colours letters, in the file's own words: some colours have no
/// numbers one could write them with.
struct Paint: Hashable {
    /// A name in the resources of a stream.
    struct Named: Hashable {
        var stream: Int
        var name: String
    }

    struct Colour: Hashable {
        /// nil for a plain grey, red-green-blue or four inks.
        var space: Named?
        var values = [0.0]
        var pattern: Named?
    }

    var fill = Colour()
    var line = Colour()
    var mode = 0
    var width = 0.0
    var states: [Named] = []
    var alpha = 1.0
}

/// One letter on a page and the bytes in the file that put it there.
struct Glyph {
    var text: String
    /// Where it stands on the upright page, and where the next one would.
    var origin: CGPoint
    var end: CGPoint
    var font: Int
    /// As one sees it, in points.
    var size: Double
    /// Of the direction it is written in, in degrees against the clock.
    var angle: Double
    /// How much wider it is drawn than the font has it.
    var stretch: Double
    /// Moved up or down from the line, in points.
    var rise: Double
    var ink: [Double]
    /// Only there to be searched: under a scan, for one.
    var isHidden: Bool
    /// How thick its edge is drawn to make it bold, and how far it leans to
    /// make it italic.
    var outline: Double
    var slant: Double
    /// Among the paints of the page.
    var paint: Int
    /// Written downwards, mirrored, or used to cut out what comes after it.
    var isFixed: Bool
    var stream: Int
    var command: Int
    /// Which string of the command, and which of its bytes.
    var piece: Int
    var bytes: Range<Int>
    /// How far the place of the next letter is moved, in thousandths of the
    /// size as the command counts them.
    var step: Double
}

/// A straight line, drawn as a stroke or as a very thin box.
struct Rule {
    var start: CGPoint
    var end: CGPoint
    var width: Double
    var ink: [Double]
    var stream: Int
    /// The commands that draw it and nothing else, if there are such.
    var commands: Range<Int>?

    var isLevel: Bool { abs(start.y - end.y) < 0.5 }
    var isUpright: Bool { abs(start.x - end.x) < 0.5 }
}

struct FilledBox {
    var frame: CGRect
    var ink: [Double]
}

struct DrawnPicture {
    var frame: CGRect
    var stream: CGPDFStreamRef?
    /// From the unit square of a picture to the page.
    var transform: CGAffineTransform
    /// As much of the page as may show it.
    var clip: CGRect
    /// The command that draws it.
    var place: (stream: Int, command: Int)
    /// Drawn between letters, or cut out with them.
    var isFixed: Bool
}

/// A path as the file has it, wherever it can be seen, or an area that is
/// shaded.
struct Shape {
    struct Piece {
        var from: CGPoint
        var to: CGPoint
        /// Around everything that steers it.
        var hull: CGRect
        var isCurved: Bool
    }

    var pieces: [Piece]
    var frames: [CGRect]
    /// Half as wide as its line.
    var reach: Double
    var isFilled: Bool
    var isStroked: Bool
    var isClip: Bool
    /// Painted with something that is drawn itself.
    var isPattern: Bool
    var stream: Int
    var commands: Range<Int>
    var transform: CGAffineTransform

    var hull: CGRect { (pieces.map(\.hull) + frames).reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -reach, dy: -reach) }
}

/// A command that shows letters: where its first one stands.
struct Show {
    var stream: Int
    var command: Int
    /// From the measures of the text to those of the stream.
    var matrix: CGAffineTransform
    /// Of a thousandth of a letter's size, along the line.
    var unit: Double
    /// From the measures of the stream to the upright page.
    var transform: CGAffineTransform
}

/// What a page draws, read command by command.
final class PageGlyphs {
    /// The page's own commands first, then those of each drawing it uses.
    struct Stream {
        let content: ContentStream
        /// Names of the drawings that lead here from the page, and the command
        /// in the stream before that draws it.
        let path: [(name: String, stream: Int, command: Int)]
        let resources: CGPDFDictionaryRef?
    }

    private(set) var glyphs: [Glyph] = []
    private(set) var rules: [Rule] = []
    private(set) var boxes: [FilledBox] = []
    private(set) var pictures: [DrawnPicture] = []
    /// Curves and slanted lines: a drawing, not text or a table.
    private(set) var curves: [CGRect] = []
    private(set) var streams: [Stream] = []
    private(set) var fonts: [PDFFont] = []
    private(set) var paints: [Paint] = []
    private var paintNumbers: [Paint: Int] = [:]
    /// Second halves of a letter: its accent, in old Vietnamese fonts.
    private(set) var accents: Set<Int> = []
    /// By name in the resources of a stream, for writing with it again.
    private(set) var fontNames: [(stream: Int, name: String)] = []
    let size: CGSize
    /// From the page's own measures to the upright page.
    let transform: CGAffineTransform
    /// A picture, with words over it that one does not see.
    var isScan: Bool { !pictures.isEmpty && glyphs.count(where: \.isHidden) * 5 > glyphs.count * 4 }
    /// Its pictures and resources are gone with it.
    private let source: CGPDFPage
    private var known: [CGPDFDictionaryRef: Int] = [:]
    private var depth = 0
    private var isLayer = false
    /// Drawings that were read: some are used a thousand times on a page.
    private var contents: [CGPDFStreamRef: ContentStream] = [:]
    private var commandCount = 0
    /// Parts of the page of which everything is to be known.
    private let watched: [CGRect]
    /// What touches them, seen or not, and all that shows letters.
    private(set) var shapes: [Shape] = []
    private(set) var shows: [Show] = []
    /// Something was left out here, or may look different elsewhere.
    private(set) var isUnsure = false

    /// Quarters against the clock that make most of the text upright.
    var quarter: Int {
        let down = glyphs.count { abs($0.angle + 90) < 5 || abs($0.angle - 270) < 5 }, up = glyphs.count { abs($0.angle - 90) < 5 }
        return down * 10 > glyphs.count * 7 ? 1 : up * 10 > glyphs.count * 7 ? -1 : 0
    }

    init(_ page: CGPDFPage, turnedBy quarter: Int = 0, watching watched: [CGRect] = []) {
        (self.source, self.watched) = (page, watched)
        let own = Recogniser.uprightSize(of: page), drawing = page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: own), rotate: 0, preserveAspectRatio: true)
        size = quarter == 0 ? own : CGSize(width: own.height, height: own.width)
        transform = quarter == 0 ? drawing : drawing.concatenating(CGAffineTransform(a: 0, b: Double(quarter), c: -Double(quarter), d: 0, tx: quarter > 0 ? own.height : 0, ty: quarter > 0 ? 0 : own.width))
        guard let dictionary = page.dictionary else { return }
        // Resources may come from any parent of the page.
        var node: CGPDFDictionaryRef? = dictionary, resources: CGPDFDictionaryRef?, steps = 0
        while let current = node, resources == nil, steps < 64 {
            resources = current.dictionary("Resources")
            node = current.dictionary("Parent")
            steps += 1
        }
        read(ContentStream(Self.content(of: dictionary)), path: [], resources, State(transform: transform))
        joinAccents()
    }

    static func content(of page: CGPDFDictionaryRef) -> Data {
        if let stream = page.stream("Contents") { return stream.data ?? Data() }
        guard let list = page.array("Contents") else { return Data() }
        // A command may begin in one and end in the next, but no word does.
        return (0..<list.count).compactMap { list.stream(at: $0)?.data }.reduce(into: Data()) { $0 += $1 + Data("\n".utf8) }
    }

    private struct State {
        var transform: CGAffineTransform
        var ink = [0.0]
        var lineInk = [0.0]
        var inkCount = 1
        var lineInkCount = 1
        var lineWidth = 1.0
        var font = -1
        var size = 1.0
        var letterSpace = 0.0
        var wordSpace = 0.0
        var scale = 1.0
        var leading = 0.0
        var rise = 0.0
        var mode = 0
        var clip: CGRect = .infinite
        var paint = Paint()
        var isMasked = false
        /// Inside a text, or cut out by one.
        var isInText = false
    }

    private func read(_ content: ContentStream, path: [(name: String, stream: Int, command: Int)], _ resources: CGPDFDictionaryRef?, _ first: State) {
        let index = streams.count
        commandCount += content.commands.count
        streams.append(Stream(content: content, path: path, resources: resources))
        var state = first, kept: [State] = [], text = CGAffineTransform.identity, line = CGAffineTransform.identity
        // The path being drawn, on the page, and the command it began with.
        var pieces: [(from: CGPoint, to: CGPoint)] = [], frames: [CGRect] = [], isCurved = false, start = CGPoint.zero, place = CGPoint.zero, began: Int?, isClip = false
        var parts: [Shape.Piece] = []

        // Parts of a layer, which one may hide: letters drawn elsewhere would
        // stay.
        var layers = [path.isEmpty ? false : isLayer]

        func show(_ operand: ContentStream.Operand, _ command: Int) {
            let items: [ContentStream.Operand] = if case .array(let list) = operand { list } else { [operand] }
            guard fonts.indices.contains(state.font) else { return doubt(!operand.isEmpty) }
            doubt(!state.isInText); doubt(state.mode > 3); doubt(fonts[state.font].isUpright)
            let font = fonts[state.font], measure = sqrt(abs(state.transform.a * state.transform.d - state.transform.b * state.transform.c))
            state.paint.mode = state.mode
            state.paint.width = [1, 2].contains(state.mode) ? state.lineWidth * measure : 0
            let paint = paintNumbers[state.paint] ?? paints.count
            if paint == paints.count {
                paints.append(state.paint)
                paintNumbers[state.paint] = paint
            }
            if !watched.isEmpty { shows.append(Show(stream: index, command: command, matrix: text, unit: state.size * state.scale / 1000, transform: state.transform)) }
            for (piece, item) in items.enumerated() {
                switch item {
                case .number(let value): text = CGAffineTransform(translationX: -value / 1000 * state.size * state.scale, y: 0).concatenating(text)
                case .string(let bytes):
                    for (code, begin, length) in font.split(bytes) {
                        let letter = font.letter(code), space = state.letterSpace + (length == 1 && code == 32 ? state.wordSpace : 0)
                        let whole = CGAffineTransform(a: state.size * state.scale, b: 0, c: 0, d: state.size, tx: 0, ty: state.rise).concatenating(text).concatenating(state.transform)
                        let advance = (letter.width / 1000 * state.size + space) * state.scale
                        let origin = CGPoint(x: 0, y: 0).applying(whole), end = CGPoint(x: letter.width / 1000, y: 0).applying(whole)
                        let up = hypot(whole.c, whole.d), along = hypot(whole.a, whole.b)
                        guard abs(origin.x) < 1e5, abs(origin.y) < 1e5, up < 1e5, abs(end.x) < 1e6 else {
                            doubt(true)
                            continue
                        }
                        doubt(!font.hasWidth(code))
                        let base = CGPoint(x: 0, y: state.rise).applying(text.concatenating(state.transform)), zero = CGPoint(x: 0, y: 0).applying(text.concatenating(state.transform))
                        glyphs.append(Glyph(text: (letter.text.isEmpty && letter.width > 0 ? font.isBlank(code) ? " " : "\u{FFFD}" : letter.text).precomposedStringWithCanonicalMapping, origin: origin, end: end, font: state.font, size: up, angle: atan2(whole.b, whole.a) * 180 / .pi,
                                            stretch: up > 0 ? along / up : 1, rise: state.rise == 0 ? 0 : copysign(hypot(base.x - zero.x, base.y - zero.y), state.rise), ink: state.ink,
                                            isHidden: state.mode == 3 || state.mode == 7 || !state.clip.insetBy(dx: -2, dy: -2).contains(CGPoint(x: (origin.x + end.x) / 2, y: origin.y + up * 0.2)),
                                            outline: state.mode == 2 ? state.paint.width : 0,
                                            slant: up * along > 0 ? (whole.a * whole.c + whole.b * whole.d) / (up * along) : 0, paint: paint, isFixed: font.isUpright || state.isMasked || layers.contains(true) || state.mode > 3 || whole.a * whole.d - whole.b * whole.c < 0, stream: index, command: command, piece: piece, bytes: begin..<begin + length,
                                            step: letter.width + (state.size == 0 ? 0 : space * 1000 / state.size)))
                        text = CGAffineTransform(translationX: advance, y: 0).concatenating(text)
                    }
                default: break
                }
            }
        }
        /// Some scans have their words below the picture, where nobody sees
        /// them.
        func cover(_ frame: CGRect) {
            guard state.paint.alpha == 1, !state.isMasked else { return }
            let area = frame.intersection(state.clip)
            guard area.width > 4, area.height > 4 else { return }
            for index in glyphs.indices where !glyphs[index].isHidden && area.contains(CGPoint(x: (glyphs[index].origin.x + glyphs[index].end.x) / 2, y: (glyphs[index].origin.y + glyphs[index].end.y) / 2)) { glyphs[index].isHidden = true }
        }
        func paint(fills: Bool, strokes: Bool, _ command: Int) {
            defer { (pieces, frames, parts, isCurved, began, isClip) = ([], [], [], false, nil, false) }
            let whole = began.map { $0..<command + 1 }, scale = sqrt(abs(state.transform.a * state.transform.d - state.transform.b * state.transform.c))
            if !watched.isEmpty, let whole {
                let shape = Shape(pieces: parts, frames: frames, reach: strokes ? max(0.25, state.lineWidth * scale / 2) : 0, isFilled: fills, isStroked: strokes, isClip: isClip,
                                  isPattern: fills && state.paint.fill.pattern != nil || strokes && state.paint.line.pattern != nil, stream: index, commands: whole, transform: state.transform)
                if isWatched(shape.hull) { shapes.append(shape) }
            }
            let area = (pieces.flatMap { [$0.from, $0.to] } + frames.flatMap { [$0.origin, CGPoint(x: $0.maxX, y: $0.maxY)] }).reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
            if isClip {
                // Only a box can be kept in mind; anything else is left open.
                if pieces.isEmpty || !isCurved, !area.isNull { state.clip = state.clip.intersection(area) }
            }
            guard fills || strokes, !area.isNull else { return }
            guard !state.clip.isNull, state.clip.insetBy(dx: -1, dy: -1).intersects(area.insetBy(dx: -0.1, dy: -0.1)) else { return }
            let isAlone = !isClip && frames.count + pieces.count == 1
            if isCurved { return curves.append(area) }
            for frame in frames {
                if fills, !strokes || frame.width > 3 && frame.height > 3 || min(frame.width, frame.height) < 0.01 {
                    if min(frame.width, frame.height) < 3, max(frame.width, frame.height) > 3 {
                        let isLevel = frame.width > frame.height
                        rules.append(Rule(start: isLevel ? CGPoint(x: frame.minX, y: frame.midY) : CGPoint(x: frame.midX, y: frame.minY),
                                          end: isLevel ? CGPoint(x: frame.maxX, y: frame.midY) : CGPoint(x: frame.midX, y: frame.maxY), width: max(0.25, min(frame.width, frame.height)), ink: state.ink, stream: index, commands: isAlone ? whole : nil))
                    } else {
                        boxes.append(FilledBox(frame: frame, ink: state.ink))
                        if state.paint.states.isEmpty { cover(frame) }
                    }
                }
                if strokes {
                    let corners = [frame.origin, CGPoint(x: frame.maxX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.maxY), CGPoint(x: frame.minX, y: frame.maxY)]
                    for side in 0..<4 { rules.append(Rule(start: corners[side], end: corners[(side + 1) % 4], width: max(0.25, state.lineWidth * scale), ink: state.lineInk, stream: index, commands: nil)) }
                }
            }
            guard !pieces.isEmpty else { return }
            let isSquare = pieces.allSatisfy { abs($0.from.x - $0.to.x) < 0.5 || abs($0.from.y - $0.to.y) < 0.5 }
            if !isSquare { return curves.append(area) }
            if strokes {
                rules += pieces.filter { hypot($0.from.x - $0.to.x, $0.from.y - $0.to.y) > 1 }.map { Rule(start: $0.from, end: $0.to, width: max(0.25, state.lineWidth * scale), ink: state.lineInk, stream: index, commands: isAlone ? whole : nil) }
            }
            if fills {
                if min(area.width, area.height) < 3, max(area.width, area.height) > 3 {
                    let isLevel = area.width > area.height
                    rules.append(Rule(start: CGPoint(x: isLevel ? area.minX : area.midX, y: isLevel ? area.midY : area.minY), end: CGPoint(x: isLevel ? area.maxX : area.midX, y: isLevel ? area.midY : area.maxY),
                                      width: max(0.25, min(area.width, area.height)), ink: state.ink, stream: index, commands: isClip ? nil : whole))
                } else { boxes.append(FilledBox(frame: area, ink: state.ink)) }
            }
        }
        func colour(_ command: ContentStream.Command, _ count: Int) -> [Double] {
            let numbers = command.operands.compactMap(\.number)
            // A share of an ink nobody described: as dark as there is of it.
            if numbers.count == 1, count == -1 { return [1 - numbers[0]] }
            return [1, 3, 4].contains(numbers.count) ? numbers : [0]
        }
        /// In the file's words, for the letters that take it.
        func source(_ command: ContentStream.Command, _ before: Paint.Colour) -> Paint.Colour {
            let values = command.operands.compactMap(\.number)
            switch command.name {
            case "cs", "CS": return Paint.Colour(space: command.operands.last?.name.map { Paint.Named(stream: index, name: $0) }, values: [])
            case "sc", "scn", "SC", "SCN": return Paint.Colour(space: before.space, values: values, pattern: command.operands.last?.name.map { Paint.Named(stream: index, name: $0) })
            default: return Paint.Colour(values: values)
            }
        }
        func inks(_ name: String?, _ depth: Int = 0) -> Int {
            guard let name, depth < 8 else { return 1 }
            switch name {
            case "DeviceGray", "CalGray", "G": return 1
            case "DeviceRGB", "CalRGB", "RGB", "Lab": return 3
            case "DeviceCMYK", "CMYK": return 4
            default:
                guard let space = resources?.dictionary("ColorSpace")?.array(name) else { return resources?.dictionary("ColorSpace")?.name(name).map { inks($0, depth + 1) } ?? 1 }
                switch space.name(at: 0) {
                case "ICCBased":
                    guard let dictionary = space.stream(at: 1).flatMap(CGPDFStreamGetDictionary) else { return 3 }
                    return dictionary.integer("N") ?? 3
                case "Separation", "DeviceN": return -1
                case let other: return inks(other, depth + 1)
                }
            }
        }

        /// What an ink of its own looks like, when a simple rule says so.
        func tint(_ colour: Paint.Colour) -> [Double]? {
            guard let name = colour.space?.name, let share = colour.values.first, colour.values.count == 1, let space = resources?.dictionary("ColorSpace")?.array(name), space.name(at: 0) == "Separation",
                  let rule = space.dictionary(at: 3), rule.integer("FunctionType") == 2, let full = rule.array("C1") else { return nil }
            let none = rule.array("C0"), power = pow(share, rule.number("N") ?? 1)
            let ink = (0..<full.count).map { (none?.number(at: $0) ?? 0) + power * ((full.number(at: $0) ?? 0) - (none?.number(at: $0) ?? 0)) }
            return [1, 3, 4].contains(ink.count) ? ink : nil
        }

        for (number, command) in content.commands.enumerated() {
            switch command.name {
            case "q": if kept.count < 256 { kept.append(state) } else { doubt(true) }
            case "Q": if let last = kept.popLast() { state = last }
            case "cm": if let n = command.numbers(6) { state.transform = CGAffineTransform(a: n[0], b: n[1], c: n[2], d: n[3], tx: n[4], ty: n[5]).concatenating(state.transform) }
            case "BMC": layers.append(false)
            case "BDC": layers.append(command.operands.first?.name == "OC")
            case "EMC": if layers.count > 1 { layers.removeLast() }
            case "BT": (text, line, state.isInText) = (.identity, .identity, true)
            case "ET": state.isInText = state.mode > 3
            case "Tf":
                state.size = command.numbers(1)?[0] ?? state.size
                if let name = command.operands.dropLast().last?.name { state.font = font(name, resources, index) }
            case "Tc": state.letterSpace = command.numbers(1)?[0] ?? 0
            case "Tw": state.wordSpace = command.numbers(1)?[0] ?? 0
            case "Tz": state.scale = (command.numbers(1)?[0] ?? 100) / 100
            case "TL": state.leading = command.numbers(1)?[0] ?? 0
            case "Ts": state.rise = command.numbers(1)?[0] ?? 0
            case "Tr": state.mode = Int(min(7, max(0, command.numbers(1)?[0] ?? 0)))
            case "Td", "TD":
                guard let n = command.numbers(2) else { continue }
                if command.name == "TD" { state.leading = -n[1] }
                line = CGAffineTransform(translationX: n[0], y: n[1]).concatenating(line)
                text = line
            case "Tm":
                guard let n = command.numbers(6) else { continue }
                line = CGAffineTransform(a: n[0], b: n[1], c: n[2], d: n[3], tx: n[4], ty: n[5])
                text = line
            case "T*", "'", "\"":
                line = CGAffineTransform(translationX: 0, y: -state.leading).concatenating(line)
                text = line
                if command.name == "\"", command.operands.count >= 3 { (state.wordSpace, state.letterSpace) = (command.operands[0].number ?? 0, command.operands[1].number ?? 0) }
                if command.name != "T*", let words = command.operands.last { show(words, number) }
            case "Tj", "TJ": if let words = command.operands.last { show(words, number) }
            case "g", "rg", "k":
                state.inkCount = command.operands.count
                state.ink = colour(command, state.inkCount)
                state.paint.fill = source(command, state.paint.fill)
            case "G", "RG", "K":
                state.lineInkCount = command.operands.count
                state.lineInk = colour(command, state.lineInkCount)
                state.paint.line = source(command, state.paint.line)
            case "sc", "scn":
                state.paint.fill = source(command, state.paint.fill)
                state.ink = tint(state.paint.fill) ?? colour(command, state.inkCount)
            case "SC", "SCN":
                state.paint.line = source(command, state.paint.line)
                state.lineInk = tint(state.paint.line) ?? colour(command, state.lineInkCount)
            case "cs":
                (state.inkCount, state.ink) = (inks(command.operands.last?.name), [0])
                state.paint.fill = source(command, state.paint.fill)
            case "CS":
                (state.lineInkCount, state.lineInk) = (inks(command.operands.last?.name), [0])
                state.paint.line = source(command, state.paint.line)
            case "w": state.lineWidth = command.numbers(1)?[0] ?? 1
            case "m":
                guard let n = command.numbers(2) else { continue }
                place = CGPoint(x: n[0], y: n[1]).applying(state.transform)
                start = place
                began = began ?? number
            case "l", "h":
                var next = start
                if command.name == "l" {
                    guard let n = command.numbers(2) else { continue }
                    next = CGPoint(x: n[0], y: n[1]).applying(state.transform)
                }
                if next != place { pieces.append((place, next)) }
                if !watched.isEmpty { parts.append(Shape.Piece(from: place, to: next, hull: Self.hull([place, next]), isCurved: false)) }
                place = next
            case "c", "v", "y":
                guard let n = command.numbers(command.name == "c" ? 6 : 4) else { continue }
                let next = CGPoint(x: n[n.count - 2], y: n[n.count - 1]).applying(state.transform)
                pieces.append((place, next))
                if !watched.isEmpty { parts.append(Shape.Piece(from: place, to: next, hull: Self.hull([place] + stride(from: 0, to: n.count, by: 2).map { CGPoint(x: n[$0], y: n[$0 + 1]).applying(state.transform) }), isCurved: true)) }
                (place, isCurved) = (next, true)
            case "re":
                guard let n = command.numbers(4) else { continue }
                began = began ?? number
                frames.append(CGRect(x: min(n[0], n[0] + n[2]), y: min(n[1], n[1] + n[3]), width: abs(n[2]), height: abs(n[3])).applying(state.transform))
                place = CGPoint(x: n[0], y: n[1]).applying(state.transform)
                start = place
            case "W", "W*": isClip = true
            case "S": paint(fills: false, strokes: true, number)
            case "s":
                if start != place { pieces.append((place, start)) }
                paint(fills: false, strokes: true, number)
            case "f", "F", "f*": paint(fills: true, strokes: false, number)
            case "B", "B*", "b", "b*": paint(fills: true, strokes: true, number)
            case "n": paint(fills: false, strokes: false, number)
            case "sh":
                let area = state.clip.isInfinite ? CGRect(origin: .zero, size: size) : state.clip
                curves.append(area)
                if isWatched(area) { shapes.append(Shape(pieces: [], frames: [area], reach: 0, isFilled: true, isStroked: false, isClip: false, isPattern: true, stream: index, commands: number..<number + 1, transform: state.transform)) }
            case "BI": pictures.append(DrawnPicture(frame: CGRect(x: 0, y: 0, width: 1, height: 1).applying(state.transform), stream: nil, transform: state.transform, clip: state.clip, place: (index, number), isFixed: state.isInText))
            case "gs":
                guard let name = command.operands.last?.name, let facts = resources?.dictionary("ExtGState")?.dictionary(name) else { continue }
                let own = Paint.Named(stream: index, name: name)
                state.paint.states.removeAll { $0 == own }
                state.paint.states.append(own)
                state.paint.alpha = facts.number("ca") ?? state.paint.alpha
                state.lineWidth = facts.number("LW") ?? state.lineWidth
                if facts.dictionary("SMask") != nil {
                    state.isMasked = true
                    doubt(true)
                } else if facts.name("SMask") != nil { state.isMasked = false }
                guard let list = facts.array("Font"), let font = list.dictionary(at: 0) else { continue }
                state.font = self.font(font, name: nil, index)
                state.size = list.number(at: 1) ?? state.size
            case "Do":
                guard let name = command.operands.last?.name, let drawing = resources?.dictionary("XObject")?.stream(name), let facts = CGPDFStreamGetDictionary(drawing) else { continue }
                if facts.name("Subtype") == "Image" {
                    let frame = CGRect(x: 0, y: 0, width: 1, height: 1).applying(state.transform)
                    if state.clip.isInfinite || frame.intersects(state.clip) { pictures.append(DrawnPicture(frame: frame, stream: drawing, transform: state.transform, clip: state.clip, place: (index, number), isFixed: state.isInText)) } else { doubt(isWatched(frame)) }
                    if facts.stream("SMask") == nil, facts.stream("Mask") == nil, facts.array("Mask") == nil, facts.boolean("ImageMask") != true { cover(frame) }
                } else if facts.name("Subtype") == "Form", depth < 8, commandCount < 2_000_000 {
                    var inner = state
                    if let list = facts.array("Matrix"), list.count == 6 {
                        let n = (0..<6).map { list.number(at: $0) ?? 0 }
                        inner.transform = CGAffineTransform(a: n[0], b: n[1], c: n[2], d: n[3], tx: n[4], ty: n[5]).concatenating(state.transform)
                    }
                    if let list = facts.array("BBox"), list.count == 4 {
                        let n = (0..<4).map { list.number(at: $0) ?? 0 }
                        inner.clip = inner.clip.intersection(CGRect(x: min(n[0], n[2]), y: min(n[1], n[3]), width: abs(n[2] - n[0]), height: abs(n[3] - n[1])).applying(inner.transform))
                    }
                    let before = isLayer
                    isLayer = layers.contains(true) || facts.dictionary("OC") != nil
                    depth += 1
                    let content = contents[drawing] ?? ContentStream(drawing.data ?? Data())
                    contents[drawing] = content
                    read(content, path: path + [(name, index, number)], facts.dictionary("Resources") ?? resources, inner)
                    depth -= 1
                    isLayer = before
                } else { doubt(true) }
            default: break
            }
        }
    }

    private func doubt(_ isTrue: Bool) { isUnsure = isUnsure || isTrue }

    private func isWatched(_ frame: CGRect) -> Bool { !frame.isNull && watched.contains { $0.intersects(frame.insetBy(dx: -0.1, dy: -0.1)) } }

    private static func hull(_ points: [CGPoint]) -> CGRect {
        let (xs, ys) = (points.map(\.x), points.map(\.y))
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    private func font(_ name: String, _ resources: CGPDFDictionaryRef?, _ stream: Int) -> Int {
        guard let dictionary = resources?.dictionary("Font")?.dictionary(name) else { return -1 }
        return font(dictionary, name: name, stream)
    }

    private func font(_ dictionary: CGPDFDictionaryRef, name: String?, _ stream: Int) -> Int {
        if let index = known[dictionary] { return index }
        fonts.append(PDFFont(dictionary))
        fontNames.append((stream, name ?? ""))
        known[dictionary] = fonts.count - 1
        return fonts.count - 1
    }

    private func joinAccents() {
        var base = 0
        for index in glyphs.indices.dropFirst() {
            let (letter, mark) = (glyphs[base], glyphs[index])
            if mark.text.isEmpty {
                accents.insert(index)
                continue
            }
            guard !letter.text.isEmpty, hypot(mark.origin.x - letter.end.x, mark.origin.y - letter.end.y) < letter.size * 1.2 else {
                base = index
                continue
            }
            let isPair = mark.font == letter.font && abs(mark.origin.y - letter.origin.y) < 1
            if isPair, let made = fonts[letter.font].legacy?.joined(letter.text, mark.text) { glyphs[base].text = made } else if (letter.text + mark.text).count == letter.text.count {
                // "e" and an accent, each a letter of its own in the file.
                glyphs[base].text = (letter.text + mark.text).precomposedStringWithCanonicalMapping
            } else {
                base = index
                continue
            }
            glyphs[index].text = ""
            accents.insert(index)
        }
    }
}
