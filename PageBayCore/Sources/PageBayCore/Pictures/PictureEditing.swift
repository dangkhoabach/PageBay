import CoreGraphics
import Foundation

extension Workspace {
    /// Moves, turns, exchanges and adds pictures. Everything else on the page
    /// stays as it was, and what lay over a picture still does.
    func edit(_ file: OpenedPDF, _ edits: [PictureEdit], to output: URL) throws {
        guard !edits.isEmpty else { throw Failure(.nothingSelected) }
        guard let document = CGPDFDocument(file.url as CFURL) else { throw Failure(.damaged) }
        let objects = try PDFObjects(of: file.url, with: qpdf, in: folder)
        // Core Graphics packs the new pictures, one on a page.
        var names: [String: Int] = [:], shapes: [(size: CGSize, turn: CGAffineTransform)] = []
        let layer = url("pictures.pdf")
        guard let context = CGContext(layer as CFURL, mediaBox: nil, nil) else { throw Failure(.cannotWrite) }
        for path in edits.compactMap(\.file) where names[path] == nil {
            try autoreleasepool {
                let (image, size, turn) = try Pictures.open(path)
                names[path] = shapes.count
                shapes.append((size, turn))
                var box = CGRect(x: 0, y: 0, width: 100, height: 100)
                context.beginPage(mediaBox: &box)
                context.draw(image, in: box)
                context.endPage()
            }
        }
        context.closePDF()

        var taken: [String: PDFObjects.Change] = [:], files: [String: PictureEditor.New] = [:]
        if !names.isEmpty {
            let made = try PDFObjects(of: layer, with: qpdf, in: folder, streams: "picture"), moved = objects.taking(made)
            taken = moved.changes
            for (path, index) in names {
                guard made.pages.indices.contains(index), let reference = made.dictionary(made.resources(ofPage: made.pages[index])["/XObject"])?.values.first, let own = moved.moved(reference) as? String else { throw Failure(.notAnImage) }
                files[path] = PictureEditor.New(reference: own, size: shapes[index].size, turn: shapes[index].turn)
            }
        }
        var writer = StreamWriter(objects: objects, changes: taken, folder: folder)
        for (number, edits) in Dictionary(grouping: edits, by: \.page).sorted(by: { $0.key < $1.key }) {
            guard let page = document.page(at: number), objects.pages.indices.contains(number - 1) else { throw Failure(.badRange) }
            var editor = try PictureEditor(PageGlyphs(page), edits, files)
            try editor.write(number, with: &writer)
        }
        try objects.write(writer.changes, to: output, with: qpdf, in: folder)
        try check(output, pages: file.pageCount)
        if let protection = file.protection { try protect(output, like: protection) }
    }
}

/// The edits of one page. A picture that moves is drawn with everything that
/// was set up for it, so that it is cut and shaded as before, but between the
/// other commands: what is before and after it, and in the drawings around
/// it, does not notice.
private struct PictureEditor {
    struct New {
        var reference: String
        var size: CGSize
        var turn: CGAffineTransform
    }

    private enum Part {
        case rest(Data)
        case picture(edit: Int, Data)
    }

    private let page: PageGlyphs
    private let edits: [PictureEdit]
    private let files: [String: New]
    private let shown: [(picture: DrawnPicture, block: PictureBlock)]
    /// By stream and command: the edits of pictures, and the drawings with
    /// such pictures in them.
    private var own: [Int: [Int: Int]] = [:]
    private var inner: [Int: [Int: Int]] = [:]
    private var drawings: [Int: [String: Any]] = [:]
    private var resources: [[String: Any]] = []
    private var references: [String?] = []

    init(_ page: PageGlyphs, _ edits: [PictureEdit], _ files: [String: New]) throws {
        (self.page, self.edits, self.files, shown) = (page, edits, files, page.shownPictures)
        for (index, edit) in edits.enumerated() {
            if let size = edit.placement?.size, !(size.width > 0 && size.height > 0 && size.width < 100 && size.height < 100) { throw Failure(.badRange, "a picture without a size") }
            guard let id = edit.picture else {
                guard edit.file != nil, edit.placement != nil else { throw Failure(.nothingSelected) }
                continue
            }
            guard shown.indices.contains(id), !shown[id].block.isLocked, let before = edit.before, before.isClose(to: shown[id].block.placement) else { throw Failure(.badRange, "the page has other pictures now") }
            var (stream, command) = shown[id].picture.place
            guard own[stream]?[command] == nil else { throw Failure(.badRange, "two edits of one picture") }
            own[stream, default: [:]][command] = index
            while let place = page.streams[stream].path.last {
                inner[place.stream, default: [:]][place.command] = stream
                (stream, command) = (place.stream, place.command)
            }
        }
    }

    mutating func write(_ number: Int, with writer: inout StreamWriter) throws {
        (resources, references) = writer.sources(of: page, number)
        let content = page.streams[0].content, back = page.transform.inverted()
        var data = Data("q\n".utf8), below = Data(), above = Data()
        for part in try parts(of: 0, &writer) {
            switch part {
            case .rest(let words): data += words
            case .picture(let index, let words):
                guard let place = edits[index].placement else { continue }
                // From where it was to where it goes, on the upright page.
                let old = shown[edits[index].picture!].block.placement.transform(on: page.size), move = old.inverted().concatenating(place.transform(on: page.size))
                let moved = Data("\nq \(page.transform.concatenating(move).concatenating(back).command)\n".utf8) + words + Data("\nQ\n".utf8)
                switch edits[index].order {
                case .kept: data += moved
                case .front: above += moved
                case .back: below += moved
                }
            }
        }
        for edit in edits where edit.picture == nil {
            guard let new = edit.file.flatMap({ files[$0] }), let place = edit.placement else { continue }
            let words = Data("\nq \(new.turn.concatenating(place.fitted(new.size, on: page.size).transform(on: page.size)).concatenating(back).command) \(name(of: new, 0, writer)) Do Q\n".utf8)
            if edit.order == .back { below += words } else { above += words }
        }
        try writer.put(below + data + content.ending + above, kept(0, writer), on: number)
    }

    /// The commands of a stream, cut where a picture is that changes. Each
    /// part stands for itself, but for the one "q" that is open around it.
    private mutating func parts(of stream: Int, _ writer: inout StreamWriter) throws -> [Part] {
        let content = page.streams[stream].content, strays = Set(content.strays), cuts = Set((own[stream] ?? [:]).keys).union((inner[stream] ?? [:]).keys)
        let setups = content.setups(at: cuts)
        var parts: [Part] = [], rest = Data(), place = 0
        for command in cuts.union(strays).sorted() {
            let range = content.commands[command].range
            rest += content.bytes[place..<range.lowerBound]
            place = range.upperBound
            guard let setup = setups[command] else { continue }
            func add(_ edit: Int, _ words: Data) {
                let isCut = edits[edit].order == .kept && edits[edit].placement != nil
                if isCut {
                    parts.append(.rest(rest + setup.closing(isDrawing: stream > 0)))
                    rest = setup.opening(isDrawing: stream > 0)
                }
                parts.append(.picture(edit: edit, setup.alone(words)))
            }
            if let edit = own[stream]?[command] {
                var words = content.words(of: command)
                if let new = edits[edit].file.flatMap({ files[$0] }), let target = edits[edit].placement {
                    let picture = shown[edits[edit].picture!]
                    let now = picture.picture.transform.concatenating(picture.block.placement.transform(on: page.size).inverted()).concatenating(target.transform(on: page.size))
                    let wanted = new.turn.concatenating(target.fitted(new.size, on: page.size).transform(on: page.size))
                    words = Data("\(wanted.concatenating(now.inverted()).command) \(name(of: new, stream, writer)) Do".utf8)
                }
                add(edit, words)
            } else if let drawing = inner[stream]?[command] {
                for part in try self.parts(of: drawing, &writer) {
                    switch part {
                    case .rest(let words): rest += try copy(of: drawing, Data("q\n".utf8) + words, in: stream, &writer)
                    case .picture(let edit, let words): add(edit, try copy(of: drawing, words, in: stream, &writer))
                    }
                }
            }
        }
        rest += content.bytes[place...]
        return parts + [.rest(stream > 0 ? rest + content.ending : rest)]
    }

    /// The command for a drawing with other commands.
    private mutating func copy(of drawing: Int, _ words: Data, in stream: Int, _ writer: inout StreamWriter) throws -> Data {
        let name = writer.free("PageBay\(drawing)", in: resources[stream], drawings[stream])
        drawings[stream, default: [:]]["/" + name] = try writer.copy(of: references[drawing], words, kept(drawing, writer))
        return Data(" /\(name) Do ".utf8)
    }

    private mutating func name(of new: New, _ stream: Int, _ writer: StreamWriter) -> String {
        if let known = drawings[stream]?.first(where: { $0.value as? String == new.reference }) { return known.key }
        let name = "/" + writer.free("Picture", in: resources[stream], drawings[stream])
        drawings[stream, default: [:]][name] = new.reference
        return name
    }

    /// What a stream may use, with the new pictures and without those that
    /// went: they would stay in the file, where nobody sees them.
    private func kept(_ stream: Int, _ writer: StreamWriter) -> [String: Any] {
        var all = writer.extended(resources[stream], with: drawings[stream])
        guard var pictures = writer.objects.dictionary(all["/XObject"]), !page.fonts.contains(where: \.isType3) else { return all }
        let commands = page.streams[stream].content.commands
        let gone = (own[stream] ?? [:]).filter { edits[$0.value].placement == nil || edits[$0.value].file != nil }.keys + Array((inner[stream] ?? [:]).keys)
        // A drawing without a list of its own uses that of the page.
        let isShared = page.streams.indices.dropFirst().contains { page.streams[$0].path.last!.stream == stream && writer.objects.dictionary(references[$0])?["/Resources"] == nil }
        for name in Set(gone.compactMap { commands[$0].operands.last?.name }) where !isShared {
            if !commands.indices.contains(where: { commands[$0].name == "Do" && commands[$0].operands.last?.name == name && !gone.contains($0) }) { pictures["/" + name] = nil }
        }
        all["/XObject"] = pictures
        return all
    }
}

/// Commands that only set something up, each kind once: the last one counts.
struct DrawingState {
    private var items: [(kind: String, words: Data)] = []
    var words: Data { items.reduce(Data()) { $0 + $1.words + Data("\n".utf8) } }

    mutating func add(_ kind: String, _ words: Data, without others: [String] = []) {
        if !kind.isEmpty { items.removeAll { $0.kind == kind || others.contains($0.kind) } }
        items.append((kind, words))
    }

    /// Returns false for a command that sets nothing up.
    @discardableResult
    mutating func take(_ number: Int, of content: ContentStream) -> Bool {
        let command = content.commands[number], words = content.words(of: number)
        switch command.name {
        case "cm": add("", words)
        case "gs": add("gs \(command.operands.last?.name ?? "")", words)
        case "w", "J", "j", "M", "d", "ri", "i", "Tf", "Tc", "Tw", "Tz", "TL", "Ts", "Tr": add(command.name, words)
        case "g", "rg", "k", "cs": add("fill", words, without: ["fills"])
        case "sc", "scn": add("fills", words)
        case "G", "RG", "K", "CS": add("line", words, without: ["lines"])
        case "SC", "SCN": add("lines", words)
        case "TD": add("TL", Data("\((-(command.numbers(1)?[0] ?? 0)).written(8)) TL".utf8))
        case "\"":
            guard command.operands.count > 2 else { return true }
            add("Tw", Data("\((command.operands[0].number ?? 0).written(8)) Tw".utf8))
            add("Tc", Data("\((command.operands[1].number ?? 0).written(8)) Tc".utf8))
        default: return false
        }
        return true
    }
}

/// Everything set up by the time a command comes, in the stream's own words.
struct Setup {
    /// For each "q" that is open, and for the stream itself.
    fileprivate var levels = [DrawingState()]
    /// Marked parts that are open. Only layers matter to what one sees.
    fileprivate var marks: [(isLayer: Bool, words: Data)] = []

    /// A picture with nothing around it.
    func alone(_ words: Data) -> Data {
        let layers = marks.filter(\.isLayer)
        var whole = Data()
        for layer in layers { whole += layer.words + Data("\n".utf8) }
        for level in levels { whole += level.words }
        return whole + words + Data(String(repeating: "\nEMC", count: layers.count).utf8)
    }

    func closing(isDrawing: Bool) -> Data {
        Data((String(repeating: "\nQ", count: levels.count) + (isDrawing ? String(repeating: "\nEMC", count: marks.count) : "") + "\n").utf8)
    }

    /// As it was before `closing`. In a drawing cut in two, its "q" is there
    /// already.
    func opening(isDrawing: Bool) -> Data {
        var data = Data()
        if isDrawing { for mark in marks { data += (mark.isLayer ? mark.words : Data("/Span BMC".utf8)) + Data("\n".utf8) } }
        for (index, level) in levels.enumerated() { data += (index > 0 || !isDrawing ? Data("q\n".utf8) : Data()) + level.words }
        return data
    }
}

extension ContentStream {
    func setups(at places: Set<Int>) -> [Int: Setup] {
        guard let last = places.max() else { return [:] }
        var found: [Int: Setup] = [:], setup = Setup(), path: Int?, clip: Int?
        for (number, command) in commands[...last].enumerated() {
            if places.contains(number) { found[number] = setup }
            switch command.name {
            case "q": setup.levels.append(DrawingState())
            case "Q": if setup.levels.count > 1 { setup.levels.removeLast() }
            case "BMC", "BDC": setup.marks.append((command.operands.first?.name == "OC", words(of: number)))
            case "EMC": if !setup.marks.isEmpty { setup.marks.removeLast() }
            case "m", "re": path = path ?? number
            case "W", "W*": clip = number
            case "S", "s", "f", "F", "f*", "B", "B*", "b", "b*", "n":
                if let path, let clip { setup.levels[setup.levels.count - 1].add("", Data(bytes[commands[path].range.lowerBound..<commands[clip].range.upperBound]) + Data(" n".utf8)) }
                (path, clip) = (nil, nil)
            default: setup.levels[setup.levels.count - 1].take(number, of: self)
            }
        }
        return found
    }
}
