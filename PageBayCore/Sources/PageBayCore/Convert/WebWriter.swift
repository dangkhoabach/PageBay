import CoreGraphics
import Foundation

extension Workspace {
    /// Makes one page for a browser, with its pictures in it. Returns false
    /// when there is nothing to write.
    func writeWeb(of file: OpenedPDF, to output: URL, progress: (Int, Int) -> Void) throws -> Bool {
        var pictures: [Data: Int] = [:], links: [String] = []
        func add(_ picture: PagePicture) -> String {
            if let known = pictures[picture.data] { return "\(known)" }
            pictures[picture.data] = links.count
            links.append("data:image/\(picture.isJPEG ? "jpeg" : "png");base64,\(picture.data.base64EncodedString())")
            return "\(links.count - 1)"
        }
        guard let stories = try stories(of: file, media: add, progress: progress) else { return false }
        let title = CGPDFDocument(file.url as CFURL)?.info?.string("Title") ?? ""
        return try QPDF.write(WebWriter(stories, pictures: links).page(title: title), to: output)
    }

    /// Makes a Markdown file of the words. Pictures cannot be in one.
    func writeMarkdown(of file: OpenedPDF, to output: URL, progress: (Int, Int) -> Void) throws -> Bool {
        guard let stories = try stories(of: file, media: nil, progress: progress) else { return false }
        return try QPDF.write(MarkdownWriter(stories).text, to: output)
    }
}

extension QPDF {
    fileprivate static func write(_ text: String, to output: URL) throws -> Bool {
        let file = try newFile(output)
        guard (try? file.write(contentsOf: Data(text.utf8))) != nil, (try? file.close()) != nil else { throw Failure(.cannotWrite) }
        return true
    }
}

private final class WebWriter: StoryOutline {
    private let pictures: [String]

    init(_ stories: [PageStory], pictures: [String]) {
        self.pictures = pictures
        super.init(stories)
    }

    func page(title: String) -> String {
        let nodes = outline(), title = title.allSatisfy(\.isWhitespace) ? Self.title(of: nodes) : title
        let hasSerifs = Typeface(name: usual.font, isBold: false, isItalic: false).family.contains(/Times|Georgia|Garamond|Palatino|Cambria|Serif|Book/)
        return """
        <!DOCTYPE html>
        <html lang="\(language.prefix(2))">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(Self.escaped(title))</title>
        <style>
        :root { color-scheme: light dark }
        body { max-width: 48rem; margin: 2.5rem auto; padding: 0 1.25rem; font: 1.0625rem/1.6 \(hasSerifs ? "\"Times New Roman\", Times, serif" : "system-ui, sans-serif"); overflow-wrap: break-word }
        h1, h2, h3, h4, h5, h6 { line-height: 1.3; text-wrap: balance; margin: 1.6em 0 .6em; font-size: 1.05em }
        h1 { font-size: 1.5em } h2 { font-size: 1.25em } h3 { font-size: 1.15em }
        p { margin: .7em 0 }
        li { margin: .3em 0 }
        img { max-width: 100%; height: auto }
        .c { text-align: center } .r { text-align: right }
        .t { overflow-x: auto; margin: 1.2em 0 }
        table { border-collapse: collapse; line-height: 1.4 }
        th, td { border: 1px solid #8888; padding: .35em .6em; vertical-align: top; text-align: start; font-weight: inherit }
        .n th, .n td { border: 0 }
        th.c, td.c { text-align: center } th.r, td.r { text-align: right }
        td p, th p, .b p { margin: 0 0 .25em }
        .b { display: grid; gap: 0 1.5rem; margin: .7em 0 }
        .i { color: var(--i) }
        @media (prefers-color-scheme: dark) { .i { color: color-mix(in srgb, var(--i) 45%, white) } img { background: white } }
        @media (max-width: 34rem) { .b { grid-template-columns: 1fr !important } }
        .f { border-top: 1px solid #8888; margin-top: 3em; font-size: .9em }
        </style>
        </head>
        <body>
        \(write(nodes))\(notes)
        </body>
        </html>

        """
    }

    private var notes: String {
        let written = footnotes.enumerated().filter { !$0.element.mark.isEmpty }
        guard !written.isEmpty else { return "" }
        return "\n<div class=\"f\">\n" + written.map { index, note in
            note.paragraphs.enumerated().map { "<p\($0 == 0 ? " id=\"n\(index + 1)\"" : "")>\($0 == 0 ? "<a href=\"#r\(index + 1)\">\(Self.escaped(note.mark))</a> " : "")\(words($1))</p>" }.joined()
        }.joined(separator: "\n") + "\n</div>"
    }

    private func write(_ nodes: [Node], isInCell: Bool = false) -> String {
        nodes.map { node in
            switch node {
            case .heading(let level, let text): "<h\(level)\(side(text))>\(words(text, isHeading: true))</h\(level)>"
            case .paragraph(let text):
                // A cell of one paragraph is only words.
                isInCell && nodes.count == 1 ? words(text) : "<p\(isInCell ? "" : side(text))>\(words(text))</p>"
            case .list(let start, let entries):
                (start.map { $0 == 1 ? "<ol>" : "<ol start=\"\($0)\">" } ?? "<ul>") + entries.map { "<li>\(words($0))</li>" }.joined() + (start == nil ? "</ul>" : "</ol>")
            case .table(let table): write(table)
            case .beside(let parts, let widths):
                "<div class=\"b\" style=\"grid-template-columns: \(widths.map { String(format: "%.0ffr", $0 * 100) }.joined(separator: " "))\">" + parts.map { nodes in
                    let texts = nodes.compactMap { if case .paragraph(let text) = $0 { text } else { nil } }
                    return "<div\(texts.isEmpty ? "" : side(texts))>\(write(nodes))</div>"
                }.joined() + "</div>"
            case .picture(let name, let frame): Int(name).map { "<img src=\"\(pictures[$0])\" width=\"\(Int((frame.width * 96 / 72).rounded()))\" alt=\"\">" } ?? ""
            case .rule: "<hr>"
            }
        }.joined(separator: isInCell ? "" : "\n")
    }

    private func side(_ text: StoryText) -> String { side([text]) }

    private func side(_ texts: [StoryText]) -> String {
        texts.allSatisfy { $0.alignment == .center } ? " class=\"c\"" : texts.allSatisfy { $0.alignment == .right } ? " class=\"r\"" : ""
    }

    private func write(_ table: StoryTable) -> String {
        let isPlain = table.cells.allSatisfy { $0.borders.allSatisfy { $0 == nil } }, count = table.rows.count - 1
        var rows = [String](repeating: "", count: count)
        let head = max(table.headRows, table.cells.filter { $0.row == 0 }.allSatisfy { cell in cell.rows == 1 && cell.items.allSatisfy { $0.text?.runs.allSatisfy { $0.style.isBold || $0.text.allSatisfy(\.isWhitespace) } ?? false } } && count > 1 ? 1 : 0)
        for cell in table.cells.sorted(by: { ($0.row, $0.column) < ($1.row, $1.column) }) {
            let texts = cell.items.compactMap(\.text), tag = cell.row < head ? "th" : "td"
            var facts = texts.isEmpty ? "" : side(texts)
            if cell.columns > 1 { facts += " colspan=\"\(cell.columns)\"" }
            if cell.rows > 1 { facts += " rowspan=\"\(cell.rows)\"" }
            if let shade = cell.shade.flatMap(Self.colour) { facts += " style=\"\(Self.paper(shade))\"" }
            rows[cell.row] += "<\(tag)\(facts)>\(write(nodes(of: cell), isInCell: true))</\(tag)>"
        }
        let lines = rows.map { "<tr>\($0)</tr>" }
        return "<div class=\"t\"><table\(isPlain ? " class=\"n\"" : "")>" + (head > 0 ? "<thead>\(lines[..<head].joined())</thead>" : "") + "<tbody>\(lines[head...].joined(separator: "\n"))</tbody></table></div>"
    }

    /// A coloured ground with letters one can read, in the dark too.
    private static func paper(_ colour: String) -> String {
        let number = Int(colour, radix: 16) ?? 0, light = (number >> 16 & 255) * 3 + (number >> 8 & 255) * 6 + (number & 255)
        return "background: #\(colour); color: \(light > 1300 ? "#000" : "#fff")"
    }

    private func words(_ text: StoryText, isHeading: Bool = false) -> String {
        var result = ""
        for run in text.runs {
            if let note = run.note {
                result += "<sup id=\"r\(note)\"><a href=\"#n\(note)\">\(Self.escaped(footnotes[note - 1].mark))</a></sup>"
                continue
            }
            var words = Self.escaped(run.text).replacingOccurrences(of: "\n", with: isHeading ? " " : "<br>").replacingOccurrences(of: "\t", with: " ")
            guard !run.text.allSatisfy(\.isWhitespace) else {
                result += words
                continue
            }
            func wrap(_ tag: String, _ facts: String = "") { words = "<\(tag)\(facts)>\(words)</\(tag)>" }
            if Self.isRaised(run, in: text) { wrap(run.style.rise > 0 ? "sup" : "sub") }
            if run.style.isUnderlined, run.link == nil { wrap("u") }
            if run.isStruck { wrap("s") }
            if run.style.isItalic { wrap("em") }
            if run.style.isBold, !isHeading { wrap("strong") }
            if let shade = Self.colour(run.shade) { wrap("mark", " style=\"\(Self.paper(shade))\"") } else if let ink = Self.colour(run.style.ink), ink != "000000", ink != "FFFFFF", run.link == nil { wrap("span", " class=\"i\" style=\"--i: #\(ink)\"") }
            if let link = run.link { wrap("a", " href=\"\(Self.escaped(link))\"") }
            result += words
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private final class MarkdownWriter: StoryOutline {
    var text: String {
        let notes = footnotes.enumerated().filter { !$0.element.mark.isEmpty }.map { index, note in "[^\(index + 1)]: " + note.paragraphs.map { words($0) }.joined(separator: " ") }
        return (outline().flatMap(write) + notes).filter { !$0.isEmpty }.joined(separator: "\n\n") + "\n"
    }

    private func write(_ node: Node) -> [String] {
        switch node {
        case .heading(let level, let text): return [String(repeating: "#", count: level) + " " + words(text, isHeading: true)]
        case .paragraph(let text): return [Self.start(words(text))]
        case .list(let start, let entries): return [entries.enumerated().map { place, text in (start.map { "\($0 + place). " } ?? "- ") + words(text) }.joined(separator: "\n")]
        case .table(let table): return [write(table)]
        case .beside(let parts, _): return parts.flatMap { $0.flatMap(write) }
        case .picture: return []
        case .rule: return ["---"]
        }
    }

    /// The first row is the head: these tables have to have one.
    private func write(_ table: StoryTable) -> String {
        var rows = [[String]](repeating: [String](repeating: "", count: table.columns.count - 1), count: table.rows.count - 1)
        for cell in table.cells { rows[cell.row][cell.column] = nodes(of: cell).flatMap(write).joined(separator: "<br>").replacing(/\n+/, with: "<br>").replacing("|", with: "\\|") }
        rows.insert(rows[0].map { _ in "---" }, at: 1)
        return rows.map { "| " + $0.joined(separator: " | ") + " |" }.joined(separator: "\n")
    }

    private func words(_ text: StoryText, isHeading: Bool = false) -> String {
        var result = "", open = ""
        /// Marks stand at the words, not at the spaces around them.
        func close() {
            let end = result.reversed().prefix(while: \.isWhitespace).count
            result.insert(contentsOf: String(open.reversed()), at: result.index(result.endIndex, offsetBy: -end))
            open = ""
        }
        for run in text.runs {
            if let note = run.note {
                close()
                result += "[^\(note)]"
                continue
            }
            var words = Self.plain(run.text.replacingOccurrences(of: "\t", with: " "))
            words = words.replacingOccurrences(of: "\n", with: isHeading ? " " : "<br>")
            if !words.allSatisfy(\.isWhitespace) {
                let marks = (run.isStruck ? "~~" : "") + (run.style.isBold && !isHeading ? "**" : "") + (run.style.isItalic ? "_" : "")
                if marks != open {
                    if !open.isEmpty { close() }
                    let space = words.prefix(while: \.isWhitespace)
                    result += space + marks
                    words.removeFirst(space.count)
                    open = marks
                }
                if Self.isRaised(run, in: text) {
                    let tag = run.style.rise > 0 ? "sup" : "sub"
                    words = "<\(tag)>\(words.trimmingCharacters(in: .whitespaces))</\(tag)>" + (words.last == " " ? " " : "")
                }
                if let link = run.link {
                    let end = words.reversed().prefix(while: \.isWhitespace).count
                    words = "[\(words.dropLast(end))](<\(link)>)" + words.suffix(end)
                }
            }
            result += words
        }
        if !open.isEmpty { close() }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Signs that would mean something else.
    private static func plain(_ text: String) -> String {
        text.replacing(/[\\*_`\[\]<>~]|&(?=#?\w+;)/) { ($0.0 == "&" ? "&amp;" : $0.0 == "<" ? "&lt;" : "\\" + $0.0) }
    }

    private static func start(_ text: String) -> String { text.replacing(/^(#|\+(?= )|-(?=[ -])|=|\d+(?=[.)]\s))/) { found in found.0.allSatisfy(\.isNumber) ? "\(found.0)\\" : "\\\(found.0)" } }
}
