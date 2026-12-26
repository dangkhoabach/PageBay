import CoreGraphics
import Foundation

/// What people put on the pages of a file: words in boxes, marks over words,
/// stamps and drawings. Notes that open on a click are not part of the page.
struct PageNotes {
    struct Mark {
        enum Kind { case highlight, underline, strike }
        var kind: Kind
        var frame: CGRect
        var ink: [Double]
    }

    struct Page {
        var marks: [Mark] = []
        /// Where boxes with words are, and drawings.
        var boxes: [CGRect] = []
        var drawings: [CGRect] = []
    }

    private(set) var pages: [Int: Page] = [:]
    /// The file with the words of boxes on its pages.
    private(set) var file: OpenedPDF
    /// Its pages with the drawings and nothing else.
    private(set) var drawn: URL?

    init(of file: OpenedPDF, in workspace: Workspace) throws {
        self.file = file
        guard Self.hasAny(in: file) else { return }
        let objects = try PDFObjects(of: file.url, with: workspace.qpdf, in: workspace.folder)
        var words: [String: PDFObjects.Change] = [:], drawings: [String: PDFObjects.Change] = [:]
        for (index, reference) in objects.pages.enumerated() {
            guard var page = objects.dictionary(reference), let notes = objects.value(page["/Annots"]) as? [Any] else { continue }
            var own = Page(), written: [Any] = [], links: [Any] = [], painted: [Any] = []
            for note in notes {
                guard let facts = objects.dictionary(note) else { continue }
                if facts["/Subtype"] as? String == "/Link" { links.append(note) }
                // Neither hidden nor only for print.
                guard (objects.value(facts["/F"]) as? Int ?? 0) & 34 == 0, let kind = Self.kind(facts, objects), let frame = Self.frame(objects.value(facts["/Rect"]) as? [Any], objects) else { continue }
                switch kind {
                case .words:
                    own.boxes.append(frame)
                    written.append(note)
                case .drawing:
                    own.drawings.append(frame)
                    painted.append(note)
                case .mark(let mark):
                    let share = (objects.value(facts["/CA"]) as? NSNumber)?.doubleValue ?? 1, places = objects.value(facts["/QuadPoints"]) as? [Any] ?? []
                    let ink = (objects.value(facts["/C"]) as? [Any] ?? []).compactMap { (objects.value($0) as? NSNumber)?.doubleValue }.map { $0 * share + 1 - share }
                    for start in stride(from: 0, to: places.count - 7, by: 8) { if let frame = Self.frame(Array(places[start..<start + 8]), objects) { own.marks.append(Mark(kind: mark, frame: frame, ink: ink)) } }
                }
            }
            if !own.marks.isEmpty || !own.boxes.isEmpty || !own.drawings.isEmpty { pages[index] = own }
            if !written.isEmpty {
                page["/Annots"] = links + written
                words[reference] = .value(page)
            }
            if !painted.isEmpty {
                page["/Annots"] = painted
                page["/Contents"] = nil
                drawings[reference] = .value(page)
            }
        }
        func write(_ changes: [String: PDFObjects.Change], _ name: String) throws -> URL {
            let output = workspace.url(name)
            try objects.write(changes, to: output, with: workspace.qpdf, in: workspace.folder, options: ["--generate-appearances", "--flatten-annotations=all"])
            return output
        }
        if !words.isEmpty { self.file = OpenedPDF(url: try write(words, "written.pdf"), pageCount: file.pageCount, protection: nil) }
        if !drawings.isEmpty { drawn = try write(drawings, "drawn.pdf") }
    }

    /// Asked first: most files have none, and reading all objects takes time.
    private static func hasAny(in file: OpenedPDF) -> Bool {
        guard let document = CGPDFDocument(file.url as CFURL) else { return false }
        return (0..<file.pageCount).contains { index in
            guard let notes = document.page(at: index + 1)?.dictionary?.array("Annots") else { return false }
            return (0..<min(notes.count, 1000)).contains { !["Link", "Text", "Popup", nil].contains(notes.dictionary(at: $0)?.name("Subtype")) }
        }
    }

    private enum Kind { case words, drawing, mark(Mark.Kind) }

    private static func kind(_ note: [String: Any], _ objects: PDFObjects) -> Kind? {
        switch note["/Subtype"] as? String {
        case "/Highlight": return .mark(.highlight)
        case "/Underline", "/Squiggly": return .mark(.underline)
        case "/StrikeOut": return .mark(.strike)
        case "/FreeText": return .words
        case "/Stamp", "/Ink", "/Line", "/Square", "/Circle", "/Polygon", "/PolyLine", "/Caret": return objects.dictionary(note["/AP"]) == nil ? nil : .drawing
        case "/Widget":
            // Said by the box itself or by a field it belongs to.
            func said(_ name: String) -> Any? {
                var node: [String: Any]? = note
                for _ in 0..<32 {
                    if let found = objects.value(node?[name]) { return found }
                    node = objects.dictionary(node?["/Parent"])
                }
                return nil
            }
            let hasLook = objects.dictionary(note["/AP"]) != nil
            switch said("/FT") as? String {
            case "/Tx", "/Ch": return said("/V") == nil ? nil : .words
            case "/Sig": return hasLook ? .drawing : nil
            // A button to press says nothing on paper.
            case "/Btn": return hasLook && (said("/Ff") as? Int ?? 0) & 65536 == 0 && note["/AS"] as? String ?? "/Off" != "/Off" ? .drawing : nil
            default: return nil
            }
        default: return nil
        }
    }

    private static func frame(_ numbers: [Any]?, _ objects: PDFObjects) -> CGRect? {
        let n = (numbers ?? []).compactMap { (objects.value($0) as? NSNumber)?.doubleValue }
        guard n.count >= 4, n.count == numbers?.count else { return nil }
        let x = stride(from: 0, to: n.count, by: 2).map { n[$0] }, y = stride(from: 1, to: n.count, by: 2).map { n[$0] }
        return CGRect(x: x.min()!, y: y.min()!, width: x.max()! - x.min()!, height: y.max()! - y.min()!)
    }
}
