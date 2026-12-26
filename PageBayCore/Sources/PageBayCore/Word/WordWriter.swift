import CoreGraphics
import CoreText
import Foundation

extension Workspace {
    /// Makes a Word file of the pages. Pages without words have to be
    /// recognised first. Returns false when there is nothing to write.
    func writeWord(of file: OpenedPDF, to output: URL, progress: (Int, Int) -> Void) throws -> Bool {
        let zip = try ZipWriter(output), media = WordMedia(zip)
        var stories: [PageStory] = []
        let scanFont = Self.scanFont(of: file)
        // The document keeps what it read of every page.
        for start in stride(from: 0, to: file.pageCount, by: 20) {
            guard let document = CGPDFDocument(file.url as CFURL) else { throw Failure(.damaged) }
            for index in start..<min(start + 20, file.pageCount) {
                guard let page = document.page(at: index + 1) else { throw Failure(.damaged) }
                try autoreleasepool { stories.append(try PageStory(page, scanFont: scanFont, media: media.add)) }
                progress(index + 1, file.pageCount)
            }
        }
        guard stories.contains(where: { !$0.items.isEmpty }) else { return false }
        let title = CGPDFDocument(file.url as CFURL)?.info?.string("Title")
        try WordWriter(stories, media: media).write(to: zip, title: title ?? "")
        try zip.close()
        return true
    }
}

extension Workspace {
    /// What most of a few scanned pages say. A file that does not begin with
    /// scans is taken for typed.
    fileprivate static func scanFont(of file: OpenedPDF) -> String? {
        guard let document = CGPDFDocument(file.url as CFURL) else { return nil }
        var votes: [String: Int] = [:], tried = 0
        for index in 0..<file.pageCount where tried < 12 && votes.values.reduce(0, +) < 5 {
            autoreleasepool {
                guard let page = document.page(at: index + 1), PageGlyphs(page).isScan else { return }
                tried += 1
                if let font = PageLayout(page).scanFont { votes[font, default: 0] += 1 }
            }
            if index == 2, tried == 0 { break }
        }
        return votes.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key
    }
}

/// The pictures of the file, each one kept once.
final class WordMedia {
    private let zip: ZipWriter
    private var known: [Data: String] = [:]
    private(set) var links: [(id: String, kind: String, target: String, isOutside: Bool)] = []

    init(_ zip: ZipWriter) { self.zip = zip }

    func add(_ picture: PagePicture) throws -> String {
        // Its length and check sum tell it from the others.
        var key = Data(), check = ZipWriter.check(of: picture.data), count = picture.data.count
        withUnsafeBytes(of: &check) { key.append(contentsOf: $0) }
        withUnsafeBytes(of: &count) { key.append(contentsOf: $0) }
        if let name = known[key] { return name }
        let file = "media/image\(known.count + 1).\(picture.isJPEG ? "jpeg" : "png")", id = "rIdP\(known.count + 1)"
        try zip.add("word/" + file, picture.data, isPacked: true)
        links.append((id, "image", file, false))
        known[key] = id
        return id
    }

    func link(_ target: String) -> String {
        if let known = links.first(where: { $0.isOutside && $0.target == target }) { return known.id }
        links.append(("rIdL\(links.count + 1)", "hyperlink", target, true))
        return links.last!.id
    }
}

/// Writes the parts of a Word file.
private final class WordWriter {
    private struct Running { var top: [StoryItem] = [], bottom: [StoryItem] = [] }
    /// Where a paragraph stands: the room between two sides.
    private struct Room { var left: Double, right: Double }
    private struct Margins { var left = 72.0, right = 72.0, top = 72.0, bottom = 72.0 }

    private var stories: [PageStory]
    private let media: WordMedia
    private var pages: [(items: [StoryItem], notes: [StoryItem], size: CGSize)]
    private var running: [Running]
    /// Number on the first page, and whether pages have any.
    private var firstNumber: Int?
    /// What to add to the place of each page for its number, and the pages
    /// where an annex counts anew.
    private var numbering: [Int?] = []
    private var restarts: Set<Int> = []
    /// Of each page. Those of one size have the same.
    private var margins: [Margins] = []
    private var footnotes: [(mark: String, paragraphs: [StoryText], isOwn: Bool)] = []
    private let usual: TextStyle
    private let language: String
    private var pictureCount = 0
    private var naturals: [String: Double] = [:]
    private var families: [String: String] = [:]
    private var faces: [String: String] = [:]
    private var widths: [String: Double] = [:]

    init(_ stories: [PageStory], media: WordMedia) {
        self.stories = stories
        self.media = media
        pages = stories.map { ($0.items, $0.notes, $0.size) }
        running = stories.map { _ in Running() }
        // What most of the text looks like is said once, for all of it.
        var counts: [TextStyle: Int] = [:], hasVietnamese = false
        func count(_ items: [StoryItem]) {
            for item in items {
                if case .table(let table) = item.content { table.cells.forEach { count($0.items) } }
                for run in item.text?.runs ?? [] {
                    counts[TextStyle(font: run.style.font, size: (run.style.size * 2).rounded() / 2), default: 0] += run.text.count
                    hasVietnamese = hasVietnamese || run.text.contains { "ăđơưạảấầậắằặẹẻếềệịọỏốồộớờợụủứừựỳỷỹĂĐƠƯ".contains($0) }
                }
            }
        }
        stories.forEach { count($0.items) }
        usual = counts.max { ($0.value, $0.key.size) < ($1.value, $1.key.size) }?.key ?? TextStyle()
        language = hasVietnamese ? "vi-VN" : "en-US"
    }

    func write(to zip: ZipWriter, title: String) throws {
        takeRunning()
        measure()
        findNotes()
        let body = body()
        var parts: [(name: String, kind: String, content: String)] = [("document", "main", body)]
        let space = "xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" xmlns:wp=\"http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing\" xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:pic=\"http://schemas.openxmlformats.org/drawingml/2006/picture\""
        for part in runningParts { parts.append((part.name, part.isTop ? "header" : "footer", "<w:\(part.isTop ? "hdr" : "ftr") \(space)>\(part.content)</w:\(part.isTop ? "hdr" : "ftr")>")) }
        parts[0].content = "<w:document \(space)><w:body>\(body)</w:body></w:document>"
        if !footnotes.isEmpty { parts.append(("footnotes", "footnotes", notesPart(space))) }
        parts.append(("styles", "styles", styles))
        parts.append(("settings", "settings", settings))

        let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n", office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships", package = "http://schemas.openxmlformats.org/package/2006"
        var kinds = "", relations = ""
        for part in parts {
            try zip.add("word/\(part.name).xml", Data((head + part.content).utf8))
            kinds += "<Override PartName=\"/word/\(part.name).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.\(part.kind == "main" ? "document.main" : part.kind)+xml\"/>"
            if part.kind != "main" { relations += "<Relationship Id=\"rId_\(part.name)\" Type=\"\(office)/\(part.kind)\" Target=\"\(part.name).xml\"/>" }
        }
        for link in media.links { relations += "<Relationship Id=\"\(link.id)\" Type=\"\(office)/\(link.kind)\" Target=\"\(Self.escaped(link.target))\"\(link.isOutside ? " TargetMode=\"External\"" : "")/>" }
        let list = "<Relationships xmlns=\"\(package)/relationships\">"
        try zip.add("word/_rels/document.xml.rels", Data((head + list + relations + "</Relationships>").utf8))
        // Pictures and links in these parts are looked up beside them.
        for part in parts where ["header", "footer", "footnotes"].contains(part.kind) {
            let own = media.links.filter { part.content.contains("\"\($0.id)\"") }
            guard !own.isEmpty else { continue }
            let lines = own.map { "<Relationship Id=\"\($0.id)\" Type=\"\(office)/\($0.kind)\" Target=\"\(Self.escaped($0.target))\"\($0.isOutside ? " TargetMode=\"External\"" : "")/>" }.joined()
            try zip.add("word/_rels/\(part.name).xml.rels", Data((head + list + lines + "</Relationships>").utf8))
        }
        try zip.add("docProps/core.xml", Data((head + "<cp:coreProperties xmlns:cp=\"\(package)/metadata/core-properties\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><dc:title>\(Self.escaped(title))</dc:title></cp:coreProperties>").utf8))
        try zip.add("_rels/.rels", Data((head + list + "<Relationship Id=\"rId1\" Type=\"\(office)/officeDocument\" Target=\"word/document.xml\"/><Relationship Id=\"rId2\" Type=\"\(package)/relationships/metadata/core-properties\" Target=\"docProps/core.xml\"/></Relationships>").utf8))
        try zip.add("[Content_Types].xml", Data((head + "<Types xmlns=\"\(package)/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Default Extension=\"png\" ContentType=\"image/png\"/><Default Extension=\"jpeg\" ContentType=\"image/jpeg\"/>\(kinds)<Override PartName=\"/docProps/core.xml\" ContentType=\"application/vnd.openxmlformats-package.core-properties+xml\"/></Types>").utf8))
    }

    // MARK: - Headers and footers

    /// What stands at the same place of many pages is said once.
    private func takeRunning() {
        guard pages.count > 1 else { return }
        func key(_ item: StoryItem, _ page: CGSize) -> String? {
            guard item.frame.midY > page.height * 0.86 || item.frame.midY < page.height * 0.11 else { return nil }
            switch item.content {
            // The head of a letter or a form is at the top of many pages too.
            case .text(let text) where text.string.contains(/(?i)cộng h(òa|oà) xã hội|độc lập ?[-–—]/): return nil
            case .text(let text): return text.lineCount < 3 ? "T\(Int(text.firstBase / 5)) " + text.string.replacing(/\d+/, with: "#").trimmingCharacters(in: .whitespaces) : nil
            case .rule: return "R\(Int(item.frame.minY / 5)) \(Int(item.frame.width / 12))"
            case .picture(let name): return "P\(name) \(Int(item.frame.minY / 5))"
            case .table: return nil
            }
        }
        var counts: [String: Set<Int>] = [:]
        for (index, page) in pages.enumerated() { for item in page.items { if let key = key(item, page.size) { counts[key, default: []].insert(index) } } }
        let enough = max(2, Int((Double(pages.count) * 0.3).rounded(.up)))
        // A number alone has to go up with the pages.
        var offsets: [Int: Int] = [:]
        for (index, page) in pages.enumerated() {
            for item in page.items where key(item, page.size) != nil { for match in (item.text?.string ?? "").matches(of: /\d+/) { if let number = Int(match.output), number < 100_000 { offsets[number - index, default: 0] += 1 } } }
        }
        if let best = offsets.max(by: { ($0.value, -$0.key) < ($1.value, -$1.key) }), best.value >= max(2, pages.count / 2), best.key >= 0 { firstNumber = best.key }
        let own = pages.map { page in page.items.lazy.filter { key($0, page.size) != nil }.compactMap(Self.number).first }
        numbering = pages.map { _ in nil }
        var offset = firstNumber
        for index in pages.indices {
            defer { numbering[index] = offset }
            guard let number = own[index], number - index != offset else { continue }
            // The first page of a part often has none.
            let isSecond = number == 2 && index > 0 && own[index - 1] == nil
            guard isSecond || (index + 1..<min(index + 4, pages.count)).contains(where: { own[$0] == number + $0 - index }) else { continue }
            offset = number - index
            let start = isSecond ? index - 1 : index
            numbering[start] = offset
            if start == 0 { firstNumber = offset } else { restarts.insert(start) }
        }
        for index in pages.indices {
            let size = pages[index].size
            pages[index].items.removeAll { item in
                guard let key = key(item, size) else { return false }
                let isNumber = Self.number(item).map { $0 - index == numbering[index] } ?? false
                let isBare = key.hasSuffix(" #")
                guard isNumber || !isBare && counts[key]!.count >= enough else { return false }
                if item.frame.midY > size.height / 2 { running[index].top.append(item) } else { running[index].bottom.append(item) }
                return true
            }
            // A line only goes with the words it belongs to.
            for part in [\Running.top, \Running.bottom] where !running[index][keyPath: part].contains(where: { $0.text != nil }) {
                pages[index].items += running[index][keyPath: part].filter { if case .rule = $0.content { true } else { false } }
                running[index][keyPath: part].removeAll { if case .rule = $0.content { true } else { false } }
            }
        }
    }

    /// A number and nothing else, or what a scan makes of it.
    private static func number(_ item: StoryItem) -> Int? { item.text?.string.wholeMatch(of: /[-–—:.,·•'| ]*(\d{1,4})[-–—:.,·•'| ]*/).flatMap { Int($0.1) } }

    private lazy var runningParts: [(name: String, isTop: Bool, kind: String, content: String)] = {
        var parts: [(name: String, isTop: Bool, kind: String, content: String)] = []
        for isTop in [true, false] {
            let part = isTop ? \Running.top : \Running.bottom, used = running.indices.filter { !running[$0][keyPath: part].isEmpty }
            guard !used.isEmpty else { continue }
            func best(isOdd: Bool) -> Int? { used.filter { ($0 + (numbering[$0] ?? 1)) % 2 == (isOdd ? 1 : 0) && ($0 > 0 || used.count == 1) }.max { (running[$0][keyPath: part].count, -$0) < (running[$1][keyPath: part].count, -$1) } }
            func look(_ index: Int?) -> [String] { index.map { running[$0][keyPath: part].map { "\($0.text?.string.replacing(/\d+/, with: "#") ?? "") \(Int($0.frame.midX / 15))" }.sorted() } ?? [] }
            let odd = best(isOdd: true), even = best(isOdd: false), name = isTop ? "header" : "footer"
            let isMirrored = odd != nil && even != nil && look(odd) != look(even)
            if let index = isMirrored ? odd : odd ?? even { parts.append((name + "1", isTop, "default", lines(running[index][keyPath: part], page: index))) }
            if isMirrored || hasEven { parts.append((name + "2", isTop, "even", lines(running[(isMirrored ? even : odd ?? even)!][keyPath: part], page: (isMirrored ? even : odd ?? even)!))) }
            if isMirrored { hasEven = true }
        }
        // The first page of many papers has none.
        isFirstApart = pages.count > 1 && !parts.isEmpty && isBare(0)
        if hasEven, !parts.contains(where: { $0.isTop && $0.kind == "even" }), let own = parts.first(where: \.isTop) { parts.append(("header2", true, "even", own.content)) }
        return parts
    }()
    private var hasEven = false
    private var isFirstApart = false
    private func isBare(_ page: Int) -> Bool { running[page].top.isEmpty && running[page].bottom.isEmpty }

    private func lines(_ items: [StoryItem], page index: Int) -> String {
        let room = Room(left: margins[index].left, right: pages[index].size.width - margins[index].right), rules = items.filter { if case .rule = $0.content { true } else { false } }
        var rows: [[StoryText]] = []
        for text in items.compactMap(\.text).sorted(by: { ($0.firstBase, -$0.inkLeft) > ($1.firstBase, -$1.inkLeft) }) {
            if let last = rows.last, abs(last[0].firstBase - text.firstBase) < 3 { rows[rows.count - 1].append(text) } else { rows.append([text]) }
        }
        let number = (numbering.isEmpty ? nil : numbering[index]).map { "\($0 + index)" }, pictures = items.filter { if case .picture = $0.content { true } else { false } }
        var result = rows.enumerated().map { row, texts -> String in
            var border = ""
            if row == rows.count - 1, let rule = rules.first, case .rule(let width, let ink) = rule.content {
                let isBelow = rule.frame.minY < texts[0].firstBase
                border = "<w:pBdr><w:\(isBelow ? "bottom" : "top") w:val=\"\(rules.count > 1 ? "double" : "single")\" w:sz=\"\(max(4, Int(width * 8)))\" w:space=\"1\" w:color=\"\(Self.colour(ink) ?? "auto")\"/></w:pBdr>"
            }
            // Better the number that stands alone than one in a date.
            let isAlone = texts.contains { $0.string.trimmingCharacters(in: .whitespaces) == number }
            let texts = texts.map { text in
                var text = text
                text.isNumber = !isAlone || text.string.trimmingCharacters(in: .whitespaces) == number
                return text
            }
            return texts.count == 1 ? paragraph(texts[0], in: room, border: border, number: number) : line(texts, in: room, border: border, number: number, isRunning: true)
        }
        if result.isEmpty { result = ["<w:p/>"] }
        let anchors = pictures.map { anchor($0) }.joined()
        if !anchors.isEmpty { result[0] = result[0].replacingOccurrences(of: "</w:p>", with: "<w:r>\(anchors)</w:r></w:p>") }
        return result.joined()
    }

    // MARK: - Measures

    private func measure() {
        func usual(_ values: [Double], _ share: Double) -> Double? { values.isEmpty ? nil : values.sorted()[min(values.count - 1, Int(Double(values.count) * share))] }
        margins = pages.map { _ in Margins() }
        var left = Set(pages.indices)
        while let first = left.min() {
            let alike = left.filter { $0 == first || isAlike(pages[$0].size, pages[first].size) }, filled = alike.map { pages[$0] }.filter { !$0.items.isEmpty }
            left.subtract(alike)
            var own = Margins()
            own.left = usual(filled.map { Self.sides(of: $0.items)?.left ?? 72 }, 0.5) ?? 72
            own.right = usual(filled.map { page in page.size.width - (Self.sides(of: page.items)?.right ?? page.size.width - 72) }, 0.3) ?? 72
            own.top = usual(filled.map { page in page.size.height - page.items.map(\.frame.maxY).max()! }, 0.3) ?? 72
            // The page that goes down the furthest shows where text may go,
            // unless something else stands there.
            let ends = filled.map { page in (page.items + page.notes).map { Double($0.frame.minY) }.min()! }
            own.bottom = usual(ends, 0.2).map { max($0 - 20, ends.min()!) - 4 } ?? 72
            // At most what most of the page is.
            for side in [\Margins.left, \.right, \.top, \.bottom] { own[keyPath: side] = min(160, max(18, own[keyPath: side])) }
            for page in alike { margins[page] = own }
        }
        // How close lines are is only seen where there are some; what stands
        // between single ones is the space after a paragraph.
        var shares: [Double] = []
        func each(_ items: inout [StoryItem], _ work: (inout StoryText) -> Void) {
            for index in items.indices {
                switch items[index].content {
                case .text(var text):
                    work(&text)
                    items[index].content = .text(text)
                case .table(var table):
                    for cell in table.cells.indices { each(&table.cells[cell].items, work) }
                    items[index].content = .table(table)
                default: break
                }
            }
        }
        for index in pages.indices { each(&pages[index].items) { text in if text.lineCount > 1 { shares.append(text.leading / text.size) } } }
        let share = shares.isEmpty ? 1.2 : shares.sorted()[shares.count / 2]
        for index in pages.indices { each(&pages[index].items) { text in if text.lineCount == 1 { text.leading = min(text.leading, share * text.size) } } }
        for index in pages.indices { each(&pages[index].notes) { text in if text.lineCount == 1 { text.leading = min(text.leading, 1.2 * text.size) } } }
    }

    private func isAlike(_ one: CGSize, _ two: CGSize) -> Bool { abs(one.width - two.width) <= one.width * 0.03 && abs(one.height - two.height) <= one.height * 0.03 }

    /// Where most lines begin and end; a few may reach out further.
    private static func sides(of items: [StoryItem]) -> (left: Double, right: Double)? {
        let frames = items.filter { !$0.isFloating }.map(\.frame), texts = items.compactMap(\.text).filter { $0.lineCount > 1 && $0.alignment != .center && $0.alignment != .right }
        guard !frames.isEmpty else { return nil }
        func common(_ values: [Double], _ weights: [Int]) -> Double? {
            func weight(_ index: Int) -> Int { values.indices.reduce(0) { $0 + (abs(values[$1] - values[index]) < 2 ? weights[$1] : 0) } }
            return values.indices.max { weight($0) < weight($1) }.map { values[$0] }
        }
        let counts = texts.map(\.lineCount), least = frames.map { Double($0.minX) }.min()!, most = frames.map { Double($0.maxX) }.max()!
        // Only when these are most of the page, not a narrow part of it.
        guard let left = common(texts.map { min($0.left, $0.left + $0.indent) }, counts), let right = common(texts.map(\.right), counts), right - left > (most - least) * 0.7 else { return (least, most) }
        return (left, right)
    }

    /// Pages that are shifted as a whole are measured from their own side.
    private func room(of page: Int) -> Room {
        let margins = margins[page], width = pages[page].size.width - margins.left - margins.right
        if let (left, right) = Self.sides(of: pages[page].items), abs(right - left - width) < 8, abs(left - margins.left) < 40 { return Room(left: left, right: left + width) }
        return Room(left: margins.left, right: margins.left + width)
    }

    // MARK: - Footnotes

    private func findNotes() {
        for index in pages.indices where !pages[index].notes.isEmpty {
            var own: [Int] = []
            for text in pages[index].notes.compactMap(\.text) {
                guard let mark = Self.mark(of: text) else {
                    // Goes on from the page before.
                    if footnotes.isEmpty { pages[index].items += pages[index].notes.filter { $0.text!.firstBase == text.firstBase } } else { footnotes[footnotes.count - 1].paragraphs.append(text) }
                    continue
                }
                footnotes.append((mark.mark, [mark.rest], false))
                own.append(footnotes.count - 1)
            }
            for note in own {
                let mark = footnotes[note].mark
                func find(_ items: inout [StoryItem]) -> Bool {
                    let order = items.indices.sorted { items[$0].frame.maxY > items[$1].frame.maxY }
                    for place in order {
                        if case .table(var table) = items[place].content {
                            for cell in table.cells.indices where find(&table.cells[cell].items) {
                                items[place].content = .table(table)
                                return true
                            }
                        }
                        guard case .text(var text) = items[place].content, let run = text.runs.firstIndex(where: { $0.note == nil && $0.style.rise > 0 && $0.text.trimmingCharacters(in: CharacterSet(charactersIn: " ()[],;")) == mark }) else { continue }
                        text.runs[run].note = note + 1
                        if text.runs[run].text.last == " " { text.runs.insert(StoryRun(text: " ", style: text.runs[0].style), at: run + 1) }
                        items[place].content = .text(text)
                        return true
                    }
                    return false
                }
                if !find(&pages[index].items) {
                    // Nothing leads to it: text at the end of the page.
                    pages[index].items += pages[index].notes.filter { item in item.text.flatMap(Self.mark).map { $0.mark == mark } ?? false }
                    footnotes[note].mark = ""
                }
            }
        }
        // Counted by Word as long as they go up by one. Those of a form among
        // them keep the mark they have.
        var next: Int?
        for index in footnotes.indices where !footnotes[index].mark.isEmpty {
            let number = Int(footnotes[index].mark)
            footnotes[index].isOwn = number == nil || number! < 1 || next != nil && number != next
            if !footnotes[index].isOwn { next = number! + 1 }
        }
    }

    private static func mark(of text: StoryText) -> (mark: String, rest: StoryText)? {
        var rest = text
        let first = text.runs[0]
        if first.style.rise > 0 || first.style.size < text.size * 0.8, let found = first.text.trimmingCharacters(in: .whitespaces).wholeMatch(of: /[\(\[]?(\d{1,3}|\*{1,3})[\)\]]?/) {
            rest.runs.removeFirst()
            guard !rest.runs.isEmpty else { return nil }
            rest.runs[0].text = String(rest.runs[0].text.trimmingPrefix(/\s+/))
            return (String(found.1), rest)
        }
        guard let found = first.text.prefixMatch(of: /\s*[\(\[]?(\d{1,3})[\)\]]?\s+/) else { return nil }
        rest.runs[0].text = String(first.text[found.range.upperBound...])
        return (String(found.1), rest)
    }

    private func notesPart(_ space: String) -> String {
        var notes = "<w:footnote w:type=\"separator\" w:id=\"-1\"><w:p><w:pPr><w:spacing w:after=\"0\" w:line=\"240\" w:lineRule=\"auto\"/></w:pPr><w:r><w:separator/></w:r></w:p></w:footnote><w:footnote w:type=\"continuationSeparator\" w:id=\"0\"><w:p><w:pPr><w:spacing w:after=\"0\" w:line=\"240\" w:lineRule=\"auto\"/></w:pPr><w:r><w:continuationSeparator/></w:r></w:p></w:footnote>"
        let room = Room(left: margins[0].left, right: pages[0].size.width - margins[0].right)
        for (index, note) in footnotes.enumerated() where !note.mark.isEmpty {
            let mark = note.isOwn ? "<w:t>\(Self.escaped(note.mark))</w:t>" : "<w:footnoteRef/>"
            let paragraphs = note.paragraphs.enumerated().map { place, text in paragraph(text, in: room, lead: place == 0 ? "<w:r><w:rPr><w:rStyle w:val=\"FootnoteReference\"/><w:sz w:val=\"\(Int(text.size * 2))\"/></w:rPr>\(mark)</w:r><w:r><w:rPr><w:sz w:val=\"\(Int(text.size * 2))\"/></w:rPr><w:t xml:space=\"preserve\"> </w:t></w:r>" : "") }.joined()
            notes += "<w:footnote w:id=\"\(index + 1)\">\(paragraphs)</w:footnote>"
        }
        return "<w:footnotes \(space)>\(notes)</w:footnotes>"
    }

    // MARK: - The text

    private func body() -> String {
        var blocks: [(block: StoryBlock, page: Int, startsPage: Bool)] = []
        for index in pages.indices {
            var items = pages[index].items
            if pages[index].size.height > 0 { items.removeAll { $0.frame.isNull } }
            let room = room(of: index), arranged = StoryArranger(pageHeight: pages[index].size.height).blocks(of: items, left: room.left, right: room.right)
            for (place, block) in arranged.enumerated() {
                if place == 0, !restarts.contains(index), let last = blocks.last, last.page == index - 1, let joined = join(last.block, block) { blocks[blocks.count - 1].block = joined } else { blocks.append((block, index, place == 0 && index > 0)) }
            }
        }
        var result = "", columns = 1, cursor = 0.0, isAfterTable = false, before: Int?
        // Of the section that is being written.
        let parts = runningParts
        var number = firstNumber.flatMap { $0 == 1 ? nil : $0 }, isApart = isFirstApart
        func section(_ count: Int, of page: Int, isNewPage: Bool, isLast: Bool = false) -> String {
            let refs = result.contains("<w:sectPr") ? "" : parts.map { "<w:\($0.isTop ? "header" : "footer")Reference w:type=\"\($0.kind)\" r:id=\"rId_\($0.name)\"/>" }.joined()
            let notes = footnotes.first { !$0.mark.isEmpty && !$0.isOwn }.flatMap { Int($0.mark) }
            let size = pages[page].size, margins = margins[page], alike = pages.indices.filter { isAlike(pages[$0].size, size) }
            defer { (number, isApart) = (nil, false) }
            let top = alike.flatMap { page in running[page].top.map { pages[page].size.height - $0.frame.maxY } }.min().map { max(10, $0) } ?? 36, bottom = alike.flatMap { running[$0].bottom }.map(\.frame.minY).min().map { max(10, $0) } ?? 36
            return "<w:sectPr>\(refs)\(notes.map { $0 > 1 ? "<w:footnotePr><w:numStart w:val=\"\($0)\"/></w:footnotePr>" : "" } ?? "")<w:type w:val=\"\(isNewPage ? "nextPage" : "continuous")\"/><w:pgSz w:w=\"\(Self.twips(size.width))\" w:h=\"\(Self.twips(size.height))\"\(size.width > size.height ? " w:orient=\"landscape\"" : "")/>"
                + "<w:pgMar w:top=\"\(Self.twips(margins.top))\" w:right=\"\(Self.twips(margins.right))\" w:bottom=\"\(Self.twips(margins.bottom))\" w:left=\"\(Self.twips(margins.left))\" w:header=\"\(Self.twips(top))\" w:footer=\"\(Self.twips(bottom))\" w:gutter=\"0\"/>"
                + (number.map { "<w:pgNumType w:start=\"\($0)\"/>" } ?? "") + "<w:cols w:num=\"\(count)\" w:space=\"\(count > 1 ? 360 : 720)\"/>\(isApart ? "<w:titlePg/>" : "")</w:sectPr>"
        }
        func breakSection(_ count: Int, of page: Int, isNewPage: Bool) { result += "<w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"0\" w:line=\"20\" w:lineRule=\"exact\"/>\(section(count, of: page, isNewPage: isNewPage))</w:pPr></w:p>" }

        var sectionStartsPage = true
        for (index, entry) in blocks.enumerated() {
            let (block, page, startsPage) = entry, size = pages[page].size, margins = margins[page], room = room(of: page), top = size.height - margins.top
            var newPage = false
            if startsPage, let before {
                if restarts.contains(page) {
                    breakSection(columns, of: before, isNewPage: sectionStartsPage)
                    (sectionStartsPage, columns) = (true, 1)
                    (number, isApart) = (numbering[page].map { $0 + page }, isBare(page))
                } else if !isAlike(size, pages[before].size) {
                    breakSection(columns, of: before, isNewPage: sectionStartsPage)
                    (sectionStartsPage, columns, isApart) = (true, 1, !parts.isEmpty && isBare(page))
                } else {
                    // A page that ended early did so on purpose.
                    let used = pages[before].items.map(\.frame.minY).min() ?? 0
                    newPage = used > margins.bottom + pages[before].size.height * 0.1 && pages[before].notes.isEmpty || Self.isBeginning(block)
                }
                cursor = top
            } else if index == 0 { cursor = top }
            before = page
            if case .columns(let parts, let frame) = block {
                breakSection(1, of: page, isNewPage: sectionStartsPage)
                for (number, part) in parts.enumerated() {
                    var place = Double(frame.maxY)
                    let own = room.left + Double(number) * (room.right - room.left) / Double(parts.count)
                    let side = Room(left: part.map { Double($0.frame.minX) }.min() ?? own, right: part.map { Double($0.frame.maxX) }.max() ?? own)
                    if number > 0 { result += "<w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"0\" w:line=\"20\" w:lineRule=\"exact\"/></w:pPr><w:r><w:br w:type=\"column\"/></w:r></w:p>" }
                    result += write(part, in: side, &place)
                }
                breakSection(parts.count, of: page, isNewPage: false)
                (cursor, sectionStartsPage, isAfterTable) = (frame.minY, false, false)
                continue
            }
            // Programs do not agree on the height of a line. A full page gets a
            // little air, or its last line would stand on a page of its own.
            let lowest = (pages[page].items + pages[page].notes).map { Double($0.frame.minY) }.min() ?? 999
            let ease = lowest < margins.bottom + 40 ? 0.9 : 1.0
            let isTable = if case .table = block { true } else if case .beside = block { true } else { false }
            // Two tables without anything between would become one.
            if isTable, isAfterTable || newPage || cursor - block.frame.maxY > 3 {
                result += spacer(newPage ? 1 : max(1, min(cursor - block.frame.maxY, 200)), startsPage: newPage)
                newPage = false
            }
            result += write(block, in: room, gap: isTable ? 0 : max(0, min(cursor - block.frame.maxY, 300)) * ease, startsPage: newPage)
            (cursor, isAfterTable) = (Double(block.frame.minY), isTable)
        }
        if isAfterTable { result += spacer(1) }
        return result + section(columns, of: before ?? 0, isNewPage: sectionStartsPage, isLast: true)
    }

    /// A form or an annex has its own page.
    private static func isBeginning(_ block: StoryBlock) -> Bool {
        switch block {
        case .text(let text): text.lineCount < 4 && text.string.prefixMatch(of: /\s*(?i:phụ lục|mẫu|biểu|appendix|annex|schedule|exhibit)\b/) != nil
        // The head of an official letter: two names side by side.
        case .beside(let rows, _, _): rows[0].count == 2 && rows[0][1].contains { if case .text(let text) = $0 { text.string.hasPrefix("CỘNG HÒA") || text.string.hasPrefix("CỘNG HOÀ") } else { false } }
        default: false
        }
    }

    /// A paragraph or table that goes on at the top of the next page.
    private func join(_ above: StoryBlock, _ below: StoryBlock, isInCell: Bool = false) -> StoryBlock? {
        switch (above, below) {
        case (.text(var one), .text(let two)):
            let last = one.string.trimmingCharacters(in: .whitespaces).last ?? ".", next = two.string.first { !$0.isWhitespace }
            let isOpen = ![".", ":", ";", "!", "?", "”", "\""].contains(last)
            guard one.isFull, one.alignment == .justified || one.alignment == .left, two.alignment == .justified || two.alignment == .left, abs(one.size - two.size) < 0.6, two.indent < 3,
                  PageLayout.marker(in: two.string) == nil, isOpen || next?.isLowercase == true, one.lineCount > 1 || two.lineCount > 1 || isInCell && next?.isLowercase == true else { return nil }
            one.runs[one.runs.count - 1].text += one.string.last == " " || last == "-" ? "" : " "
            if one.runs.last!.style == two.runs[0].style, one.runs.last!.note == nil, two.runs[0].note == nil {
                one.runs[one.runs.count - 1].text += two.runs[0].text
                one.runs += two.runs.dropFirst()
            } else { one.runs += two.runs }
            one.lineCount += two.lineCount
            one.isFull = two.isFull
            one.floats += two.floats
            // What follows is measured from where it ends.
            let height = one.firstBase - one.lastBase
            (one.lastBase, one.firstBase) = (two.lastBase, two.lastBase + height)
            return .text(one)
        case (.table(var one), .table(let two)):
            guard one.columns.count == two.columns.count, zip(one.columns, two.columns).allSatisfy({ abs($0 - $1) < 4 }) else { return nil }
            func words(_ table: StoryTable, _ row: Int) -> [String] { table.cells.filter { $0.row == row }.map { $0.items.compactMap(\.text?.string).joined() } }
            let isRepeated = words(one, 0) == words(two, 0) && words(one, 0).contains { !$0.isEmpty } && two.rows.count > 2, skipped = isRepeated ? 1 : 0
            if isRepeated { one.headRows = 1 }
            var two = two
            let count = one.rows.count - 1, drop = one.rows.last! - two.rows[skipped]
            for index in two.cells.indices {
                two.cells[index].frame.origin.y += drop
                two.cells[index].items = two.cells[index].items.map { $0.moved(by: drop) }
            }
            // A row that was cut by the end of the page is one again.
            let isCut = goOn(&one, two, row: skipped), kept = skipped + (isCut ? 1 : 0)
            if isCut { one.rows.removeLast() }
            one.rows += two.rows.dropFirst(1 + skipped).map { $0 + drop }
            for var cell in two.cells where cell.row >= kept {
                cell.row += count - kept
                one.cells.append(cell)
            }
            return .table(one)
        default: return nil
        }
    }

    /// Puts what a row says into the last one of the table before, when it
    /// only ends sentences that were begun there.
    private func goOn(_ one: inout StoryTable, _ two: StoryTable, row: Int) -> Bool {
        let last = one.rows.count - 2, above = one.cells.indices.filter { one.cells[$0].row + one.cells[$0].rows - 1 == last }, below = two.cells.filter { $0.row == row }
        guard above.count == below.count, below.allSatisfy({ $0.rows == 1 }) else { return false }
        var pairs: [(cell: Int, items: [StoryItem])] = [], isOpen = false, hasEmpty = false
        for cell in below {
            guard let index = above.first(where: { one.cells[$0].column == cell.column && one.cells[$0].columns == cell.columns }) else { return false }
            guard !cell.items.isEmpty else {
                hasEmpty = hasEmpty || !one.cells[index].items.isEmpty
                continue
            }
            var items = one.cells[index].items, rest = cell.items
            guard let end = items.indices.min(by: { items[$0].frame.minY < items[$1].frame.minY }) else { return false }
            if let start = rest.indices.max(by: { rest[$0].frame.maxY < rest[$1].frame.maxY }), case .text(let first) = items[end].content, case .text(let second) = rest[start].content, case .text(var text)? = join(.text(first), .text(second), isInCell: true) {
                text.firstBase = first.firstBase
                items[end] = StoryItem(content: .text(text), frame: items[end].frame.union(rest[start].frame))
                rest.remove(at: start)
                isOpen = true
            }
            pairs.append((index, items + rest))
        }
        guard isOpen, hasEmpty else { return false }
        for index in above { one.cells[index].frame = one.cells[index].frame.union(below.first { $0.column == one.cells[index].column }!.frame) }
        for pair in pairs { one.cells[pair.cell].items = pair.items }
        return true
    }

    private func write(_ blocks: [StoryBlock], in room: Room, _ cursor: inout Double) -> String {
        var result = "", isAfterTable = false
        for block in blocks {
            let isTable = if case .table = block { true } else if case .beside = block { true } else { false }
            if isTable, isAfterTable || cursor - block.frame.maxY > 3 { result += spacer(max(1, min(cursor - block.frame.maxY, 200))) }
            result += write(block, in: room, gap: isTable ? 0 : max(0, min(cursor - block.frame.maxY, 300)))
            (cursor, isAfterTable) = (Double(block.frame.minY), isTable)
        }
        return isAfterTable ? result + spacer(1) : result
    }

    private func write(_ block: StoryBlock, in room: Room, gap: Double, startsPage: Bool = false) -> String {
        switch block {
        case .text(let text): return paragraph(text, in: room, gap: gap, startsPage: startsPage)
        case .line(let texts): return line(texts, in: room, gap: gap, startsPage: startsPage)
        case .table(let table): return self.table(table, in: room)
        case .beside(let rows, let edges, _):
            let widths = zip(edges, edges.dropFirst()).map { Self.twips($1 - $0) }
            var result = "<w:tbl><w:tblPr><w:tblW w:w=\"\(widths.reduce(0, +))\" w:type=\"dxa\"/><w:tblInd w:w=\"\(Self.twips(edges[0] - room.left))\" w:type=\"dxa\"/><w:tblLayout w:type=\"fixed\"/><w:tblCellMar><w:left w:w=\"0\" w:type=\"dxa\"/><w:right w:w=\"0\" w:type=\"dxa\"/></w:tblCellMar></w:tblPr><w:tblGrid>\(widths.map { "<w:gridCol w:w=\"\($0)\"/>" }.joined())</w:tblGrid>"
            var above: Double?
            for row in rows {
                let frames = row.joined().map(\.frame), start = above ?? frames.map { Double($0.maxY) }.max() ?? 0
                above = frames.map { Double($0.minY) }.min()
                result += "<w:tr>" + row.enumerated().map { part, blocks in
                    var cursor = start
                    let content = write(blocks, in: Room(left: edges[part], right: edges[part + 1]), &cursor)
                    return "<w:tc><w:tcPr><w:tcW w:w=\"\(widths[part])\" w:type=\"dxa\"/></w:tcPr>\(content.isEmpty ? "<w:p/>" : content)</w:tc>"
                }.joined() + "</w:tr>"
            }
            return result + "</w:tbl>"
        case .columns(let parts, _):
            var cursor = 0.0
            return parts.map { part in
                cursor = part.first.map { Double($0.frame.maxY) } ?? 0
                return write(part, in: room, &cursor)
            }.joined()
        case .picture(let name, let frame):
            let width = min(frame.width, room.right - room.left), offset = frame.midX - (room.left + room.right) / 2
            let side = abs(offset) < 8 ? "<w:jc w:val=\"center\"/>" : frame.minX - room.left < 6 ? "" : "<w:ind w:left=\"\(Self.twips(max(0, min(frame.minX, room.right - width) - room.left)))\"/>"
            let spacing = "<w:spacing w:before=\"\(Self.twips(gap))\" w:after=\"0\" w:line=\"240\" w:lineRule=\"auto\"/>"
            return "<w:p><w:pPr>\(startsPage ? "<w:pageBreakBefore/>" : "")\(spacing)\(side)</w:pPr><w:r>\(drawing(name, CGSize(width: width, height: frame.height * width / frame.width)))</w:r></w:p>"
        case .rule(let width, let ink, let frame):
            // An empty line with a border as long as the rule.
            return "<w:p><w:pPr>\(startsPage ? "<w:pageBreakBefore/>" : "")<w:pBdr><w:bottom w:val=\"single\" w:sz=\"\(max(4, Int(width * 8)))\" w:space=\"0\" w:color=\"\(Self.colour(ink) ?? "auto")\"/></w:pBdr><w:spacing w:before=\"\(Self.twips(max(0, gap - 2)))\" w:after=\"0\" w:line=\"40\" w:lineRule=\"exact\"/><w:ind w:left=\"\(Self.twips(max(0, frame.minX - room.left)))\" w:right=\"\(Self.twips(max(0, room.right - frame.maxX)))\"/><w:rPr><w:sz w:val=\"4\"/></w:rPr></w:pPr></w:p>"
        }
    }

    private func spacer(_ height: Double, startsPage: Bool = false) -> String { "<w:p><w:pPr>\(startsPage ? "<w:pageBreakBefore/>" : "")<w:spacing w:before=\"0\" w:after=\"0\" w:line=\"\(max(20, Self.twips(height)))\" w:lineRule=\"exact\"/><w:rPr><w:sz w:val=\"2\"/></w:rPr></w:pPr></w:p>" }

    // MARK: - Tables

    private func table(_ table: StoryTable, in room: Room) -> String {
        let widths = zip(table.columns, table.columns.dropFirst()).map { Self.twips($1 - $0) }
        // As far from the lines as the words that come closest.
        var margin = 5.4
        for cell in table.cells {
            for text in cell.items.compactMap({ $0.text }) where text.angle == 0 {
                let gap = text.inkLeft - cell.frame.minX, spare = (Double(cell.frame.width) - text.inkRight + text.inkLeft) / 2 - 1.5
                margin = min(margin, max(0.5, min(gap, spare)))
            }
        }
        var result = "<w:tbl><w:tblPr><w:tblW w:w=\"\(widths.reduce(0, +))\" w:type=\"dxa\"/><w:tblInd w:w=\"\(Self.twips(table.columns[0] - room.left))\" w:type=\"dxa\"/><w:tblLayout w:type=\"fixed\"/><w:tblCellMar><w:left w:w=\"\(Self.twips(margin))\" w:type=\"dxa\"/><w:right w:w=\"\(Self.twips(margin))\" w:type=\"dxa\"/></w:tblCellMar></w:tblPr><w:tblGrid>\(widths.map { "<w:gridCol w:w=\"\($0)\"/>" }.joined())</w:tblGrid>"
        for row in 0..<table.rows.count - 1 {
            let height = table.rows[row] - table.rows[row + 1]
            result += "<w:tr><w:trPr>\(row < table.headRows ? "<w:cantSplit/>" : "")<w:trHeight w:val=\"\(Self.twips(height))\" w:hRule=\"atLeast\"/>\(row < table.headRows ? "<w:tblHeader/>" : "")</w:trPr>"
            for cell in table.cells.filter({ $0.row <= row && $0.row + $0.rows > row }).sorted(by: { $0.column < $1.column }) {
                let width = widths[cell.column..<cell.column + cell.columns].reduce(0, +), texts = cell.items.compactMap(\.text)
                var facts = "<w:tcW w:w=\"\(width)\" w:type=\"dxa\"/>"
                if cell.columns > 1 { facts += "<w:gridSpan w:val=\"\(cell.columns)\"/>" }
                if cell.rows > 1 { facts += cell.row == row ? "<w:vMerge w:val=\"restart\"/>" : "<w:vMerge/>" }
                facts += "<w:tcBorders>" + [("top", 1), ("left", 0), ("bottom", 3), ("right", 2)].map { side, place in
                    cell.borders[place].map { "<w:\(side) w:val=\"single\" w:sz=\"\(max(4, min(48, Int($0 * 8))))\" w:space=\"0\" w:color=\"auto\"/>" } ?? "<w:\(side) w:val=\"nil\"/>"
                }.joined() + "</w:tcBorders>"
                if let shade = cell.shade.flatMap(Self.colour) { facts += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(shade)\"/>" }
                let angle = Int((texts.first?.angle ?? 0).rounded())
                if angle != 0 { facts += "<w:textDirection w:val=\"\(angle > 0 && angle < 180 ? "btLr" : "tbRl")\"/>" }
                var cursor = Double(cell.frame.maxY), content = ""
                if cell.row == row, !cell.items.isEmpty {
                    if angle != 0 {
                        facts += "<w:vAlign w:val=\"center\"/>"
                        content = texts.map { text in
                            var text = text
                            text.alignment = .center
                            let middle = (text.inkLeft + text.inkRight) / 2
                            return paragraph(text, in: Room(left: middle - 1, right: middle + 1))
                        }.joined()
                    } else {
                        let inner = Room(left: cell.frame.minX + margin, right: cell.frame.maxX - margin)
                        let items = cell.items.map { item in
                            guard case .text(var text) = item.content else { return item }
                            text.isInCell = true
                            return StoryItem(content: .text(text), frame: item.frame, isFloating: item.isFloating)
                        }
                        let blocks = StoryArranger(pageHeight: 10_000).blocks(of: items, left: inner.left, right: inner.right)
                        let above = cell.frame.maxY - blocks.map(\.frame.maxY).max()!, below = blocks.map(\.frame.minY).min()! - cell.frame.minY
                        if above > 2, abs(above - below) < max(4, cell.frame.height * 0.12) { facts += "<w:vAlign w:val=\"center\"/>" } else if above > 12, below < 4 { facts += "<w:vAlign w:val=\"bottom\"/>" }
                        cursor -= above
                        content = write(blocks, in: inner, &cursor)
                    }
                }
                if content.isEmpty { content = "<w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"0\" w:line=\"240\" w:lineRule=\"auto\"/><w:rPr><w:sz w:val=\"\(max(2, min(24, Int(height * 1.4))))\"/></w:rPr></w:pPr></w:p>" }
                result += "<w:tc><w:tcPr>\(facts)</w:tcPr>\(content)</w:tc>"
            }
            result += "</w:tr>"
        }
        return result + "</w:tbl>"
    }

    // MARK: - Paragraphs

    private func paragraph(_ text: StoryText, in room: Room, gap: Double = 0, startsPage: Bool = false, border: String = "", number: String? = nil, lead: String = "") -> String {
        var left = 0.0, right = 0.0, first = 0.0, side = ""
        switch text.alignment {
        case .left, .justified:
            left = text.left - room.left
            first = text.indent
            if text.lineCount > 1, room.right - text.right > (text.alignment == .justified ? 4 : 60) { right = room.right - text.right }
            // Two lines in a cell do not tell, and most cells are not.
            if text.alignment == .justified, text.lineCount > 2 || !text.isInCell { side = "both" }
        case .center:
            let offset = text.inkLeft + text.inkRight - room.left - room.right
            if abs(offset) > 5 { if offset > 0 { left = offset } else { right = -offset } }
            side = "center"
        case .right:
            right = room.right - text.inkRight
            side = "right"
        }
        // One line has to stay one, whatever program counts its letters.
        let lack = text.inkRight - text.inkLeft + 8 - (room.right - room.left - left - right - max(0, first))
        if text.lineCount == 1 || text.alignment == .center, lack > 0 {
            switch text.alignment {
            case .center: (left, right) = (left - lack / 2, right - lack / 2)
            case .right: left -= lack
            case .left, .justified: right -= lack
            }
        }
        if abs(left) < 1.5 { left = 0 }
        if abs(first) < 1.5 { first = 0 }
        if abs(right) < 3 { right = 0 }
        var text = text
        if text.angle == 0, !text.runs.contains(where: { $0.text.contains("\t") }) { text.stretch = stretch(of: text, width: room.right - room.left - left - right, first: first) }
        var indents = ""
        if left != 0 { indents += " w:left=\"\(Self.twips(left))\"" }
        if right != 0 { indents += " w:right=\"\(Self.twips(right))\"" }
        if first > 0 { indents += " w:firstLine=\"\(Self.twips(first))\"" } else if first < 0 { indents += " w:hanging=\"\(Self.twips(-first))\"" }
        // Lines as far apart as they were, for any size chosen later on.
        let share = text.leading / (natural(text.runs.max { $0.text.count < $1.text.count }!.style) * text.size), lines = abs(share - 1) < 0.04 ? 240 : Int((min(3, max(0.85, share)) * 240).rounded())
        var facts = startsPage ? "<w:pageBreakBefore/>" : ""
        facts += border
        // The first tab of a list goes to where its text begins.
        facts += "<w:spacing w:before=\"\(Self.twips(gap))\" w:after=\"0\" w:line=\"\(lines)\" w:lineRule=\"auto\"/>"
        if !indents.isEmpty { facts += "<w:ind\(indents)/>" }
        if !side.isEmpty { facts += "<w:jc w:val=\"\(side)\"/>" }
        return "<w:p><w:pPr>\(facts)</w:pPr>\(lead)\(text.floats.isEmpty ? "" : "<w:r>\(text.floats.map(anchor).joined())</w:r>")\(runs(text, number: number))</w:p>"
    }

    /// Words of one line at their places, by tabs.
    private func line(_ texts: [StoryText], in room: Room, gap: Double = 0, startsPage: Bool = false, border: String = "", number: String? = nil, isRunning: Bool = false) -> String {
        var stops = "", content = ""
        let sorted = texts.sorted { $0.inkLeft < $1.inkLeft }
        for (index, text) in sorted.enumerated() {
            if index > 0 || text.inkLeft - room.left > 3 {
                let middle = (text.inkLeft + text.inkRight) / 2
                let (kind, place) = abs(text.inkRight - room.right) < 4 ? ("right", room.right) : abs(middle - (room.left + room.right) / 2) < 5 ? ("center", middle) : ("left", text.inkLeft)
                if kind == "right", isRunning {
                    // At the margin of any page, upright or not.
                    content += "<w:r><w:ptab w:relativeTo=\"margin\" w:alignment=\"right\" w:leader=\"none\"/></w:r>" + runs(text, number: number)
                    continue
                }
                stops += "<w:tab w:val=\"\(kind)\" w:pos=\"\(Self.twips(max(1, place - room.left)))\"/>"
                content += "<w:r><w:tab/></w:r>"
            }
            content += (text.floats.isEmpty ? "" : "<w:r>\(text.floats.map(anchor).joined())</w:r>") + runs(text, number: number)
        }
        let share = sorted[0].leading / (natural(sorted[0].runs[0].style) * sorted[0].size)
        return "<w:p><w:pPr>\(startsPage ? "<w:pageBreakBefore/>" : "")\(border)\(stops.isEmpty ? "" : "<w:tabs>\(stops)</w:tabs>")<w:spacing w:before=\"\(Self.twips(gap))\" w:after=\"0\" w:line=\"\(abs(share - 1) < 0.04 ? 240 : Int(min(3, max(0.85, share)) * 240))\" w:lineRule=\"auto\"/></w:pPr>\(content)</w:p>"
    }

    /// Letters are often set a little closer than their font has them. A
    /// paragraph that would need one more line for that gets narrower ones.
    private func stretch(of text: StoryText, width: Double, first: Double) -> Int {
        // Width of each word, with its space, and where lines have to end.
        var words: [(width: Double, space: Double, ends: Bool)] = [(0, 0, false)]
        for run in text.runs {
            let isRaised = abs(run.style.rise) > text.size * 0.08 && run.style.size < text.size * 0.87, size = (run.style.size * 2).rounded() / 2 * (isRaised ? 0.65 * text.size / run.style.size : 1)
            for part in run.text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == " " || $0 == "\n" }) {
                words[words.count - 1].width += letters(part, run.style) * size
                guard part.endIndex < run.text.endIndex else { continue }
                (words[words.count - 1].space, words[words.count - 1].ends) = (letters(" ", run.style) * size, run.text[part.endIndex] == "\n")
                words.append((0, 0, false))
            }
        }
        func lines(_ width: Double) -> Int {
            var count = 1, place = first, space = 0.0, isEmpty = true
            for word in words {
                if place + space + word.width > width + 0.2, !isEmpty { (count, place, space) = (count + 1, 0, 0) }
                place += space + word.width
                (space, isEmpty) = (word.space, false)
                if word.ends { (count, place, space, isEmpty) = (count + 1, 0, 0, true) }
            }
            return count
        }
        guard width > 20, lines(width) > text.lineCount else { return 100 }
        return (90...99).reversed().first { lines(width * 100 / Double($0)) <= text.lineCount } ?? 100
    }

    /// The width of a word for a size of 1.
    private func letters(_ word: Substring, _ style: TextStyle) -> Double {
        guard !word.isEmpty else { return 0 }
        let key = "\(style.isBold)\(style.isItalic)\(style.font)|\(word)"
        if let known = widths[key] { return known }
        let look = "\(style.isBold)\(style.isItalic)\(style.font)", face = faces[look] ?? Typeface(name: style.font, isBold: style.isBold, isItalic: style.isItalic).name
        faces[look] = face
        widths[key] = Typesetter.width(of: String(word), face, 100) / 100
        return widths[key]!
    }

    private func runs(_ text: StoryText, number: String?) -> String {
        var result = ""
        for run in text.runs {
            if let note = run.note {
                let mark = footnotes[note - 1].isOwn ? "<w:footnoteReference w:customMarkFollows=\"1\" w:id=\"\(note)\"/><w:t>\(Self.escaped(footnotes[note - 1].mark))</w:t>" : "<w:footnoteReference w:id=\"\(note)\"/>"
                result += "<w:r><w:rPr><w:rStyle w:val=\"FootnoteReference\"/></w:rPr>\(mark)</w:r>"
                continue
            }
            let facts = facts(run, in: text)
            func write(_ words: String) -> String {
                guard !words.isEmpty else { return "" }
                let lines = words.split(separator: "\n", omittingEmptySubsequences: false).map { line in
                    line.split(separator: "\t", omittingEmptySubsequences: false).map { $0.isEmpty ? "" : "<w:t xml:space=\"preserve\">\(Self.escaped(String($0)))</w:t>" }.joined(separator: "<w:tab/>")
                }
                return "<w:r>\(facts)\(lines.joined(separator: "<w:br/>"))</w:r>"
            }
            var content = ""
            if let number, text.isNumber, let range = run.text.range(of: number, options: .backwards), text.runs.last(where: { $0.text.contains(number) }) == run {
                content = write(String(run.text[..<range.lowerBound])) + "<w:fldSimple w:instr=\" PAGE \"><w:r>\(facts)<w:t>\(number)</w:t></w:r></w:fldSimple>" + write(String(run.text[range.upperBound...]))
            } else { content = write(run.text) }
            result += run.link.map { "<w:hyperlink r:id=\"\(media.link($0))\">\(content)</w:hyperlink>" } ?? content
        }
        return result
    }

    private func facts(_ run: StoryRun, in text: StoryText) -> String {
        let style = run.style, isRaised = abs(style.rise) > text.size * 0.08 && style.size < text.size * 0.87, size = ((isRaised ? text.size : style.size) * 2).rounded() / 2
        var facts = ""
        if family(style) != family(usual) { facts += "<w:rFonts w:ascii=\"\(Self.escaped(family(style)))\" w:hAnsi=\"\(Self.escaped(family(style)))\" w:eastAsia=\"\(Self.escaped(family(style)))\" w:cs=\"\(Self.escaped(family(style)))\"/>" }
        if style.isBold { facts += "<w:b/><w:bCs/>" }
        if style.isItalic { facts += "<w:i/><w:iCs/>" }
        // White letters stand on something that is not here.
        if let colour = Self.colour(style.ink), colour != "000000", colour != "FFFFFF" { facts += "<w:color w:val=\"\(colour)\"/>" }
        if text.stretch != 100 { facts += "<w:w w:val=\"\(text.stretch)\"/>" }
        if !isRaised, abs(style.rise) > 1 { facts += "<w:position w:val=\"\(Int((style.rise * 2).rounded()))\"/>" }
        if size != usual.size { facts += "<w:sz w:val=\"\(max(2, Int(size * 2)))\"/><w:szCs w:val=\"\(max(2, Int(size * 2)))\"/>" }
        if style.isUnderlined { facts += "<w:u w:val=\"single\"/>" }
        if isRaised { facts += "<w:vertAlign w:val=\"\(style.rise > 0 ? "superscript" : "subscript")\"/>" }
        return facts.isEmpty ? "" : "<w:rPr>\(facts)</w:rPr>"
    }

    /// A name Word knows: that of the family, without what a file adds.
    private func family(_ style: TextStyle) -> String {
        if let known = families[style.font] { return known }
        let face = Typeface(name: style.font, isBold: false, isItalic: false), plain = Typeface.plain(style.font)
        let isMade = plain.count < 3 || plain.wholeMatch(of: /(?i)(cid)?(font|f|tt|t|g|fnt|ft)?[\d_+]+.*/) != nil
        families[style.font] = face.isSame || isMade ? face.family : plain
        return families[style.font]!
    }

    /// The height of a line for a size of 1.
    private func natural(_ style: TextStyle) -> Double {
        let family = Typeface(name: style.font, isBold: false, isItalic: false).family
        if let known = naturals[family] { return known }
        let font = CTFontCreateWithName(family as CFString, 100, nil), height = (CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)) / 100
        naturals[family] = height
        return height
    }

    // MARK: - Pictures

    private func drawing(_ name: String, _ size: CGSize) -> String { "<w:drawing><wp:inline distT=\"0\" distB=\"0\" distL=\"0\" distR=\"0\">\(picture(name, size, wrap: ""))</wp:inline></w:drawing>" }

    /// Where it was on the page, whatever the text does.
    private func anchor(_ item: StoryItem) -> String {
        guard case .picture(let name) = item.content else { return "" }
        let height = pages.first { $0.size.height >= item.frame.maxY - 1 }?.size.height ?? pages[0].size.height
        pictureCount += 1
        return "<w:drawing><wp:anchor distT=\"0\" distB=\"0\" distL=\"0\" distR=\"0\" simplePos=\"0\" relativeHeight=\"\(pictureCount)\" behindDoc=\"1\" locked=\"0\" layoutInCell=\"0\" allowOverlap=\"1\"><wp:simplePos x=\"0\" y=\"0\"/><wp:positionH relativeFrom=\"page\"><wp:posOffset>\(Int(item.frame.minX * 12700))</wp:posOffset></wp:positionH><wp:positionV relativeFrom=\"page\"><wp:posOffset>\(Int((height - item.frame.maxY) * 12700))</wp:posOffset></wp:positionV>\(picture(name, item.frame.size, wrap: "<wp:wrapNone/>"))</wp:anchor></w:drawing>"
    }

    private func picture(_ name: String, _ size: CGSize, wrap: String) -> String {
        pictureCount += 1
        let extent = "cx=\"\(max(1, Int(size.width * 12700)))\" cy=\"\(max(1, Int(size.height * 12700)))\""
        return "<wp:extent \(extent)/><wp:effectExtent l=\"0\" t=\"0\" r=\"0\" b=\"0\"/>\(wrap)<wp:docPr id=\"\(pictureCount)\" name=\"Picture \(pictureCount)\"/><wp:cNvGraphicFramePr/><a:graphic><a:graphicData uri=\"http://schemas.openxmlformats.org/drawingml/2006/picture\"><pic:pic><pic:nvPicPr><pic:cNvPr id=\"\(pictureCount)\" name=\"Picture \(pictureCount)\"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed=\"\(name)\"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext \(extent)/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic>"
    }

    // MARK: - The rest

    private var styles: String {
        let name = Self.escaped(family(usual)), size = Int(usual.size * 2)
        return "<w:styles xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii=\"\(name)\" w:hAnsi=\"\(name)\" w:eastAsia=\"\(name)\" w:cs=\"\(name)\"/><w:sz w:val=\"\(size)\"/><w:szCs w:val=\"\(size)\"/><w:lang w:val=\"\(language)\"/></w:rPr></w:rPrDefault><w:pPrDefault/></w:docDefaults><w:style w:type=\"paragraph\" w:default=\"1\" w:styleId=\"Normal\"><w:name w:val=\"Normal\"/><w:qFormat/></w:style><w:style w:type=\"character\" w:styleId=\"FootnoteReference\"><w:name w:val=\"footnote reference\"/><w:rPr><w:vertAlign w:val=\"superscript\"/></w:rPr></w:style><w:style w:type=\"table\" w:default=\"1\" w:styleId=\"TableNormal\"><w:name w:val=\"Normal Table\"/><w:uiPriority w:val=\"99\"/><w:semiHidden/><w:unhideWhenUsed/><w:tblPr><w:tblInd w:w=\"0\" w:type=\"dxa\"/><w:tblCellMar><w:top w:w=\"0\" w:type=\"dxa\"/><w:left w:w=\"108\" w:type=\"dxa\"/><w:bottom w:w=\"0\" w:type=\"dxa\"/><w:right w:w=\"108\" w:type=\"dxa\"/></w:tblCellMar></w:tblPr></w:style></w:styles>"
    }

    private var settings: String {
        "<w:settings xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:defaultTabStop w:val=\"720\"/>\(hasEven ? "<w:evenAndOddHeaders/>" : "")\(footnotes.isEmpty ? "" : "<w:footnotePr><w:footnote w:id=\"-1\"/><w:footnote w:id=\"0\"/></w:footnotePr>")<w:compat><w:compatSetting w:name=\"compatibilityMode\" w:uri=\"http://schemas.microsoft.com/office/word\" w:val=\"15\"/></w:compat></w:settings>"
    }

    private static func twips(_ points: Double) -> Int { Int((points * 20).rounded()) }

    private static func colour(_ ink: [Double]) -> String? {
        guard let colour = FieldPainter.color(ink)?.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil), let parts = colour.components, parts.count >= 3 else { return nil }
        let numbers = parts.prefix(3).map { Int((min(1, max(0, $0)) * 255).rounded()) }
        return numbers.max()! < 45 ? "000000" : numbers.map { String(format: "%02X", $0) }.joined()
    }

    static func escaped(_ text: String) -> String {
        var result = ""
        for sign in text.unicodeScalars {
            switch sign {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            // Not allowed in XML at all.
            case _ where sign.value < 32 && sign != "\t" && sign != "\n" || sign.value == 0xFFFE || sign.value == 0xFFFF: break
            default: result.unicodeScalars.append(sign)
            }
        }
        return result
    }
}

extension StoryItem {
    func moved(by height: Double) -> StoryItem {
        var item = self
        item.frame.origin.y += height
        switch content {
        case .text(var text):
            text.firstBase += height
            text.lastBase += height
            item.content = .text(text)
        case .table(var table):
            table.rows = table.rows.map { $0 + height }
            for index in table.cells.indices {
                table.cells[index].frame.origin.y += height
                table.cells[index].items = table.cells[index].items.map { $0.moved(by: height) }
            }
            item.content = .table(table)
        default: break
        }
        return item
    }
}
