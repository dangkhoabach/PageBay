import CoreGraphics
import Foundation

/// The pages of a document as one text: what is said on each of them told
/// apart, and what goes on from one to the next put together.
class StoryBook {
    struct Running { var top: [StoryItem] = [], bottom: [StoryItem] = [] }
    /// Where a paragraph stands: the room between two sides.
    struct Room { var left: Double, right: Double }
    struct Margins { var left = 72.0, right = 72.0, top = 72.0, bottom = 72.0 }

    /// A block with where it begins, where it ends on its last page, and what
    /// lies on the page near it.
    struct Piece {
        var block: StoryBlock
        var page: Int
        var lastPage: Int
        var startsPage: Bool
        var top: Double
        var end: Double
        var floats: [StoryItem] = []
    }

    let stories: [PageStory]
    private(set) var pages: [(items: [StoryItem], notes: [StoryItem], size: CGSize)]
    private(set) var running: [Running]
    /// What lies over or under each page, wherever its text goes.
    private(set) var floats: [[StoryItem]]
    /// Number on the first page, and whether pages have any.
    private(set) var firstNumber: Int?
    /// What to add to the place of each page for its number, and the pages
    /// where an annex counts anew.
    private(set) var numbering: [Int?] = []
    private(set) var restarts: Set<Int> = []
    /// Of each page. Those of one size have the same.
    private(set) var margins: [Margins] = []
    private(set) var footnotes: [(mark: String, paragraphs: [StoryText], isOwn: Bool)] = []
    /// What most of the text looks like.
    let usual: TextStyle
    let language: String

    init(_ stories: [PageStory]) {
        self.stories = stories
        pages = stories.map { ($0.items, $0.notes, $0.size) }
        running = stories.map { _ in Running() }
        floats = stories.map { _ in [] }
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
        takeRunning()
        for index in pages.indices {
            floats[index] = pages[index].items.filter(\.isFloating)
            pages[index].items.removeAll(where: \.isFloating)
        }
        measure()
        findNotes()
    }

    /// All of it in order.
    func blocks() -> [Piece] {
        var blocks: [Piece] = []
        for index in pages.indices {
            var items = pages[index].items
            if pages[index].size.height > 0 { items.removeAll { $0.frame.isNull } }
            let room = room(of: index), first = blocks.count
            var floats = floats[index], arranged = StoryArranger(pageHeight: pages[index].size.height).blocks(of: items, left: room.left, right: room.right)
            // Nothing but a table: what lies on it goes with its text, as the
            // table may be part of one that began before.
            if arranged.count == 1, !floats.isEmpty, case .table(var table) = arranged[0] {
                for item in floats {
                    let cells = table.cells.indices.filter { table.cells[$0].items.contains { $0.text != nil } }
                    guard let near = cells.min(by: { table.cells[$0].frame.distance(to: item.frame) < table.cells[$1].frame.distance(to: item.frame) }) else { continue }
                    table.cells[near].items.append(item)
                    floats.removeAll { $0.frame == item.frame }
                }
                arranged[0] = .table(table)
            }
            for (place, block) in arranged.enumerated() {
                if place == 0, !restarts.contains(index), let last = blocks.last, last.lastPage == index - 1, let joined = join(last.block, block) { (blocks[blocks.count - 1].block, blocks[blocks.count - 1].lastPage, blocks[blocks.count - 1].end) = (joined, index, block.frame.minY) } else { blocks.append(Piece(block: block, page: index, lastPage: index, startsPage: place == 0 && index > 0, top: block.frame.maxY, end: block.frame.minY)) }
            }
            let isEmpty = arranged.isEmpty
            for item in floats {
                // With the text that is closest, so that they stay together;
                // not in a cell, where a place on the page means nothing.
                func distance(_ index: Int) -> Double {
                    let away = abs(blocks[index].top - item.frame.maxY)
                    return if case .text = blocks[index].block { away } else { away + 5000 }
                }
                if let near = (first..<blocks.count).min(by: { distance($0) < distance($1) }) { blocks[near].floats.append(item) } else { blocks.append(Piece(block: .picture(name: "", frame: .zero), page: index, lastPage: index, startsPage: isEmpty && index > 0, top: item.frame.maxY, end: item.frame.maxY, floats: [item])) }
            }
        }
        return blocks
    }

    /// A paragraph or table that goes on at the top of the next page.
    func join(_ above: StoryBlock, _ below: StoryBlock, isInCell: Bool = false) -> StoryBlock? {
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
            one.lengths += two.lengths
            one.isFull = two.isFull
            one.floats += two.floats
            return .text(one)
        case (.table(var one), .table(let two)):
            guard one.columns.count == two.columns.count, zip(one.columns, two.columns).allSatisfy({ abs($0 - $1) < 4 }) else { return nil }
            // A scan is not read the same way twice.
            func words(_ table: StoryTable, _ row: Int) -> [String] { table.cells.filter { $0.row == row }.map { $0.items.compactMap(\.text?.string).joined().filter { $0.isLetter || $0.isNumber }.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) } }
            // The head of the table is said again on each page.
            var skipped = 0
            while skipped < 3, skipped + 2 < min(one.rows.count, two.rows.count), words(one, skipped) == words(two, skipped), words(one, skipped).contains(where: { !$0.isEmpty }) { skipped += 1 }
            one.headRows = max(one.headRows, skipped)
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

    func isBare(_ page: Int) -> Bool { running[page].top.isEmpty && running[page].bottom.isEmpty }

    // MARK: - Measures

    private func measure() {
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
        func usual(_ values: [Double], _ share: Double) -> Double? { values.isEmpty ? nil : values.sorted()[min(values.count - 1, Int(Double(values.count) * share))] }
        margins = pages.map { _ in Margins() }
        var left = Set(pages.indices)
        while let first = left.min() {
            let alike = left.filter { $0 == first || isAlike(pages[$0].size, pages[first].size) }, filled = alike.map { pages[$0] }.filter { !$0.items.isEmpty }
            left.subtract(alike)
            var own = Margins()
            own.left = usual(filled.map { Self.sides(of: $0.items)?.left ?? 72 }, 0.5) ?? 72
            own.right = usual(filled.map { page in page.size.width - (Self.sides(of: page.items)?.right ?? page.size.width - 72) }, 0.3) ?? 72
            own.top = usual(filled.map { page in page.size.height - page.items.map(\.box.maxY).max()! }, 0.3) ?? 72
            // A header can push the text down on all pages but the first.
            let firsts = alike.filter { ($0 == 0 || restarts.contains($0) || !isAlike(pages[$0 - 1].size, pages[$0].size)) && isBare($0) && !pages[$0].items.isEmpty }
            var start = own.top
            if alike.contains(where: { !running[$0].top.isEmpty }) {
                let tops = firsts.map { page -> Double in pages[page].size.height - pages[page].items.map(\.box.maxY).max()! }
                start = tops.filter { $0 >= max(18, own.top - 50) && $0 < own.top - 3 }.min() ?? own.top
            }
            // The page with the longest text shows how much one holds, unless
            // something else stands there. Scans are not all cut alike.
            func rest(_ page: Int) -> Double { pages[page].size.height - (firsts.contains(page) ? start : own.top) - Self.length(of: pages[page]) }
            let ends = alike.filter { page in !pages[page].items.isEmpty && !pages[page].items.contains { if case .picture = $0.content { $0.frame.area > pages[page].size.width * pages[page].size.height * 0.5 } else { false } } }.map(rest)
            if let low = usual(ends, 0.2).map({ max($0 - 20, ends.min()!) }) {
                // A line too many makes a page of its own; one that finds room
                // on the page before does no harm. Scans differ more.
                let slack = stories[first].isScan ? (least: 18.0, most: 30.0) : (least: 6.0, most: 12.0)
                // A paragraph that goes on had no room for one more line.
                let full = alike.sorted().compactMap { page -> Double? in
                    guard alike.contains(page + 1), pages[page].notes.isEmpty, let last = pages[page].items.min(by: { $0.box.minY < $1.box.minY })?.text, let next = pages[page + 1].items.max(by: { $0.box.maxY < $1.box.maxY })?.text, next.lineCount > 2, join(.text(last), .text(next)) != nil else { return nil }
                    return rest(page) - last.leading
                }.filter { $0 < low }
                own.bottom = low - max(slack.least, min(slack.most, (low - (full.max() ?? -.infinity)) * 0.65))
            }
            // At most what most of the page is.
            for side in [\Margins.left, \.right, \.top, \.bottom] { own[keyPath: side] = min(160, max(18, own[keyPath: side])) }
            for page in alike { margins[page] = own }
            for page in firsts { margins[page].top = min(own.top, start) }
        }
    }

    /// From the first line of a page to the last one.
    static func length(of page: (items: [StoryItem], notes: [StoryItem], size: CGSize)) -> Double {
        page.items.map(\.box.maxY).max()! - (page.items + page.notes).map(\.box.minY).min()!
    }

    func isAlike(_ one: CGSize, _ two: CGSize) -> Bool { abs(one.width - two.width) <= one.width * 0.03 && abs(one.height - two.height) <= one.height * 0.03 }

    /// Where most lines begin and end; a few may reach out further.
    private static func sides(of items: [StoryItem]) -> (left: Double, right: Double)? {
        let frames = items.map(\.frame), texts = items.compactMap(\.text).filter { $0.lineCount > 1 && $0.alignment != .center && $0.alignment != .right }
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
    func room(of page: Int) -> Room {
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

    // MARK: - For all kinds of files

    static func colour(_ ink: [Double]) -> String? {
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

extension CGRect {
    fileprivate func distance(to other: CGRect) -> Double { hypot(midX - other.midX, midY - other.midY) }
}

extension StoryItem {
    /// With the room its lines take.
    var box: CGRect { text?.angle == 0 ? text!.frame : frame }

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
