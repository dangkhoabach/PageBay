import CoreGraphics
import Foundation

extension Workspace {
    func annotations(of file: OpenedPDF) throws -> Annotations {
        let objects = try PDFObjects(of: file.url, with: qpdf, in: folder), signposts = Signposts(of: objects)
        var notes: [Note] = []
        for (page, reference) in objects.pages.enumerated() {
            for (place, item) in (objects.value(objects.dictionary(reference)?["/Annots"]) as? [Any] ?? []).enumerated() {
                guard let facts = objects.dictionary(item) else { continue }
                if let note = objects.note(facts, id: item as? String ?? "@\(page + 1).\(place)", page: page + 1, signposts) { notes.append(note) }
            }
        }
        var count = 0
        func item(_ entry: Signposts.Entry) -> OutlineItem {
            var item = OutlineItem(title: objects.text(entry.title) ?? "", page: entry.target?.page, top: entry.target.flatMap { Signposts.top(of: $0.view) }, isOpen: entry.isOpen)
            item.origin = count
            count += 1
            item.kids = entry.kids.map(item(_:))
            return item
        }
        return Annotations(notes: notes, outline: signposts.outline.map(item))
    }

    /// Lays notes on the pages, changes some that are there and takes others
    /// away. The pages themselves stay as they are.
    func annotate(_ file: OpenedPDF, with work: Annotations, to output: URL) throws {
        let objects = try PDFObjects(of: file.url, with: qpdf, in: folder)
        guard work.notes.allSatisfy({ objects.pages.indices.contains($0.page - 1) }) else { throw Failure(.badRange) }
        let drawn = work.notes.filter(\.hasLook), layer = url("notes.pdf")
        var changes: [String: PDFObjects.Change] = [:], looks: [String: String] = [:]
        if !drawn.isEmpty {
            guard let context = CGContext(layer as CFURL, mediaBox: nil, nil) else { throw Failure(.cannotWrite) }
            for note in drawn {
                var image: CGImage?
                if case .picture(let path) = note.kind {
                    image = MarkPicture.open(path, isCutOut: false)
                    guard image != nil else { throw Failure(.notAnImage) }
                }
                var box = CGRect(origin: .zero, size: note.bounds.size)
                context.beginPage(mediaBox: &box)
                context.translateBy(x: -note.bounds.minX, y: -note.bounds.minY)
                NotePainter.draw(note, image: image, in: context)
                context.endPage()
            }
            context.closePDF()
            let taken = try objects.drawings(of: PDFObjects(of: layer, with: qpdf, in: folder, streams: "note"), drawn.map { (.identity, $0.bounds.size) })
            changes = taken.changes
            looks = Dictionary(uniqueKeysWithValues: zip(drawn.map(\.id), taken.references))
        }
        var next = changes.keys.compactMap { Int($0.prefix { $0 != " " }) }.reduce(objects.highestNumber, max)

        let gone = Set(work.removed), byPage = Dictionary(grouping: work.notes, by: \.page)
        for (index, reference) in objects.pages.enumerated() {
            guard var page = objects.dictionary(reference) else { continue }
            let old = objects.value(page["/Annots"]) as? [Any] ?? [], own = byPage[index + 1] ?? []
            var kept: [Any] = [], known = Set<String>()
            for (place, item) in old.enumerated() {
                let id = item as? String ?? "@\(index + 1).\(place)", facts = objects.dictionary(item) ?? [:]
                // What hangs on to a note goes with it: its window, answers.
                if gone.contains(id) || (facts["/Parent"] as? String).map(gone.contains) == true && facts["/Subtype"] as? String == "/Popup" || (facts["/IRT"] as? String).map(gone.contains) == true { continue }
                guard let note = own.first(where: { $0.id == id }) else {
                    kept.append(item)
                    continue
                }
                known.insert(id)
                let new = objects.facts(of: note, look: looks[id], over: facts)
                if let reference = item as? String {
                    changes[reference] = .value(new)
                    kept.append(item)
                } else { kept.append(new) }
            }
            for note in own where !known.contains(note.id) {
                guard note.isNew else { throw Failure(.badRange, "the page has other notes now") }
                next += 1
                changes["\(next) 0 R"] = .value(objects.facts(of: note, look: looks[note.id], over: [:]))
                kept.append("\(next) 0 R")
            }
            guard kept.count != old.count || !own.isEmpty else { continue }
            page["/Annots"] = kept.isEmpty ? nil : kept
            changes[reference] = .value(page)
        }

        if let outline = work.outline, let reference = objects.catalogReference {
            var origins: [Signposts.Entry] = []
            func collect(_ entries: [Signposts.Entry]) {
                for entry in entries {
                    origins.append(entry)
                    collect(entry.kids)
                }
            }
            collect(Signposts(of: objects).outline)
            func entry(_ item: OutlineItem) -> Signposts.Entry {
                let old = item.origin.flatMap { origins.indices.contains($0) ? origins[$0] : nil }, isSame = old?.target?.page == item.page && old?.target.flatMap { Signposts.top(of: $0.view) } == item.top
                return Signposts.Entry(title: "u:" + item.title, extras: (old?.extras ?? [:]).filter { $0.key != "/A" || item.page == nil }, target: isSame ? old?.target : item.page.map { ($0, Signposts.view(top: item.top)) },
                                       isOpen: item.isOpen, kids: item.kids.map(entry))
            }
            var catalog = objects.catalog
            catalog["/Outlines"] = Signposts.write(outline.map { (entry($0), 0) }, from: &next, into: &changes) { objects.pages.indices.contains($1 - 1) ? objects.pages[$1 - 1] : nil }
            changes[reference] = .value(catalog)
        }
        guard !changes.isEmpty else { throw Failure(.nothingSelected) }
        try objects.write(changes, to: output, with: qpdf, in: folder)
        try check(output, pages: file.pageCount)
        if let protection = file.protection { try protect(output, like: protection) }
    }
}

extension Note {
    fileprivate var hasLook: Bool {
        switch kind {
        case .link, .other: false
        default: true
        }
    }

    fileprivate var subtype: String {
        switch kind {
        case .highlight: "Highlight"
        case .underline: "Underline"
        case .strike: "StrikeOut"
        case .sticker: "Text"
        case .text: "FreeText"
        case .ink: "Ink"
        case .box: "Square"
        case .oval: "Circle"
        case .line: "Line"
        case .stamp, .picture: "Stamp"
        case .link: "Link"
        case .other(let name): name
        }
    }
}

extension PDFObjects {
    /// Where PageBay writes down the note as it made it, to open it again
    /// exactly: a stamp or a curve cannot be read out of the standard entries.
    private static let own = "/PageBayNote"

    fileprivate func facts(of note: Note, look: String?, over old: [String: Any]) -> [String: Any] {
        let bounds = note.bounds
        var facts = old, plain = note
        facts["/Type"] = "/Annot"
        facts["/Subtype"] = "/" + note.subtype
        facts["/Rect"] = [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY]
        facts["/M"] = "u:" + About.text(Date())
        if case .other = note.kind {
            facts["/Contents"] = note.words.isEmpty ? nil : "u:" + note.words
            return facts
        }
        facts["/F"] = 4
        // Older words with styles, edges PageBay does not draw, and the copy
        // Preview would rather believe.
        for key in ["/RC", "/DS", "/BE", "/RD", "/AS", "/AAPL:AKExtras"] { facts[key] = nil }
        if case .link(let target) = note.kind {
            (facts["/A"], facts["/Dest"], facts["/PA"]) = (nil, nil, nil)
            facts["/Border"] = [0, 0, 0]
            switch target {
            case .web(let address): facts["/A"] = ["/S": "/URI", "/URI": "u:" + address]
            case .page(let number, let top): if pages.indices.contains(number - 1) { facts["/Dest"] = [pages[number - 1]] + Signposts.view(top: top) }
            }
            return facts
        }
        facts["/AP"] = look.map { ["/N": $0] }
        facts["/Contents"] = "u:" + note.words
        facts["/C"] = note.ink
        facts["/CA"] = note.opacity
        if note.isNew { facts["/NM"] = "u:" + note.id }
        func numbers(_ points: [CGPoint]) -> [Double] { points.flatMap { [$0.x, $0.y] } }
        switch note.kind {
        // In the order every program writes them, whatever the standard says.
        case .highlight(let quads), .underline(let quads), .strike(let quads): facts["/QuadPoints"] = quads.flatMap { numbers([$0.d, $0.c, $0.a, $0.b]) }
        case .sticker:
            facts["/Name"] = "/Note"
            // Stays as large and as it stands however the page is shown.
            facts["/F"] = 4 | 8 | 16
        case .text(_, let size):
            facts["/DA"] = "u:/Helv \(size.written) Tf \(note.ink.map(\.written).joined(separator: " ")) rg"
            facts["/C"] = note.fill
            facts["/BS"] = ["/W": 0]
        case .ink(let strokes):
            facts["/InkList"] = strokes.map(numbers)
            facts["/BS"] = ["/W": note.width]
        case .box, .oval:
            facts["/IC"] = note.fill
            facts["/BS"] = ["/W": note.width]
        case .line(let from, let to, let isArrow):
            facts["/L"] = numbers([from, to])
            facts["/LE"] = ["/None", isArrow ? "/ClosedArrow" : "/None"]
            facts["/IC"] = isArrow ? note.ink : nil
            facts["/BS"] = ["/W": note.width]
        case .stamp: facts["/Name"] = "/PageBay"
        case .picture, .link, .other: break
        }
        // A picture's file may be gone tomorrow.
        if case .picture = note.kind { plain.kind = .other("Stamp") }
        (plain.id, plain.date, plain.author) = ("", nil, nil)
        facts[Self.own] = (try? JSONEncoder().encode(plain)).map { "u:" + String(decoding: $0, as: UTF8.self) }
        return facts
    }

    /// What an annotation is here; nil for windows and boxes of a form.
    fileprivate func note(_ facts: [String: Any], id: String, page: Int, _ signposts: Signposts) -> Note? {
        guard let subtype = (value(facts["/Subtype"]) as? String)?.dropFirst(), !["Popup", "Widget"].contains(subtype), let rect = rectangle(facts["/Rect"]), (value(facts["/F"]) as? Int ?? 0) & 2 == 0 else { return nil }
        func numbers(_ item: Any?) -> [Double] { (value(item) as? [Any] ?? []).compactMap { (value($0) as? NSNumber)?.doubleValue } }
        func points(_ item: Any?) -> [CGPoint] {
            let all = numbers(item)
            return stride(from: 0, to: all.count - 1, by: 2).map { CGPoint(x: all[$0], y: all[$0 + 1]) }
        }
        func colour(_ item: Any?) -> [Double]? {
            let all = numbers(item)
            switch all.count {
            case 1: return [all[0], all[0], all[0]]
            case 3: return all
            case 4: return (0..<3).map { (1 - all[$0]) * (1 - all[3]) }
            default: return nil
            }
        }
        let words = (text(facts["/Contents"]) ?? "").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let ink = colour(facts["/C"])
        let turn = ((inherited("/Rotate", ofPage: pages[page - 1]) as? Int ?? 0) % 360 + 360) % 360
        var note = Note(id: id, page: page, kind: .other(String(subtype)), frame: rect, turn: turn, ink: ink ?? [1, 0.8, 0.2], fill: colour(facts["/IC"]), width: 1, opacity: (value(facts["/CA"]) as? NSNumber)?.doubleValue ?? 1, words: words)
        note.author = text(facts["/T"]).flatMap { $0.isEmpty ? nil : $0 }
        note.date = text(facts["/M"] ?? facts["/CreationDate"]).flatMap(About.date)
        if let written = text(facts[Self.own]), var own = try? JSONDecoder().decode(Note.self, from: Data(written.utf8)), own.words == words {
            // Unless another program has changed it since.
            let bounds = own.bounds, isText = if case .text = own.kind { true } else { false }
            if abs(bounds.minX - rect.minX) + abs(bounds.minY - rect.minY) + abs(bounds.width - rect.width) + abs(bounds.height - rect.height) < 0.1, isText || zip(own.ink, ink ?? []).allSatisfy({ abs($0 - $1) < 0.01 }) {
                (own.id, own.page, own.turn, own.date, own.author) = (id, page, turn, note.date, note.author)
                return own
            }
        }
        note.width = (value(dictionary(facts["/BS"])?["/W"]) as? NSNumber)?.doubleValue ?? { $0.count > 2 ? $0[2] : 1 }(numbers(facts["/Border"]))
        switch subtype {
        case "Highlight", "Underline", "StrikeOut", "Squiggly":
            let all = points(facts["/QuadPoints"])
            var quads = stride(from: 0, to: all.count - 3, by: 4).map { Note.Quad(all[$0 + 2], all[$0 + 3], all[$0 + 1], all[$0]) }
            if quads.isEmpty { quads = [Note.Quad(rect, turn: turn)] }
            note.kind = subtype == "Highlight" ? .highlight(quads) : subtype == "StrikeOut" ? .strike(quads) : .underline(quads)
        case "Text": note.kind = .sticker
        case "FreeText":
            let look = look(of: facts).split(whereSeparator: \.isWhitespace).map(String.init), size = look.firstIndex(of: "Tf").flatMap { $0 > 0 ? Double(look[$0 - 1]) : nil } ?? 12
            for (name, count) in [("rg", 3), ("g", 1), ("k", 4)] { if let at = look.firstIndex(of: name), at >= count { note.ink = colour(look[(at - count)..<at].compactMap(Double.init)) ?? [0, 0, 0] } }
            if ink != nil, !look.contains("rg"), !look.contains("g"), !look.contains("k") { note.ink = [0, 0, 0] }
            (note.kind, note.fill) = (.text(font: "Helvetica", size: size > 0 ? size : 12), ink)
        case "Ink":
            let strokes = (value(facts["/InkList"]) as? [Any] ?? []).map(points).filter { !$0.isEmpty }
            if !strokes.isEmpty { note.kind = .ink(strokes) }
        case "Square": note.kind = .box
        case "Circle": note.kind = .oval
        case "Line":
            let ends = points(facts["/L"]), heads = (value(facts["/LE"]) as? [Any] ?? []).compactMap { value($0) as? String }
            if ends.count == 2 {
                let isBack = heads.first?.contains("Arrow") == true && heads.last?.contains("Arrow") != true
                note.kind = .line(from: ends[isBack ? 1 : 0], to: ends[isBack ? 0 : 1], isArrow: heads.contains { $0.contains("Arrow") })
            }
        case "Link":
            let action = dictionary(facts["/A"])
            if value(action?["/S"]) as? String == "/URI" {
                note.kind = .link(.web(text(action?["/URI"]) ?? ""))
            } else if let (page, top) = signposts.lead(of: facts, in: self) { note.kind = .link(.page(page, top: top)) } else { return nil }
        default: break
        }
        return note
    }

    /// macOS writes the look of words as a name, with its spaces in figures.
    private func look(of facts: [String: Any]) -> String {
        if let text = text(facts["/DA"]) { return text }
        return (value(facts["/DA"]) as? String ?? "").replacing(/#([0-9a-fA-F]{2})/) { String(UnicodeScalar(UInt8($0.1, radix: 16)!)) }
    }

    /// Something a page may have from any of its parents.
    func inherited(_ key: String, ofPage reference: String) -> Any? {
        var node = dictionary(reference)
        for _ in 0..<64 {
            guard let current = node else { return nil }
            if let found = value(current[key]) { return found }
            node = dictionary(current["/Parent"])
        }
        return nil
    }
}
