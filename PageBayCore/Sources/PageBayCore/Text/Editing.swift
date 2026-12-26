import CoreGraphics
import CoreText
import Foundation

extension Workspace {
    /// Writes other text in the place of paragraphs, and new text beside them.
    /// Everything else on the page stays as it was.
    func edit(_ file: OpenedPDF, _ edits: [TextEdit], to output: URL) throws -> [EditNote] {
        guard !edits.isEmpty else { throw Failure(.nothingSelected) }
        guard let document = CGPDFDocument(file.url as CFURL) else { throw Failure(.damaged) }
        let objects = try PDFObjects(of: file.url, with: qpdf, in: folder), byPage = Dictionary(grouping: edits, by: \.page).sorted { $0.key < $1.key }
        // The letters that come from fonts of this Mac, a page for each piece.
        let layer = url("letters.pdf")
        guard let context = CGContext(layer as CFURL, mediaBox: nil, nil) else { throw Failure(.cannotWrite) }
        var editors: [PageEditor] = [], places: [(transform: CGAffineTransform, size: CGSize)] = []
        for (number, edits) in byPage {
            guard let page = document.page(at: number), objects.pages.indices.contains(number - 1) else { throw Failure(.badRange) }
            let editor = try PageEditor(page, number, edits)
            editors.append(editor)
            for piece in editor.pieces.indices {
                var box = CGRect(origin: .zero, size: editor.page.size)
                context.beginPage(mediaBox: &box)
                editor.draw(piece, in: context)
                context.endPage()
                places.append((.identity, editor.page.size))
            }
        }
        context.closePDF()

        let drawn = places.isEmpty ? ([:], []) : try objects.drawings(of: PDFObjects(of: layer, with: qpdf, in: folder, streams: "letter"), places)
        var writer = StreamWriter(objects: objects, changes: drawn.0, folder: folder), references = drawn.1[...]
        for editor in editors {
            try writer.write(editor, pieces: Array(references.prefix(editor.pieces.count)))
            references = references.dropFirst(editor.pieces.count)
        }
        try objects.write(writer.changes, to: output, with: qpdf, in: folder)
        try check(output, pages: file.pageCount)
        if let protection = file.protection { try protect(output, like: protection) }
        return editors.flatMap(\.notes)
    }
}

extension Workspace {
    /// Takes the words that one does not see off pages with something laid
    /// over them.
    func cleared(_ pages: [Int], of file: OpenedPDF, _ objects: PDFObjects, _ changes: [String: PDFObjects.Change]) throws -> [String: PDFObjects.Change] {
        var writer = StreamWriter(objects: objects, changes: changes, folder: folder)
        for start in stride(from: 0, to: pages.count, by: 20) {
            guard let document = CGPDFDocument(file.url as CFURL) else { throw Failure(.damaged) }
            for index in pages[start..<min(start + 20, pages.count)] {
                try autoreleasepool {
                    guard let page = document.page(at: index + 1) else { throw Failure(.damaged) }
                    let editor = PageEditor(clearing: page, index + 1)
                    if !editor.rewritten.isEmpty { try writer.write(editor) }
                }
            }
        }
        return writer.changes
    }
}

/// The edits of one page: which letters go, and which come.
private final class PageEditor {
    let page: PageGlyphs
    let number: Int
    private(set) var notes: [EditNote] = []
    private let layout: PageLayout?
    private var removed: Set<Int> = []
    private var removedRules: Set<Int> = []
    private var placed: [(letters: [Typesetter.Placed], angle: Double)] = []
    /// Parts of a scan that are painted over, with the ink found there.
    private var patches: [(frame: CGRect, angle: Double, paper: CGColor)] = []

    init(clearing page: CGPDFPage, _ number: Int) {
        layout = nil
        self.page = PageGlyphs(page)
        self.number = number
        removed = Set(self.page.glyphs.indices.filter { self.page.glyphs[$0].isHidden })
    }

    init(_ page: CGPDFPage, _ number: Int, _ edits: [TextEdit]) throws {
        let layout = PageLayout(page)
        self.layout = layout
        self.page = layout.page
        self.number = number
        let setter = Typesetter(layout), blocks = layout.blocks, size = self.page.size
        for edit in edits {
            let alignment = PageLayout.Alignment(rawValue: edit.alignment.rawValue)!
            let shift = CGVector(dx: edit.shift.x * size.width, dy: edit.shift.y * size.height)
            var note = EditNote(page: number, block: edit.block)
            guard let id = edit.block else {
                guard edit.runs.contains(where: { !$0.text.allSatisfy(\.isWhitespace) }) else { continue }
                let result = Typesetter.set(edit.runs, alignment: alignment, at: CGPoint(x: shift.dx, y: shift.dy), width: edit.width * size.width)
                placed.append((result.letters, 0))
                note.isCrowded = result.bottom < 0
                notes.append(note)
                continue
            }
            guard blocks.indices.contains(id), blocks[id].text == edit.before, !blocks[id].isLocked else { throw Failure(.badRange, "the page has other text now") }
            let paragraph = layout.paragraphs[id], turn = CGAffineTransform(rotationAngle: -paragraph.angle * .pi / 180)
            let along = CGPoint(x: shift.dx, y: shift.dy).applying(turn)
            let result = setter.set(edit.runs, alignment: alignment, in: paragraph, shift: CGVector(dx: along.x, dy: along.y))
            let gone = Set(paragraph.lines[result.replaced].flatMap(\.glyphs))
            removed.formUnion(gone)
            removedRules.formUnion(layout.underlines.filter { !gone.isDisjoint(with: $0.value) }.keys)
            var letters = result.letters
            if paragraph.lines[0].isHidden, !gone.isEmpty {
                var inks: [[Double]] = []
                for line in paragraph.lines[result.replaced] {
                    let frame = CGRect(x: line.left - line.size * 0.3, y: line.base - line.size * 0.29, width: line.width + line.size * 0.6, height: line.size * 1.27)
                    let (paper, ink) = layout.picture?.shades(frame.applying(turn.inverted())) ?? (CGColor(gray: 1, alpha: 1), [0])
                    patches.append((frame, paragraph.angle, paper))
                    inks.append(ink)
                }
                for index in letters.indices where letters[index].style.ink == [0] { letters[index].style.ink = inks[0] }
            }
            if !letters.isEmpty { placed.append((letters, paragraph.angle)) }
            note.stoodIn = result.stoodIn
            note.isCrowded = isCrowded(result, id)
            if paragraph.angle == 0, !result.letters.isEmpty { note.grown = max(0, paragraph.bottom - result.bottom) / size.height }
            notes.append(note)
        }
    }

    /// Only what was free before counts: some papers are crowded already.
    private func isCrowded(_ result: Typesetter.Result, _ id: Int) -> Bool {
        guard let layout, !result.letters.isEmpty else { return false }
        let own = layout.paragraphs[id], frame = CGRect(x: result.left, y: result.bottom, width: result.right - result.left, height: result.top - result.bottom).insetBy(dx: 0.5, dy: 1)
        let before = CGRect(x: own.left, y: own.bottom, width: own.right - own.left, height: own.top - own.bottom).insetBy(dx: 0.5, dy: 1)
        let corner = CGPoint(x: frame.midX, y: frame.minY).applying(CGAffineTransform(rotationAngle: own.angle * .pi / 180))
        if !CGRect(origin: .zero, size: page.size).contains(corner) { return true }
        return layout.paragraphs.indices.contains { other in
            let paragraph = layout.paragraphs[other]
            guard other != id, paragraph.angle == own.angle else { return false }
            return paragraph.lines.contains { line in
                let line = CGRect(x: line.left, y: line.bottom, width: line.width, height: line.top - line.bottom)
                return line.intersects(frame) && !line.intersects(before)
            }
        }
    }

    // MARK: - With fonts of this Mac

    /// The colour each of the page's paints comes to.
    private lazy var inks = Dictionary(page.glyphs.map { ($0.paint, $0.ink) }) { first, _ in first }

    /// How the page paints such letters, unless they got another colour.
    private func paint(of style: TextStyle) -> Paint? { style.paint.flatMap { inks[$0] == style.ink ? page.paints[$0] : nil } }

    private func isMac(_ letter: Typesetter.Placed) -> Bool { if case .mac = letter.shape { letter.text != " " } else { false } }

    /// What is drawn with them, each before the letters of the page's own
    /// fonts that come after it, so that the words are read in their order:
    /// first the patches, then the letters of one of the texts.
    private(set) lazy var pieces: [(text: Int, letters: Range<Int>)?] = {
        var pieces: [(text: Int, letters: Range<Int>)?] = patches.isEmpty ? [] : [nil]
        for (text, item) in placed.enumerated() {
            var start: Int?
            for (index, letter) in item.letters.enumerated() {
                if isMac(letter) { start = start ?? index } else if letter.text != " ", let first = start {
                    pieces.append((text, first..<index))
                    start = nil
                }
            }
            if let start { pieces.append((text, start..<item.letters.count)) }
        }
        return pieces
    }()

    func draw(_ piece: Int, in context: CGContext) {
        guard let piece = pieces[piece] else {
            for patch in patches {
                context.saveGState()
                context.rotate(by: patch.angle * .pi / 180)
                context.setFillColor(patch.paper)
                context.fill(patch.frame)
                context.restoreGState()
            }
            return
        }
        let letters = Array(placed[piece.text].letters[piece.letters])
        context.saveGState()
        context.rotate(by: placed[piece.text].angle * .pi / 180)
        var index = 0
        while index < letters.count {
            guard isMac(letters[index]), case .mac(let name) = letters[index].shape else {
                index += 1
                continue
            }
            // As much in one piece as stands there without a gap, so that
            // words are found again. Spaces that fill a line are wider than
            // the font has them.
            let first = letters[index], space = Typesetter.width(of: " ", name, first.style.size)
            var text = first.text, right = first.x + first.width
            index += 1
            while index < letters.count, letters[index - 1].text != " " || abs(letters[index - 1].width - space) < 0.01, case .mac(name) = letters[index].shape, letters[index].style == first.style, letters[index].base == first.base, abs(letters[index].x - right) < 0.01 {
                text += letters[index].text
                right += letters[index].width
                index += 1
            }
            let line = Typesetter.line(text, name, first.style.size, first.style.color)
            context.textPosition = CGPoint(x: first.x, y: first.base + first.style.rise)
            context.setAlpha(paint(of: first.style)?.alpha ?? 1)
            CTLineDraw(line, context)
        }
        context.restoreGState()
    }

    // MARK: - With the fonts of the page

    /// For each stream of the page, the commands that say something else now.
    var rewritten: [Int: [Int: String]] {
        var pieces: [Int: [Int: [Int]]] = [:], changes: [Int: [Int: String]] = [:]
        for index in removed { pieces[page.glyphs[index].stream, default: [:]][page.glyphs[index].command, default: []].append(index) }
        for (stream, commands) in pieces {
            let content = page.streams[stream].content
            for (number, glyphs) in commands { changes[stream, default: [:]][number] = Self.without(glyphs.map { page.glyphs[$0] }, content.commands[number]) }
            // What a program is told to read instead of the letters is the old
            // text.
            var open: [Int] = []
            for (number, command) in content.commands.enumerated() {
                switch command.name {
                case "BMC", "BDC": open.append(number)
                case "EMC": open.removeLast(min(1, open.count))
                default:
                    guard commands[number] != nil else { continue }
                    for mark in open {
                        guard case .dictionary(var facts)? = content.commands[mark].operands.last, facts.removeValue(forKey: "ActualText") != nil, let tag = content.commands[mark].operands.first else { continue }
                        changes[stream]?[mark] = facts.isEmpty ? "\(tag.written) BMC" : "\(tag.written) \(ContentStream.Operand.dictionary(facts).written) BDC"
                    }
                }
            }
        }
        for index in removedRules where page.rules.indices.contains(index) {
            guard let range = page.rules[index].commands else { continue }
            for number in range { changes[page.rules[index].stream, default: [:]][number] = "" }
        }
        return changes
    }

    /// A command that shows text, with a gap as wide as each letter it loses.
    private static func without(_ glyphs: [Glyph], _ command: ContentStream.Command) -> String {
        guard let shown = command.operands.last else { return "" }
        let items: [ContentStream.Operand] = if case .array(let list) = shown { list } else { [shown] }
        let gone = Dictionary(grouping: glyphs, by: \.piece)
        var words = "", gap = 0.0
        func close() {
            if gap != 0 { words += (-gap).written + " " }
            gap = 0
        }
        for (piece, item) in items.enumerated() {
            switch item {
            case .number(let value): gap -= value
            case .string(let bytes):
                var place = 0
                for glyph in (gone[piece] ?? []).sorted(by: { $0.bytes.lowerBound < $1.bytes.lowerBound }) {
                    if place < glyph.bytes.lowerBound {
                        close()
                        words += Array(bytes[place..<glyph.bytes.lowerBound]).hexadecimal
                    }
                    gap += glyph.step
                    place = glyph.bytes.upperBound
                }
                if place < bytes.count {
                    close()
                    words += Array(bytes[place...]).hexadecimal
                }
            default: break
            }
        }
        close()
        let start = switch command.name {
        case "'": "T* "
        case "\"": "\((command.operands.first?.number ?? 0).written) Tw \((command.operands.dropFirst().first?.number ?? 0).written) Tc T* "
        default: ""
        }
        return start + "[" + words + "] TJ"
    }

    /// Commands for the new letters, on the upright page. Fonts, colours and
    /// the like have the names given here.
    func letters(_ name: (_ kind: String, _ stream: Int, _ name: String) -> String, _ drawing: (_ piece: Int) -> String) -> String {
        func written(_ kind: String, _ stream: Int, _ own: String) -> String { ContentStream.Operand.name(name(kind, stream, own)).written }
        func written(_ colour: Paint.Colour, _ isLine: Bool) -> String {
            let values = colour.values.map(\.written).joined(separator: " ")
            guard let space = colour.space else {
                let kind = [1: ("g", "G"), 3: ("rg", "RG"), 4: ("k", "K")][colour.values.count] ?? ("g", "G")
                return "\(values) \(isLine ? kind.1 : kind.0) "
            }
            let isPlain = ["DeviceGray", "DeviceRGB", "DeviceCMYK", "Pattern"].contains(space.name)
            let set = (isPlain ? "/" + space.name : written("/ColorSpace", space.stream, space.name)) + (isLine ? " CS " : " cs ")
            guard !colour.values.isEmpty || colour.pattern != nil else { return set }
            return set + values + " " + (colour.pattern.map { written("/Pattern", $0.stream, $0.name) + " " } ?? "") + (isLine ? "SCN " : "scn ")
        }
        var commands = patches.isEmpty ? "" : "\(drawing(0)) Do\n", lines = ""
        for (text, (letters, angle)) in placed.enumerated() {
            let radians = angle * .pi / 180, (cosine, sine) = (cos(radians), sin(radians))
            struct Piece { var bytes: [UInt8], x: Double, y: Double, width: Double, font: Int, size: Double, stretch: Double, slant: Double, paint: Paint }
            func write(_ pieces: [Piece]) {
                var index = 0
                while index < pieces.count {
                    let first = pieces[index]
                    func isAlike(_ piece: Piece) -> Bool {
                        piece.font == first.font && piece.size == first.size && piece.stretch == first.stretch && piece.slant == first.slant && piece.paint == first.paint && abs(piece.y - first.y) < 0.001
                    }
                    let paint = first.paint, isApart = !paint.states.isEmpty
                    // Transparency and such must not reach what comes after.
                    commands += (isApart ? "q " + paint.states.map { written("/ExtGState", $0.stream, $0.name) + " gs " }.joined() : "") + "BT "
                    commands += written(paint.fill, false) + "\(paint.mode) Tr " + ([1, 2].contains(paint.mode) ? written(paint.line, true) + "\(paint.width.written) w " : "")
                    let place = CGPoint(x: first.x * cosine - first.y * sine, y: first.x * sine + first.y * cosine)
                    let (a, c) = (first.stretch, first.slant)
                    let font = page.fontNames[first.font]
                    commands += "\(written("/Font", font.stream, font.name)) \(first.size.written) Tf \((a * cosine).written) \((a * sine).written) \((c * cosine - sine).written) \((c * sine + cosine).written) \(place.x.written) \(place.y.written) Tm ["
                    var x = first.x, bytes: [UInt8] = []
                    while index < pieces.count, isAlike(pieces[index]) {
                        let gap = (pieces[index].x - x) / first.size / first.stretch * 1000
                        if abs(gap) > 0.5 {
                            if !bytes.isEmpty { commands += bytes.hexadecimal }
                            commands += (-gap).written + " "
                            bytes = []
                            x = pieces[index].x
                        }
                        bytes += pieces[index].bytes
                        x += pieces[index].width
                        index += 1
                    }
                    commands += bytes.hexadecimal + "] TJ ET\(isApart ? " Q" : "")\n"
                }
            }
            var pieces: [Piece] = []
            for (number, letter) in letters.enumerated() {
                // Spaces inside are drawn along.
                if let piece = self.pieces.firstIndex(where: { $0?.text == text && $0?.letters.contains(number) == true }) {
                    if self.pieces[piece]?.letters.lowerBound == number {
                        write(pieces)
                        pieces = []
                        commands += "\(drawing(piece)) Do\n"
                    }
                    continue
                }
                switch letter.shape {
                case .mac: continue
                case .code(let code, let look):
                    let font = page.fonts[look.font]
                    var paint = paint(of: letter.style) ?? Paint(fill: .init(values: letter.style.ink))
                    if look.outline > 0 {
                        if paint.mode != 2 { (paint.mode, paint.line) = (2, paint.fill) }
                        paint.width = look.outline * letter.style.size
                    } else if paint.mode == 2 { paint.mode = 0 }
                    pieces.append(Piece(bytes: font.bytes(of: code), x: letter.x, y: letter.base + letter.style.rise, width: font.letter(code).width / 1000 * letter.style.size * look.stretch, font: look.font, size: letter.style.size,
                                        stretch: look.stretch, slant: look.slant, paint: paint))
                case .glyphs(let glyphs):
                    let turn = CGAffineTransform(rotationAngle: -radians), first = page.glyphs[glyphs[0]].origin.applying(turn)
                    for index in glyphs {
                        let glyph = page.glyphs[index], origin = glyph.origin.applying(turn), operand = page.streams[glyph.stream].content.commands[glyph.command].operands.last
                        var item = operand
                        if case .array(let list)? = operand { item = list[glyph.piece] }
                        guard case .string(let bytes)? = item else { continue }
                        pieces.append(Piece(bytes: Array(bytes[glyph.bytes]), x: letter.x + origin.x - first.x, y: letter.base + letter.style.rise + origin.y - first.y, width: glyph.end.applying(turn).x - origin.x,
                                            font: glyph.font, size: glyph.size, stretch: glyph.stretch, slant: glyph.slant, paint: page.paints[glyph.paint]))
                    }
                }
            }
            write(pieces)
            for (left, right, letter) in Self.underlines(of: letters) {
                let y = letter.base - letter.style.size * 0.11, thickness = max(0.4, letter.style.size * 0.05), ink = letter.style.ink.map(\.written).joined(separator: " ")
                let corners = [(left, y - thickness / 2), (right, y - thickness / 2), (right, y + thickness / 2), (left, y + thickness / 2)].map { CGPoint(x: $0.0 * cosine - $0.1 * sine, y: $0.0 * sine + $0.1 * cosine) }
                lines += "\(ink) \([1: "g", 3: "rg", 4: "k"][letter.style.ink.count] ?? "g") " + corners.enumerated().map { "\($1.x.written) \($1.y.written) \($0 == 0 ? "m" : "l") " }.joined() + "f\n"
            }
        }
        return commands + lines
    }

    private static func underlines(of letters: [Typesetter.Placed]) -> [(left: Double, right: Double, letter: Typesetter.Placed)] {
        var found: [(left: Double, right: Double, letter: Typesetter.Placed)] = []
        for letter in letters where letter.style.isUnderlined {
            if let last = found.last, last.letter.base == letter.base, last.letter.style.ink == letter.style.ink, abs(letter.x - last.right) < letter.style.size * 0.6 { found[found.count - 1].right = letter.x + letter.width } else { found.append((letter.x, letter.x + letter.width, letter)) }
        }
        return found
    }
}

/// Puts changed streams back: that of the page itself, and copies of drawings,
/// which other pages may use as well.
struct StreamWriter {
    let objects: PDFObjects
    var changes: [String: PDFObjects.Change]
    let folder: URL
    private var next: Int

    init(objects: PDFObjects, changes: [String: PDFObjects.Change], folder: URL) {
        self.objects = objects
        self.changes = changes
        self.folder = folder
        next = changes.keys.compactMap { Int($0.prefix { $0 != " " }) }.reduce(objects.highestNumber, max)
    }

    mutating func add(_ data: Data, _ dictionary: [String: Any] = [:]) throws -> String {
        next += 1
        let file = folder.appendingPathComponent("changed-\(next)")
        guard (try? data.write(to: file)) != nil else { throw Failure(.cannotWrite) }
        changes["\(next) 0 R"] = .stream(dictionary, data: file)
        return "\(next) 0 R"
    }

    /// Each stream of a page as the file has it: what it may use, and the
    /// drawing it is.
    func sources(of page: PageGlyphs, _ number: Int) -> (resources: [[String: Any]], references: [String?]) {
        var resources = [objects.resources(ofPage: objects.pages[number - 1])], references: [String?] = [nil]
        for stream in page.streams.dropFirst() {
            let (name, parent, _) = stream.path.last!
            let drawing = objects.dictionary(resources[parent]["/XObject"])?["/" + name] as? String
            references.append(drawing)
            resources.append(objects.dictionary(objects.dictionary(drawing)?["/Resources"]) ?? resources[parent])
        }
        return (resources, references)
    }

    /// A drawing with other commands, or only with what is needed to draw it.
    mutating func copy(of drawing: String?, _ data: Data, _ resources: [String: Any], isBare: Bool = false) throws -> String {
        var facts = objects.dictionary(drawing) ?? [:]
        if isBare { facts = facts.filter { ["/Type", "/Subtype", "/FormType", "/BBox", "/Matrix", "/Group"].contains($0.key) } }
        for key in ["/Length", "/Filter", "/DecodeParms", "/DL"] { facts[key] = nil }
        facts["/Resources"] = resources
        return try add(data, facts)
    }

    fileprivate mutating func write(_ editor: PageEditor, pieces: [String]? = nil) throws {
        let page = editor.page, (resources, references) = sources(of: page, editor.number)
        var drawings: [Int: [String: Any]] = [:], rewritten = editor.rewritten.mapValues { $0.mapValues { Data($0.utf8) } }
        try rewrite(page, &rewritten, &drawings, resources, references)

        let reference = objects.pages[editor.number - 1]
        guard var item = objects.dictionary(reference) else { throw Failure(.damaged) }
        if case .value(let known as [String: Any])? = changes[reference] { item = known }
        var own = objects.dictionary(item["/Resources"]) ?? resources[0], used: [String: [String: Any]] = [:], names: [String: String] = [:]
        for (index, piece) in (pieces ?? []).enumerated() { drawings[0, default: [:]]["/" + free("Words\(index)", in: resources[0], drawings[0])] = piece }
        let nameOf = Dictionary((drawings[0] ?? [:]).compactMap { item in (item.value as? String).map { ($0, item.key) } }) { first, _ in first }
        let letters = editor.letters({ kind, stream, name in
            if let known = names["\(kind) \(stream) \(name)"] { return known }
            var items = used[kind] ?? objects.dictionary(own[kind]) ?? [:], free = name
            if let source = objects.dictionary(resources[stream][kind])?["/" + name], !Self.isEqual(items["/" + free], source) {
                while items["/" + free] != nil { free += "x" }
                items["/" + free] = source
            }
            used[kind] = items
            names["\(kind) \(stream) \(name)"] = free
            return free
        }, { nameOf[pieces![$0]]! })
        for (kind, items) in used { own[kind] = items }

        var data = Data("q\n".utf8) + page.streams[0].content.replacing(rewritten[0] ?? [:]) + page.streams[0].content.ending
        if !letters.isEmpty { data += Data("\nq \(page.transform.inverted().command)\n\(letters)Q".utf8) }
        // Something may lie over it already.
        try put(data + Data("\n".utf8), extended(own, with: drawings[0]), on: editor.number, isLaid: pieces == nil)
    }

    /// Copies of the drawings with commands that change, down to those of the
    /// page itself.
    mutating func rewrite(_ page: PageGlyphs, _ rewritten: inout [Int: [Int: Data]], _ drawings: inout [Int: [String: Any]], _ resources: [[String: Any]], _ references: [String?]) throws {
        // Inner drawings come after the one that uses them.
        for index in page.streams.indices.dropFirst().reversed() {
            guard let commands = rewritten[index], objects.dictionary(references[index]) != nil else { continue }
            let (_, parent, command) = page.streams[index].path.last!
            let name = free("PageBay\(index)", in: resources[parent], drawings[parent])
            drawings[parent, default: [:]]["/" + name] = try copy(of: references[index], page.streams[index].content.replacing(commands), extended(resources[index], with: drawings[index]))
            rewritten[parent, default: [:]][command] = Data("/\(name) Do".utf8)
        }
        for command in page.streams[0].content.strays { rewritten[0, default: [:]][command] = Data() }
    }

    /// Gives a page its new commands.
    mutating func put(_ data: Data, _ resources: [String: Any], on number: Int, isLaid: Bool = false) throws {
        let reference = objects.pages[number - 1]
        guard var item = objects.dictionary(reference) else { throw Failure(.damaged) }
        if case .value(let known as [String: Any])? = changes[reference] { item = known }
        item["/Resources"] = resources
        let changed = try add(data), laid = isLaid ? item["/Contents"] as? [Any] : nil
        item["/Contents"] = laid.map { [$0.first!, changed, $0.last!] } ?? changed
        changes[reference] = .value(item)
    }

    /// Every object that a page leads to.
    func reached(from number: Int) -> Set<String> {
        var seen: Set<String> = [], open: [Any] = [objects.pages[number - 1]]
        while let item = open.popLast() {
            switch item {
            case let text as String:
                guard text.hasSuffix(" R"), seen.insert(text).inserted else { continue }
                switch changes[text] {
                case .value(let value)?: open.append(value)
                case .stream(let facts, _)?, .dictionary(let facts)?: open.append(facts)
                case nil: if let value = objects.value(text), !(value is String) { open.append(value) }
                }
            case let items as [Any]: open += items
            case let items as [String: Any]: open += items.filter { $0.key != "/Parent" }.values
            default: break
            }
        }
        return seen
    }

    /// A page that was changed before has names like these.
    func free(_ name: String, in resources: [String: Any], _ drawings: [String: Any]?) -> String {
        let taken = objects.dictionary(resources["/XObject"]) ?? [:]
        var name = name
        while taken["/" + name] != nil || drawings?["/" + name] != nil { name += "x" }
        return name
    }

    func extended(_ resources: [String: Any], with drawings: [String: Any]?) -> [String: Any] {
        guard let drawings else { return resources }
        return resources.merging(["/XObject": (objects.dictionary(resources["/XObject"]) ?? [:]).merging(drawings) { $1 }]) { $1 }
    }

    private static func isEqual(_ one: Any?, _ other: Any) -> Bool { (one as? NSObject) == (other as? NSObject) }
}

extension ContentStream {
    /// Commands that go back once too often, which every reader leaves out.
    var strays: [Int] {
        var depth = 0
        return commands.indices.filter { index in
            if commands[index].name == "q" { depth += 1 } else if commands[index].name == "Q" { depth -= 1 }
            defer { depth = max(0, depth) }
            return depth < 0
        }
    }

    /// Closes what a stream leaves open, and the one "q" put before it.
    var ending: Data {
        let depth = commands.reduce(0) { $1.name == "q" ? $0 + 1 : $1.name == "Q" ? max(0, $0 - 1) : $0 }
        return Data(String(repeating: "\nQ", count: depth + 1).utf8)
    }
}

extension CGAffineTransform {
    var numbers: String { [a, b, c, d, tx, ty].map { $0.written(8) }.joined(separator: " ") }
    var command: String { numbers + " cm" }
}

extension BinaryFloatingPoint {
    /// Short, and never with an exponent.
    var written: String { written(4) }

    func written(_ digits: Int) -> String {
        guard isFinite else { return "0" }
        let text = String(format: "%.\(digits)f", locale: Locale(identifier: "en_US_POSIX"), Double(self))
        let short = text.replacing(/\.?0+$/, with: "")
        return short == "-0" || short.isEmpty ? "0" : short
    }
}

extension [UInt8] {
    var hexadecimal: String { "<" + map { String(format: "%02X", $0) }.joined() + ">" }
}

extension ContentStream.Operand {
    var written: String {
        switch self {
        case .number(let value): value.written
        case .string(let bytes): bytes.hexadecimal
        case .name(let name): "/" + name.utf8.map { byte in (33...126).contains(byte) && !"()<>[]{}/%#".utf8.contains(byte) ? String(UnicodeScalar(byte)) : String(format: "#%02X", byte) }.joined()
        case .array(let items): "[" + items.map(\.written).joined(separator: " ") + "]"
        case .dictionary(let items): "<<" + items.map { ContentStream.Operand.name($0.key).written + " " + $0.value.written }.joined(separator: " ") + ">>"
        case .other: "null"
        }
    }
}
