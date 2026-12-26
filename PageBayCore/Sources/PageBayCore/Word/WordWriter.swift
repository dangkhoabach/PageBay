import CoreGraphics
import CoreText
import Foundation

extension Workspace {
    /// Makes a Word file of the pages. Pages without words have to be
    /// recognised first. Returns false when there is nothing to write.
    func writeWord(of file: OpenedPDF, to output: URL, progress: (Int, Int) -> Void) throws -> Bool {
        let zip = try ZipWriter(output), media = WordMedia(zip)
        guard let stories = try stories(of: file, media: media.add, progress: progress) else { return false }
        let title = CGPDFDocument(file.url as CFURL)?.info?.string("Title")
        try WordWriter(stories, media: media).write(to: zip, title: title ?? "")
        try zip.close()
        return true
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
private final class WordWriter: StoryBook {
    private let media: WordMedia
    private var pictureCount = 0
    /// Of the page that is being written.
    private var sheetHeight = 0.0
    private var naturals: [String: Double] = [:]
    private var families: [String: String] = [:]
    private var faces: [String: String] = [:]
    private var widths: [String: Double] = [:]

    init(_ stories: [PageStory], media: WordMedia) {
        self.media = media
        super.init(stories)
    }

    func write(to zip: ZipWriter, title: String) throws {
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

    private lazy var runningParts: [(name: String, isTop: Bool, kind: String, content: String)] = {
        var parts: [(name: String, isTop: Bool, kind: String, content: String)] = []
        for isTop in [true, false] {
            let part = isTop ? \Running.top : \Running.bottom, used = running.indices.filter { !running[$0][keyPath: part].isEmpty }
            guard !used.isEmpty else { continue }
            func best(isOdd: Bool) -> Int? { used.filter { ($0 + (numbering[$0] ?? 1)) % 2 == (isOdd ? 1 : 0) && ($0 > 0 || used.count == 1) }.max { (running[$0][keyPath: part].count, -$0) < (running[$1][keyPath: part].count, -$1) } }
            func look(_ index: Int?) -> [String] { index.map { running[$0][keyPath: part].map { "\($0.text?.string.replacing(/\d+/, with: "#") ?? "") \(Int($0.frame.midX / 15))" }.sorted() } ?? [] }
            let odd = best(isOdd: true), even = best(isOdd: false), name = isTop ? "header" : "footer"
            let isMirrored = odd != nil && even != nil && look(odd) != look(even)
            if let index = isMirrored ? odd : odd ?? even { parts.append((name + "1", isTop, "default", lines(running[index][keyPath: part], page: index, isTop: isTop))) }
            if isMirrored || hasEven { parts.append((name + "2", isTop, "even", lines(running[(isMirrored ? even : odd ?? even)!][keyPath: part], page: (isMirrored ? even : odd ?? even)!, isTop: isTop))) }
            if isMirrored { hasEven = true }
        }
        // The first page of many papers has none.
        isFirstApart = pages.count > 1 && !parts.isEmpty && isBare(0)
        if hasEven, !parts.contains(where: { $0.isTop && $0.kind == "even" }), let own = parts.first(where: \.isTop) { parts.append(("header2", true, "even", own.content)) }
        // The empty one of a first page is not to take the room of a line.
        for isTop in [true, false] where parts.contains(where: { $0.isTop == isTop }) { parts.append((isTop ? "header3" : "footer3", isTop, "first", spacer(1))) }
        return parts
    }()
    private var hasEven = false
    private var isFirstApart = false

    /// How far from the edge of the paper the header begins, on all pages of a
    /// size.
    private func headerTop(of page: Int) -> Double {
        let tops = pages.indices.filter { isAlike(pages[$0].size, pages[page].size) }.compactMap { page in running[page].top.map { pages[page].size.height - $0.box.maxY }.min() }.sorted()
        return tops.isEmpty ? 36 : max(10, tops[tops.count / 2])
    }

    private func lines(_ items: [StoryItem], page index: Int, isTop: Bool) -> String {
        let room = Room(left: margins[index].left, right: pages[index].size.width - margins[index].right), rules = items.filter { if case .rule = $0.content { true } else { false } }
        var rows: [[StoryText]] = []
        for text in items.compactMap(\.text).sorted(by: { ($0.firstBase, -$0.inkLeft) > ($1.firstBase, -$1.inkLeft) }) {
            if let last = rows.last, abs(last[0].firstBase - text.firstBase) < 3 { rows[rows.count - 1].append(text) } else { rows.append([text]) }
        }
        let number = (numbering.isEmpty ? nil : numbering[index]).map { "\($0 + index)" }, pictures = items.filter { if case .picture = $0.content { true } else { false } }
        var result = rows.enumerated().map { row, texts -> String in
            var border = "", gap = 0.0
            if row > 0 { gap = max(0, rows[row - 1].map(\.frame.minY).min()! - texts.map(\.frame.maxY).max()!) }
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
            return texts.count == 1 ? paragraph(texts[0], in: room, gap: gap, border: border, number: number) : line(texts, in: room, gap: gap, border: border, number: number, isRunning: true)
        }
        // Down to where the text begins, when the first page begins higher.
        if isTop, let last = rows.last, pages.indices.contains(where: { isAlike(pages[$0].size, pages[index].size) && margins[$0].top < margins[index].top }) {
            result.append(spacer(margins[index].top - headerTop(of: index) - rows[0].map(\.frame.maxY).max()! + last.map(\.frame.minY).min()!))
        }
        if result.isEmpty { result = ["<w:p/>"] }
        sheetHeight = pages[index].size.height
        result[0] = result[0].replacingOccurrences(of: "</w:p>", with: anchors(pictures) + "</w:p>")
        return result.joined()
    }

    // MARK: - Footnotes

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

    /// What has to fit on a page for a block to begin there.
    private static func least(of block: StoryBlock) -> Double {
        switch block {
        case .text(let text): Double(text.lineCount < 4 ? text.lineCount : 2) * text.leading
        case .table(let table): table.rows[0] - table.rows[1]
        default: Double(block.frame.height)
        }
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

    private func body() -> String {
        let blocks = blocks()
        var result = "", columns = 1, cursor = 0.0, isAfterTable = false, before: Int?, usualGap = 0.0, isFilled = false
        // Of the section that is being written.
        let parts = runningParts
        var number = firstNumber.flatMap { $0 == 1 ? nil : $0 }, isApart = isFirstApart
        func section(_ count: Int, of page: Int, isNewPage: Bool, isLast: Bool = false) -> String {
            let refs = result.contains("<w:sectPr") ? "" : parts.map { "<w:\($0.isTop ? "header" : "footer")Reference w:type=\"\($0.kind)\" r:id=\"rId_\($0.name)\"/>" }.joined()
            let notes = footnotes.first { !$0.mark.isEmpty && !$0.isOwn }.flatMap { Int($0.mark) }
            let size = pages[page].size, margins = margins[page], alike = pages.indices.filter { isAlike(pages[$0].size, size) }
            defer { (number, isApart) = (nil, false) }
            let top = headerTop(of: page), bottom = alike.flatMap { running[$0].bottom }.map(\.box.minY).min().map { max(10, $0) } ?? 36
            return "<w:sectPr>\(refs)\(notes.map { $0 > 1 ? "<w:footnotePr><w:numStart w:val=\"\($0)\"/></w:footnotePr>" : "" } ?? "")<w:type w:val=\"\(isNewPage ? "nextPage" : "continuous")\"/><w:pgSz w:w=\"\(Self.twips(size.width))\" w:h=\"\(Self.twips(size.height))\"\(size.width > size.height ? " w:orient=\"landscape\"" : "")/>"
                + "<w:pgMar w:top=\"\(Self.twips(alike.map { self.margins[$0].top }.min()!))\" w:right=\"\(Self.twips(margins.right))\" w:bottom=\"\(Self.twips(margins.bottom))\" w:left=\"\(Self.twips(margins.left))\" w:header=\"\(Self.twips(top))\" w:footer=\"\(Self.twips(bottom))\" w:gutter=\"0\"/>"
                + (number.map { "<w:pgNumType w:start=\"\($0)\"/>" } ?? "") + "<w:cols w:num=\"\(count)\" w:space=\"\(count > 1 ? 360 : 720)\"/>\(isApart ? "<w:titlePg/>" : "")</w:sectPr>"
        }
        func breakSection(_ count: Int, of page: Int, isNewPage: Bool) { result += "<w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"0\" w:line=\"20\" w:lineRule=\"exact\"/>\(section(count, of: page, isNewPage: isNewPage))</w:pPr></w:p>" }

        var sectionStartsPage = true
        for (index, entry) in blocks.enumerated() {
            var block = entry.block, floats = entry.floats
            let page = entry.page, startsPage = entry.startsPage, start = entry.top, end = entry.end, size = pages[page].size, margins = margins[page], room = room(of: page), top = size.height - margins.top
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
                    // Where it would have found room, someone wanted it here.
                    let spare = size.height - self.margins[before].top - self.margins[before].bottom - (pages[before].items.isEmpty ? 0 : Self.length(of: pages[before]))
                    newPage = isFilled || spare > Self.least(of: block) + usualGap - usual.size * 0.4 || Self.isBeginning(block)
                }
                (cursor, isFilled) = (top, false)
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
            sheetHeight = size.height
            // A page that is a picture stays one.
            if case .picture(let name, let frame) = block, name.isEmpty || frame.area > size.width * size.height * 0.5 {
                if !name.isEmpty { floats.append(StoryItem(content: .picture(name: name), frame: frame)) }
                result += spacer(1, startsPage: startsPage && !result.hasSuffix("</w:sectPr></w:pPr></w:p>"), floats: floats)
                (isAfterTable, isFilled) = (false, !name.isEmpty)
                continue
            }
            if case .text(var text) = block {
                text.floats = floats
                block = .text(text)
            } else if !floats.isEmpty {
                result += spacer(1, startsPage: newPage, floats: floats)
                (isAfterTable, newPage) = (false, false)
            }
            let isTable = if case .table = block { true } else if case .beside = block { true } else { false }
            // Two tables without anything between would become one.
            if isTable, isAfterTable || newPage || cursor - start > 3 {
                result += spacer(newPage ? 1 : max(1, min(cursor - start, 200)), startsPage: newPage)
                newPage = false
            }
            var gap = isTable ? 0 : min(cursor - start, 300)
            // At the top of a page one does not see how far apart they are.
            if case .text = block { if startsPage, !newPage, sectionStartsPage || !result.hasSuffix("</w:sectPr></w:pPr></w:p>") { gap = usualGap } else if (0..<20).contains(gap) { usualGap = gap } }
            result += write(block, in: room, gap: gap, startsPage: newPage)
            (cursor, isAfterTable) = (end, isTable)
        }
        if isAfterTable { result += spacer(1) }
        return result + section(columns, of: before ?? 0, isNewPage: sectionStartsPage, isLast: true)
    }

    private func write(_ blocks: [StoryBlock], in room: Room, _ cursor: inout Double) -> String {
        var result = "", isAfterTable = false
        for block in blocks {
            let isTable = if case .table = block { true } else if case .beside = block { true } else { false }
            if isTable, isAfterTable || cursor - block.frame.maxY > 3 { result += spacer(max(1, min(cursor - block.frame.maxY, 200))) }
            result += write(block, in: room, gap: isTable ? 0 : min(cursor - block.frame.maxY, 300))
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
            let spacing = "<w:spacing w:before=\"\(Self.twips(max(0, gap)))\" w:after=\"0\" w:line=\"240\" w:lineRule=\"auto\"/>"
            return "<w:p><w:pPr>\(startsPage ? "<w:pageBreakBefore/>" : "")\(spacing)\(side)</w:pPr><w:r>\(drawing(name, CGSize(width: width, height: frame.height * width / frame.width)))</w:r></w:p>"
        case .rule(let width, let ink, let frame):
            // An empty line with a border as long as the rule.
            return "<w:p><w:pPr>\(startsPage ? "<w:pageBreakBefore/>" : "")<w:pBdr><w:bottom w:val=\"single\" w:sz=\"\(max(4, Int(width * 8)))\" w:space=\"0\" w:color=\"\(Self.colour(ink) ?? "auto")\"/></w:pBdr><w:spacing w:before=\"\(Self.twips(max(0, gap - 2)))\" w:after=\"0\" w:line=\"40\" w:lineRule=\"exact\"/><w:ind w:left=\"\(Self.twips(max(0, frame.minX - room.left)))\" w:right=\"\(Self.twips(max(0, room.right - frame.maxX)))\"/><w:rPr><w:sz w:val=\"4\"/></w:rPr></w:pPr></w:p>"
        }
    }

    /// An empty line; pictures may hang on it.
    private func spacer(_ height: Double, startsPage: Bool = false, floats: [StoryItem] = []) -> String { "<w:p><w:pPr>\(startsPage ? "<w:pageBreakBefore/>" : "")<w:spacing w:before=\"0\" w:after=\"0\" w:line=\"\(max(20, Self.twips(height)))\" w:lineRule=\"exact\"/><w:rPr><w:sz w:val=\"2\"/></w:rPr></w:pPr>\(anchors(floats))</w:p>" }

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
            // Programs do not agree on whether the line is part of the row.
            let height = table.rows[row] - table.rows[row + 1], line = table.cells.filter { $0.row == row }.compactMap { $0.borders[1] }.max() ?? 0
            result += "<w:tr><w:trPr>\(row < table.headRows ? "<w:cantSplit/>" : "")<w:trHeight w:val=\"\(Self.twips(max(1, height - line / 2)))\" w:hRule=\"atLeast\"/>\(row < table.headRows ? "<w:tblHeader/>" : "")</w:trPr>"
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
                        let place = above > 2 && abs(above - below) < max(4, cell.frame.height * 0.12) ? "center" : above > 12 && below < 4 ? "bottom" : nil
                        if let place {
                            facts += "<w:vAlign w:val=\"\(place)\"/>"
                            cursor -= above
                        }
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
        var text = text, left = 0.0, right = 0.0, first = 0.0, side = "", gap = gap
        // Closer to what is above than lines usually are.
        if gap < 0 {
            if text.lineCount == 1 { text.leading = max(text.size * 0.7, text.leading + gap) }
            gap = 0
        }
        switch text.alignment {
        case .left, .justified:
            left = text.left - room.left
            first = text.indent
            if text.lineCount > 1, text.alignment == .justified || room.right - text.right > 60 { right = room.right - text.right }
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
        if text.angle == 0, let fit = fit(text, width: room.right - room.left - left - right, first: first, isEven: side == "both") {
            let more = fit.width - (room.right - room.left - left - right)
            text.spacing = fit.spacing
            switch text.alignment {
            case .center: (left, right) = (left - more / 2, right - more / 2)
            case .right: left -= more
            case .left, .justified: right -= more
            }
        }
        if abs(left) < 1.5 { left = 0 }
        if abs(first) < 1.5 { first = 0 }
        if abs(right) < 0.3 { right = 0 }
        var indents = ""
        if left != 0 { indents += " w:left=\"\(Self.twips(left))\"" }
        if right != 0 { indents += " w:right=\"\(Self.twips(right))\"" }
        if first > 0 { indents += " w:firstLine=\"\(Self.twips(first))\"" } else if first < 0 { indents += " w:hanging=\"\(Self.twips(-first))\"" }
        var facts = startsPage ? "<w:pageBreakBefore/>" : ""
        facts += border
        // The first tab of a list goes to where its text begins.
        facts += "<w:spacing w:before=\"\(Self.twips(gap))\" w:after=\"0\" \(pitch(text))/>"
        if !indents.isEmpty { facts += "<w:ind\(indents)/>" }
        if !side.isEmpty { facts += "<w:jc w:val=\"\(side)\"/>" }
        return "<w:p><w:pPr>\(facts)</w:pPr>\(lead)\(anchors(text.floats, of: text, in: room))\(runs(text, number: number))</w:p>"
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
            content += anchors(text.floats, of: text, in: room) + runs(text, number: number)
        }
        return "<w:p><w:pPr>\(startsPage ? "<w:pageBreakBefore/>" : "")\(border)\(stops.isEmpty ? "" : "<w:tabs>\(stops)</w:tabs>")<w:spacing w:before=\"\(Self.twips(max(0, gap)))\" w:after=\"0\" \(pitch(sorted[0]))/></w:pPr>\(content)</w:p>"
    }

    /// The width of a paragraph, and the room after its letters, with which its
    /// lines break where they did. Programs count letters a little
    /// differently, so no line may fit by a hair. nil when nothing tells.
    private func fit(_ text: StoryText, width: Double, first: Double, isEven: Bool) -> (width: Double, spacing: Double)? {
        guard !text.lengths.isEmpty, width > 5 else { return nil }
        // Each line as it is, and with the first word of the next one. Spaces
        // of even lines may be made narrower to take one more word in.
        struct Line { var width = 0.0, count = 0, spaces = 0.0, next: (width: Double, count: Int)? }
        var lines = [Line(width: first)], line = 0, seen = 0, space = (width: 0.0, count: 0), isParted = false
        let total = text.string.unicodeScalars.count { !$0.properties.isWhitespace }
        // A mark that was taken out stood in the first line.
        var ends = text.lengths
        ends[0] += total - ends.reduce(0, +)
        for index in ends.indices.dropFirst() { ends[index] += ends[index - 1] }
        func add(_ part: Substring, _ run: StoryRun, _ size: Double) {
            guard !part.isEmpty else { return }
            let own = letters(part, run.style) * size, count = part.unicodeScalars.count
            if line + 1 < ends.count, seen >= ends[line] {
                if !isParted { lines[line].next = (space.width + own, space.count + count) }
                while line + 1 < ends.count, seen >= ends[line] {
                    line += 1
                    lines.append(Line())
                }
                space = (0, 0)
            }
            lines[line].width += space.width + own
            lines[line].spaces += space.width
            lines[line].count += space.count + count
            seen += count
            (space, isParted) = ((0, 0), false)
        }
        for run in text.runs {
            let isRaised = abs(run.style.rise) > text.size * 0.08 && run.style.size < text.size * 0.87, size = (run.style.size * 2).rounded() / 2 * (isRaised ? 0.65 * text.size / run.style.size : 1)
            var start = run.text.startIndex
            for index in run.text.indices {
                let sign = run.text[index]
                guard sign == " " || sign == "\n" || sign == "\t" || sign == "-" else { continue }
                add(run.text[start..<(sign == "-" ? run.text.index(after: index) : index)], run, size)
                start = run.text.index(after: index)
                switch sign {
                case " ": space = (space.width + letters(" ", run.style) * size, space.count + 1)
                case "\n": isParted = true
                // Goes to where the text begins.
                case "\t": (lines[line].width, lines[line].count, space) = (0, 0, (0, 0))
                default: break
                }
            }
            add(run.text[start...], run, size)
        }
        // Lines that end where someone wanted them to must not need two.
        guard lines.contains(where: { $0.next != nil }) else {
            let line = lines.max { $0.width < $1.width }!, need = line.width * 1.005 + 2, ink = text.inkRight - text.inkLeft + max(0, first)
            guard need > width else { return nil }
            let step = max(-(text.size * 0.8).rounded(), ((max(width, ink) - need) / Double(max(1, line.count)) * 20).rounded(.down)), spacing = min(0, step / 20)
            return (max(width, need + Double(line.count) * spacing), spacing)
        }
        var best: (cost: Double, width: Double, spacing: Double)?
        let most = Int((text.size * 1.4).rounded())
        for step in -most...most {
            let spacing = Double(step) / 20, wide = lines.map { $0.width + Double($0.count) * spacing }
            let narrow = zip(lines, wide).map { $1 - (isEven ? $0.spaces * 0.14 : 0) }, after = zip(lines, wide).compactMap { line, width in line.next.map { width - (isEven ? line.spaces * 0.22 : 0) + $0.width + Double($0.count) * spacing } }
            let least = narrow.max()!, limit = after.min() ?? .infinity
            for place in [width, least + 0.3, wide.max()! + 0.3, wide.max()! + 1, limit - 0.3, limit - 1, (least + limit) / 2] where place.isFinite && place > 10 {
                let wrong = after.count { $0 <= place } + narrow.count { $0 > place }, near = min(place - least, limit - place), air = isEven ? 1.0 : 3.0
                let cost = Double(wrong) * 100 + Double(wide.count { $0 > place }) * 2 + abs(Double(step)) * 3 + abs(place - width) * (isEven ? 6 : 0.3) + max(0, air - near) * 6
                if cost < best?.cost ?? .infinity { best = (cost, place, spacing) }
            }
        }
        return best.map { ($0.width, $0.spacing) }
    }

    /// The width of a word for a size of 1. Word does not move letters closer
    /// to each other unless it is told to.
    private func letters(_ word: Substring, _ style: TextStyle) -> Double {
        guard !word.isEmpty else { return 0 }
        let key = "\(style.isBold)\(style.isItalic)\(style.font)|\(word)"
        if let known = widths[key] { return known }
        let look = "\(style.isBold)\(style.isItalic)\(style.font)", face = faces[look] ?? Typeface(name: style.font, isBold: style.isBold, isItalic: style.isItalic).name
        faces[look] = face
        let signs = Array(String(word).precomposedStringWithCanonicalMapping.utf16), font = CTFontCreateWithName(face as CFString, 100, nil)
        var glyphs = [CGGlyph](repeating: 0, count: signs.count)
        widths[key] = CTFontGetGlyphsForCharacters(font, signs, &glyphs, signs.count) ? CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, nil, signs.count) / 100 : Typesetter.width(of: String(word), face, 100) / 100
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
        if run.isStruck { facts += "<w:strike/>" }
        // White letters stand on something that is not here.
        if let colour = Self.colour(style.ink), colour != "000000", colour != "FFFFFF" { facts += "<w:color w:val=\"\(colour)\"/>" }
        if text.spacing != 0 { facts += "<w:spacing w:val=\"\(Self.twips(text.spacing))\"/>" }
        if !isRaised, abs(style.rise) > 1 { facts += "<w:position w:val=\"\(Int((style.rise * 2).rounded()))\"/>" }
        if size != usual.size { facts += "<w:sz w:val=\"\(max(2, Int(size * 2)))\"/><w:szCs w:val=\"\(max(2, Int(size * 2)))\"/>" }
        if style.isUnderlined { facts += "<w:u w:val=\"single\"/>" }
        if let shade = Self.colour(run.shade) { facts += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(shade)\"/>" }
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

    /// Lines exactly as far apart as they were. Larger letters chosen later on
    /// still find room, unless the lines were closer than their font has them.
    private func pitch(_ text: StoryText) -> String {
        let share = text.leading / (natural(text.runs.max { $0.text.count < $1.text.count }!.style) * text.size)
        return abs(share - 1) < 0.005 ? "w:line=\"240\" w:lineRule=\"auto\"" : "w:line=\"\(Self.twips(min(text.leading, text.size * 4)))\" w:lineRule=\"\(share > 1 ? "atLeast" : "exact")\""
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

    /// Where they were on the page, whatever the text does; in a cell, as far
    /// from its text as they were.
    private func anchors(_ items: [StoryItem], of text: StoryText? = nil, in room: Room? = nil) -> String {
        guard !items.isEmpty else { return "" }
        let cell = text.flatMap { text in text.isInCell ? room.map { ($0.left, Double(text.frame.maxY)) } : nil }
        return "<w:r>" + items.map { item in
            guard case .picture(let name) = item.content else { return "" }
            pictureCount += 1
            let left = Double(item.frame.minX) - (cell?.0 ?? 0), down = (cell?.1 ?? sheetHeight) - Double(item.frame.maxY)
            return "<w:drawing><wp:anchor distT=\"0\" distB=\"0\" distL=\"0\" distR=\"0\" simplePos=\"0\" relativeHeight=\"\(pictureCount)\" behindDoc=\"\(item.isOver ? 0 : 1)\" locked=\"0\" layoutInCell=\"\(cell == nil ? 0 : 1)\" allowOverlap=\"1\"><wp:simplePos x=\"0\" y=\"0\"/><wp:positionH relativeFrom=\"\(cell == nil ? "page" : "column")\"><wp:posOffset>\(Int(left * 12700))</wp:posOffset></wp:positionH><wp:positionV relativeFrom=\"\(cell == nil ? "page" : "paragraph")\"><wp:posOffset>\(Int(down * 12700))</wp:posOffset></wp:positionV>\(picture(name, item.frame.size, wrap: "<wp:wrapNone/>"))</wp:anchor></w:drawing>"
        }.joined() + "</w:r>"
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
}
