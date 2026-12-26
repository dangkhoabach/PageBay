import CoreGraphics
import CoreText
import Foundation

extension Workspace {
    /// Makes an Excel file of the tables of the pages, each on its own sheet,
    /// however many pages it goes over. Without any, all lines stand on one
    /// sheet, by their columns. Returns false when there is nothing to write.
    func writeExcel(of file: OpenedPDF, to output: URL, progress: (Int, Int) -> Void) throws -> Bool {
        guard let stories = try stories(of: file, media: nil, progress: progress) else { return false }
        let zip = try ZipWriter(output)
        try ExcelWriter(stories).write(to: zip, title: CGPDFDocument(file.url as CFURL)?.info?.string("Title") ?? "")
        try zip.close()
        return true
    }
}

/// Writes the parts of an Excel file.
private final class ExcelWriter: StoryBook {
    private struct Cell {
        var row: Int
        var column: Int
        var rows = 1
        var columns = 1
        var text: String
        var look = Look()
        /// Of the row on the page, where nothing else tells the program.
        var height = 0.0
    }

    /// How a cell looks. Those that are alike share one.
    private struct Look: Hashable {
        var isBold = false, isItalic = false
        var ink = "", shade = ""
        /// Left, top, right and bottom, as in the table of a page.
        var borders: [Int] = [0, 0, 0, 0]
        var side = "", place = "", format = ""
        var isWrapped = true
    }

    private struct Sheet {
        var name: String
        var widths: [Double]
        var cells: [Cell]
        var headRows = 0
    }

    /// Words at a place in a line.
    private struct Part { var left: Double, right: Double, texts: [StoryText] }

    private var looks: [Look: Int] = [Look(): 0]

    func write(to zip: ZipWriter, title: String) throws {
        let sheets = sheets(), head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main", office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships", package = "http://schemas.openxmlformats.org/package/2006", kind = "application/vnd.openxmlformats-officedocument.spreadsheetml"
        let numbers = SheetNumbers(sheets.flatMap { $0.cells.filter { $0.column > 0 || $0.text.count > 6 }.map(\.text) }, isVietnamese: language == "vi-VN")
        for (index, sheet) in sheets.enumerated() { try zip.add("xl/worksheets/sheet\(index + 1).xml", Data((head + "<worksheet xmlns=\"\(main)\">" + content(of: sheet, numbers) + "</worksheet>").utf8)) }
        try zip.add("xl/styles.xml", Data((head + "<styleSheet xmlns=\"\(main)\">\(styles)</styleSheet>").utf8))
        let list = sheets.enumerated().map { "<sheet name=\"\(Self.escaped($1.name))\" sheetId=\"\($0 + 1)\" r:id=\"rId\($0 + 1)\"/>" }.joined()
        try zip.add("xl/workbook.xml", Data((head + "<workbook xmlns=\"\(main)\" xmlns:r=\"\(office)\"><sheets>\(list)</sheets></workbook>").utf8))
        let relations = "<Relationships xmlns=\"\(package)/relationships\">"
        try zip.add("xl/_rels/workbook.xml.rels", Data((head + relations + sheets.indices.map { "<Relationship Id=\"rId\($0 + 1)\" Type=\"\(office)/worksheet\" Target=\"worksheets/sheet\($0 + 1).xml\"/>" }.joined() + "<Relationship Id=\"rIdS\" Type=\"\(office)/styles\" Target=\"styles.xml\"/></Relationships>").utf8))
        try zip.add("docProps/core.xml", Data((head + "<cp:coreProperties xmlns:cp=\"\(package)/metadata/core-properties\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><dc:title>\(Self.escaped(title))</dc:title></cp:coreProperties>").utf8))
        try zip.add("_rels/.rels", Data((head + relations + "<Relationship Id=\"rId1\" Type=\"\(office)/officeDocument\" Target=\"xl/workbook.xml\"/><Relationship Id=\"rId2\" Type=\"\(package)/relationships/metadata/core-properties\" Target=\"docProps/core.xml\"/></Relationships>").utf8))
        let kinds = sheets.indices.map { "<Override PartName=\"/xl/worksheets/sheet\($0 + 1).xml\" ContentType=\"\(kind).worksheet+xml\"/>" }.joined()
        try zip.add("[Content_Types].xml", Data((head + "<Types xmlns=\"\(package)/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"\(kind).sheet.main+xml\"/><Override PartName=\"/xl/styles.xml\" ContentType=\"\(kind).styles+xml\"/>\(kinds)<Override PartName=\"/docProps/core.xml\" ContentType=\"application/vnd.openxmlformats-package.core-properties+xml\"/></Types>").utf8))
    }

    // MARK: - Tables

    private func sheets() -> [Sheet] {
        let pieces = blocks()
        var sheets: [Sheet] = [], names: Set<String> = [], index = 0
        func add(_ sheet: Sheet?, at place: Int) {
            guard var sheet, sheet.cells.contains(where: { !$0.text.isEmpty }) else { return }
            sheet.name = name(at: place, of: pieces, &names)
            sheets.append(sheet)
        }
        while index < pieces.count {
            if case .table(let table) = pieces[index].block {
                // One cell is a frame around words.
                if table.cells.count > 1 { add(sheet(of: table), at: index) }
                index += 1
                continue
            }
            // Lines of words in columns are a table too, without lines around
            // the cells or with some across.
            var end = index, rows: [[Part]] = [], count = 0, isAlone = false
            while end < pieces.count {
                if case .table = pieces[end].block { break }
                let parts = parts(of: pieces[end].block)
                if case .rule = pieces[end].block {} else if parts.contains(where: { $0.count > 1 }) {
                    count = rows.count + parts.count
                    isAlone = false
                } else if !rows.isEmpty, !isAlone, case .text(let text) = pieces[end].block, text.lineCount == 1 { isAlone = true } else { break }
                rows += parts
                end += 1
            }
            rows = Array(rows.prefix(count))
            if rows.count(where: { $0.count > 2 }) > 2 { add(grid(of: rows, isTable: true), at: index) }
            index = max(end, index + 1)
        }
        if sheets.isEmpty, let sheet = grid(of: pieces.flatMap { parts(of: $0.block) }, isTable: false) {
            sheets = [sheet]
            sheets[0].name = language == "vi-VN" ? "Nội dung" : "Text"
        }
        return sheets
    }

    /// What the table is called where it stands, or its page.
    private func name(at index: Int, of pieces: [Piece], _ taken: inout Set<String>) -> String {
        var name = ""
        for piece in pieces[max(0, index - 4)..<index].reversed() where name.isEmpty && piece.page == pieces[index].page {
            guard case .text(let text) = piece.block, text.string.count < 200 else { break }
            if let found = text.string.firstMatch(of: /(?i)^\s*(bảng|biểu|mẫu|phụ lục|danh mục|table|annex|appendix|schedule)\b[^\n]*/) { name = String(found.0) }
        }
        // Or the heading over it, which a line in other letters may follow.
        for piece in pieces[max(0, index - 3)..<index].reversed() where name.isEmpty && piece.page == pieces[index].page {
            guard case .text(let text) = piece.block, text.string.count < 200 else { break }
            let runs = text.runs.filter { !$0.text.allSatisfy(\.isWhitespace) }
            if !runs.isEmpty, runs.allSatisfy(\.style.isBold), text.lineCount < 4 { name = text.string }
        }
        if name.isEmpty { name = (language == "vi-VN" ? "Trang " : "Page ") + "\(pieces[index].page + 1)" }
        name = name.map { "[]:*?/\\\n\t'".contains($0) ? " " : String($0) }.joined().split(separator: " ").joined(separator: " ")
        // As long as a sheet's name may be, whole words.
        func cut(_ length: Int) -> String {
            var words = name.split(separator: " ")
            while words.count > 1, words.joined(separator: " ").utf16.count > length { words.removeLast() }
            return String(words.joined(separator: " ").prefix(length))
        }
        var result = cut(31), number = 2
        while !taken.insert(result.lowercased()).inserted {
            result = cut(25) + " (\(number))"
            number += 1
        }
        return result
    }

    private func sheet(of table: StoryTable) -> Sheet {
        var cells: [Cell] = []
        for cell in table.cells {
            let texts = Self.texts(cell.items)
            var own = Cell(row: cell.row, column: cell.column, rows: cell.rows, columns: cell.columns, text: Self.words(texts), look: Self.look(of: texts))
            own.look.borders = cell.borders.map { $0.map { $0 < 1.2 ? 1 : $0 < 2.2 ? 2 : 3 } ?? 0 }
            own.look.shade = cell.shade.flatMap(Self.colour) ?? ""
            if own.look.shade.isEmpty, own.look.ink == "FFFFFF" { own.look.ink = "" }
            own.height = table.rows[cell.row] - table.rows[cell.row + cell.rows]
            let above = texts.map(\.frame.maxY).max().map { cell.frame.maxY - $0 } ?? 0, below = texts.map(\.frame.minY).min().map { $0 - cell.frame.minY } ?? 0
            own.look.place = above > 2 && abs(above - below) < max(4, cell.frame.height * 0.12) ? "center" : above > 12 && below < 4 ? "" : "top"
            cells.append(own)
        }
        return Sheet(name: "", widths: zip(table.columns, table.columns.dropFirst()).map { $1 - $0 }, cells: cells, headRows: table.headRows)
    }

    /// The words of each line, or of what stands side by side.
    private func parts(of block: StoryBlock) -> [[Part]] {
        func part(_ texts: [StoryText]) -> Part? { texts.isEmpty ? nil : Part(left: texts.map(\.inkLeft).min()!, right: texts.map(\.inkRight).max()!, texts: texts) }
        switch block {
        case .text(let text): return [[part([text])!]]
        case .line(let texts): return [texts.map { part([$0])! }]
        case .beside(let rows, _, _): return rows.map { $0.compactMap { part($0.flatMap(Self.texts)) } }
        case .columns(let columns, _): return columns.flatMap { $0.flatMap(parts) }
        case .table(let table):
            return (0..<table.rows.count - 1).map { row in table.cells.filter { $0.row == row }.sorted { $0.column < $1.column }.compactMap { part(Self.texts($0.items)) } }
        case .picture, .rule: return []
        }
    }

    /// Lines put into columns: words above each other share one.
    private func grid(of rows: [[Part]], isTable: Bool) -> Sheet? {
        let rows = rows.filter { !$0.isEmpty }
        guard !rows.isEmpty else { return nil }
        var places: [(left: Double, right: Double)] = []
        // Lines with the most parts tell where the columns are.
        let most = rows.map(\.count).max()!
        for part in rows.filter({ $0.count > 1 && $0.count * 2 >= most }).joined().sorted(by: { $0.left < $1.left }) {
            if let last = places.last, part.left < last.right - 1 { places[places.count - 1].right = max(last.right, part.right) } else { places.append((part.left, part.right)) }
        }
        if places.isEmpty { places = [(rows.joined().map(\.left).min()!, rows.joined().map(\.right).max()!)] }
        var cells: [Cell] = []
        for (row, parts) in rows.enumerated() {
            var next = 0
            for part in parts {
                guard next < places.count else {
                    cells[cells.count - 1].text += " " + Self.words(part.texts)
                    continue
                }
                let place = places.firstIndex { $0.left < part.right - 1 && $0.right > part.left + 1 } ?? places.indices.min { abs(places[$0].left - part.left) < abs(places[$1].left - part.left) }!
                let column = parts.count == 1 && !isTable ? 0 : max(next, place)
                var cell = Cell(row: row, column: column, text: Self.words(part.texts), look: Self.look(of: part.texts))
                // A line of its own goes across all of them.
                if parts.count == 1, places.count > 1, !isTable || part.right > places[column].right + 6 { cell.columns = places.count - column }
                if parts.count > 1, cell.look.side == "center" { cell.look.side = "" }
                if cell.columns > 1 || places.count == 1 { cell.height = Double(part.texts.reduce(0) { $0 + $1.lineCount }) * usual.size * 1.3 }
                cells.append(cell)
                next = column + 1
            }
        }
        // Up to where the next one begins.
        let edges = places.indices.map { $0 + 1 < places.count ? places[$0 + 1].left : places[$0].right + 8 }
        return Sheet(name: "", widths: zip(edges, places).map { $0 - $1.left }, cells: cells)
    }

    /// The paragraphs in what stands in a cell, from the top.
    private static func texts(_ items: [StoryItem]) -> [StoryText] {
        items.sorted { ($0.frame.maxY, -$0.frame.minX) > ($1.frame.maxY, -$1.frame.minX) }.flatMap { item -> [StoryText] in
            switch item.content {
            case .text(let text): [text]
            case .table(let table): table.cells.flatMap { texts($0.items) }
            default: []
            }
        }
    }

    private static func texts(_ block: StoryBlock) -> [StoryText] {
        switch block {
        case .text(let text): [text]
        case .line(let texts): texts
        case .table(let table): table.cells.flatMap { texts($0.items) }
        case .beside(let rows, _, _): rows.joined().joined().flatMap(texts)
        case .columns(let parts, _): parts.joined().flatMap(texts)
        case .picture, .rule: []
        }
    }

    private static func words(_ texts: [StoryText]) -> String {
        var result = ""
        for (index, text) in texts.enumerated() {
            // Pieces of one line stand side by side.
            if index > 0 { result += abs(texts[index - 1].lastBase - text.firstBase) < text.size * 0.4 ? " " : "\n" }
            result += text.string.replacing("\t", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result
    }

    private static func look(of texts: [StoryText]) -> Look {
        let runs = texts.flatMap(\.runs).filter { !$0.text.allSatisfy(\.isWhitespace) }
        var look = Look()
        guard let first = runs.first else { return look }
        look.isBold = runs.allSatisfy(\.style.isBold)
        look.isItalic = runs.allSatisfy(\.style.isItalic)
        if let ink = colour(first.style.ink), ink != "000000" { look.ink = ink }
        look.side = texts.allSatisfy { $0.alignment == .center } ? "center" : texts.allSatisfy { $0.alignment == .right } ? "right" : ""
        return look
    }

    // MARK: - Parts

    private func content(of sheet: Sheet, _ numbers: SheetNumbers) -> String {
        let count = sheet.cells.map { $0.row + $0.rows }.max()!, taken = sheet.widths.count
        // Names of columns whose numbers are not counted with.
        let codes = Set(sheet.cells.filter { $0.row < max(2, sheet.headRows) && $0.text.contains(/(?i)^(mã|số hiệu|số tài khoản|số điện thoại|điện thoại|stk|sđt|đt|fax|mst|cccd|cmnd|code|id|phone|tel|account|zip)\b/) }.map(\.column))
        let grouped = Set(sheet.cells.filter { numbers.read($0.text)?.format?.contains("#") == true }.map(\.column))
        var rows = [[Int: String]](repeating: [:], count: count), heights: [Int: Double] = [:], merged = ""
        for cell in sheet.cells.sorted(by: { ($0.row, $0.column) < ($1.row, $1.column) }) where cell.column < taken {
            var look = cell.look, content = "", kind = ""
            // "1.2" at the beginning of a row is its name.
            let isName = codes.contains(cell.column) || cell.column == 0 && cell.text.contains(/^\d{1,3}(\.\d{1,3})+$/)
            if !isName, let number = numbers.read(cell.text, takesBrackets: grouped.contains(cell.column)) {
                look.format = number.format ?? ""
                look.isWrapped = false
                let isWhole = number.value == number.value.rounded() && abs(number.value) < 1e15
                content = "<v>\(isWhole ? "\(Int(number.value))" : "\(number.value)")</v>"
            } else if !cell.text.isEmpty {
                // Words that look like a number or a formula stay words, also
                // when someone writes in the cell.
                if cell.text.contains(/^\s*([-−+=@(]|[\d.,\/%\s-]+$)/) { look.format = "@" }
                kind = " t=\"inlineStr\""
                // What looks like a sign in code would be read as one.
                content = "<is><t xml:space=\"preserve\">\(Self.escaped(String(cell.text.prefix(32_000)).replacing(/_x[0-9A-Fa-f]{4}_/) { "_x005F" + $0.0 }))</t></is>"
            }
            let style = looks[look] ?? looks.count
            looks[look] = style
            for row in cell.row..<min(count, cell.row + cell.rows) {
                for column in cell.column..<min(taken, cell.column + cell.columns) {
                    let isFirst = row == cell.row && column == cell.column
                    rows[row][column] = "<c r=\"\(Self.place(row, column))\" s=\"\(style)\"\(isFirst ? kind : "")>\(isFirst ? content : "")</c>"
                }
            }
            if cell.rows > 1 || cell.columns > 1 {
                merged += "<mergeCell ref=\"\(Self.place(cell.row, cell.column)):\(Self.place(cell.row + cell.rows - 1, cell.column + cell.columns - 1))\"/>"
            }
            // Programs do not look at joined cells when they set the height.
            if cell.rows == 1, cell.columns > 1, cell.height > usual.size * 1.8 { heights[cell.row] = max(heights[cell.row] ?? 0, cell.height) }
        }
        let sign = Self.signWidth(usual), widths = sheet.widths.enumerated().map { "<col min=\"\($0 + 1)\" max=\"\($0 + 1)\" width=\"\(String(format: "%.2f", min(255, max(2, ($1 + 5) / sign))))\" customWidth=\"1\"/>" }.joined()
        let head = sheet.headRows > 0 ? sheet.headRows : count > 15 && sheet.cells.filter { $0.row == 0 && !$0.text.isEmpty }.allSatisfy(\.look.isBold) ? sheet.cells.filter { $0.row == 0 }.map(\.rows).max()! : 0
        let pane = head > 0 && head < count && count > 15 ? "<pane ySplit=\"\(head)\" topLeftCell=\"A\(head + 1)\" activePane=\"bottomLeft\" state=\"frozen\"/>" : ""
        let lines = rows.enumerated().map { index, cells in "<row r=\"\(index + 1)\"\(heights[index].map { " ht=\"\(String(format: "%.1f", min(409, $0)))\" customHeight=\"1\"" } ?? "")>\(cells.sorted { $0.key < $1.key }.map(\.value).joined())</row>" }.joined()
        // Printed as wide as the paper.
        return "<sheetPr><pageSetUpPr fitToPage=\"1\"/></sheetPr><sheetViews><sheetView workbookViewId=\"0\">\(pane)</sheetView></sheetViews><cols>\(widths)</cols><sheetData>\(lines)</sheetData>" + (merged.isEmpty ? "" : "<mergeCells>\(merged)</mergeCells>") + "<pageSetup paperSize=\"9\" orientation=\"\(sheet.widths.reduce(0, +) > 560 ? "landscape" : "portrait")\" fitToHeight=\"0\"/>"
    }

    private var styles: String {
        var fonts = ["<font><sz val=\"\(usual.size)\"/><name val=\"\(Self.escaped(Typeface(name: usual.font, isBold: false, isItalic: false).family))\"/></font>"], fills = ["<fill><patternFill patternType=\"none\"/></fill>", "<fill><patternFill patternType=\"gray125\"/></fill>"], borders = ["<border><left/><right/><top/><bottom/><diagonal/></border>"], formats: [String] = [], cells = ""
        func place(_ part: String, in list: inout [String]) -> Int {
            if let index = list.firstIndex(of: part) { return index }
            list.append(part)
            return list.count - 1
        }
        for look in looks.sorted(by: { $0.value < $1.value }).map(\.key) {
            let font = place(fonts[0].replacingOccurrences(of: "<font><sz", with: "<font>\(look.isBold ? "<b/>" : "")\(look.isItalic ? "<i/>" : "")<sz").replacingOccurrences(of: "<name", with: look.ink.isEmpty ? "<name" : "<color rgb=\"FF\(look.ink)\"/><name"), in: &fonts)
            let fill = look.shade.isEmpty ? 0 : place("<fill><patternFill patternType=\"solid\"><fgColor rgb=\"FF\(look.shade)\"/></patternFill></fill>", in: &fills)
            let border = place("<border>" + [("left", 0), ("right", 2), ("top", 1), ("bottom", 3)].map { side, index in look.borders[index] == 0 ? "<\(side)/>" : "<\(side) style=\"\(["thin", "medium", "thick"][look.borders[index] - 1])\"><color auto=\"1\"/></\(side)>" }.joined() + "<diagonal/></border>", in: &borders)
            let format = look.format.isEmpty ? 0 : look.format == "@" ? 49 : 164 + place(look.format, in: &formats)
            cells += "<xf numFmtId=\"\(format)\" fontId=\"\(font)\" fillId=\"\(fill)\" borderId=\"\(border)\" xfId=\"0\" applyNumberFormat=\"1\" applyFont=\"1\" applyFill=\"1\" applyBorder=\"1\" applyAlignment=\"1\"><alignment\(look.side.isEmpty ? "" : " horizontal=\"\(look.side)\"")\(look.place.isEmpty ? "" : " vertical=\"\(look.place)\"")\(look.isWrapped ? " wrapText=\"1\"" : "")/></xf>"
        }
        return (formats.isEmpty ? "" : "<numFmts count=\"\(formats.count)\">\(formats.enumerated().map { "<numFmt numFmtId=\"\(164 + $0)\" formatCode=\"\(Self.escaped($1))\"/>" }.joined())</numFmts>")
            + "<fonts count=\"\(fonts.count)\">\(fonts.joined())</fonts><fills count=\"\(fills.count)\">\(fills.joined())</fills><borders count=\"\(borders.count)\">\(borders.joined())</borders><cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs><cellXfs count=\"\(looks.count)\">\(cells)</cellXfs><cellStyles count=\"1\"><cellStyle name=\"Normal\" xfId=\"0\" builtinId=\"0\"/></cellStyles>"
    }

    /// Columns are measured in digits of the usual font.
    private static func signWidth(_ style: TextStyle) -> Double {
        let font = CTFontCreateWithName(Typeface(name: style.font, isBold: false, isItalic: false).family as CFString, style.size, nil)
        var sign: UniChar = 48, glyph: CGGlyph = 0
        CTFontGetGlyphsForCharacters(font, &sign, &glyph, 1)
        return max(3, CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, nil, 1))
    }

    private static func place(_ row: Int, _ column: Int) -> String {
        var name = "", rest = column + 1
        while rest > 0 {
            name = String(UnicodeScalar(UInt8(65 + (rest - 1) % 26))) + name
            rest = (rest - 1) / 26
        }
        return name + "\(row + 1)"
    }
}
