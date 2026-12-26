import Observation
import PageBayCore
import PDFKit
import SwiftUI

/// The documents open for reading, with what has been laid on their pages
/// since: notes, links and a changed outline.
@MainActor
@Observable
final class Reading: Steps {
    static let shared = Reading()

    struct Layout: Equatable {
        var notes: [Note] = []
        var outline: [OutlineItem] = []
    }

    /// A step back also shows where it was.
    fileprivate struct Step { let layout: Layout, page: Int }

    @MainActor
    @Observable
    final class Paper: Identifiable {
        let id: UUID
        let added: Date
        let source: Source
        /// For the reader, and for it alone.
        @ObservationIgnored let document: PDFDocument
        fileprivate(set) var layout = Layout()
        /// As the file has it; nil until that is known.
        fileprivate(set) var original: Layout?
        fileprivate var past: [Step] = []
        fileprivate var future: [Step] = []
        fileprivate var saved: Layout?
        fileprivate(set) var isSuggesting = false
        /// Nothing in the document looks like a heading.
        fileprivate(set) var hasNoHeadings = false

        fileprivate init(entry: FileShelf.Entry, document: PDFDocument) {
            (id, added, source, self.document) = (entry.id, entry.added, entry.source, document)
        }

        /// What the result needs to be told: nil when nothing has changed.
        var changes: Annotations? {
            guard let original, layout != original else { return nil }
            let known = Dictionary(uniqueKeysWithValues: original.notes.map { ($0.id, $0) }), left = Set(layout.notes.map(\.id))
            let work = Annotations(notes: layout.notes.filter { known[$0.id] != $0 }, removed: original.notes.map(\.id).filter { !left.contains($0) }, outline: layout.outline == original.outline ? nil : layout.outline)
            return work == Annotations() ? nil : work
        }
        var isUnsaved: Bool { changes != nil && layout != saved }
    }

    private var papers: [UUID: Paper] = [:]
    @ObservationIgnored private let shelf: FileShelf
    @ObservationIgnored private let stage: Stage
    @ObservationIgnored private let engine: Engine

    /// The note in hand.
    var chosen: String?
    var stamp: StampChoice?
    @ObservationIgnored weak var reader: ReaderView?
    var tool = Tool.choose { didSet { if tool != oldValue, tool != .choose { chosen = nil } } }
    /// The last stroke of a pen goes on for a moment.
    @ObservationIgnored private var lastStroke: (id: String, at: Date)?

    init(shelf: FileShelf = .shared, stage: Stage = .shared, engine: Engine = .quick) { (self.shelf, self.stage, self.engine) = (shelf, stage, engine) }

    var paper: Paper? { stage.entry.flatMap(paper(of:)) }
    func paper(of entry: FileShelf.Entry) -> Paper? { papers[entry.id].flatMap { $0.added == entry.added ? $0 : nil } }

    func load(_ entry: FileShelf.Entry) async {
        papers = papers.filter { id, _ in shelf.entries.contains { $0.id == id } }
        if let paper = paper(of: entry), paper.original != nil { return }
        guard let document = PDFDocument(url: entry.url) else { return }
        document.takeNotes()
        guard !document.isLocked || document.unlock(withPassword: entry.password ?? "") else { return }
        let paper = Paper(entry: entry, document: document)
        papers[entry.id] = paper
        chosen = nil
        guard let found = try? await engine.run(Job(sources: [entry.source], action: .annotations)).annotations else { return }
        let original = Layout(notes: found.notes, outline: found.outline ?? [])
        (paper.original, paper.layout) = (original, original)
    }

    // MARK: - Changes

    private func change(_ paper: Paper, page: Int, _ edit: (inout Layout) -> Void) {
        guard paper.original != nil else { return }
        var new = paper.layout
        edit(&new)
        guard new != paper.layout else { return }
        paper.past.append(Step(layout: paper.layout, page: page))
        paper.future = []
        paper.layout = new
    }

    func note(_ id: String?) -> Note? { id.flatMap { id in paper?.layout.notes.first { $0.id == id } } }

    /// Lays a new note on its page, or puts a changed one in its place.
    func put(_ note: Note) {
        guard let paper else { return }
        var note = note
        note.date = Date()
        change(paper, page: note.page) { layout in
            if let place = layout.notes.firstIndex(where: { $0.id == note.id }) { layout.notes[place] = note } else { layout.notes.append(note) }
        }
        lastStroke = nil
    }

    func put(all notes: [Note]) {
        guard let paper, let first = notes.first else { return }
        change(paper, page: first.page) { $0.notes += notes }
        lastStroke = nil
    }

    /// A stroke right after another one belongs to the same drawing.
    func stroke(_ new: Note) {
        guard let paper, case .ink(let strokes) = new.kind else { return }
        if let lastStroke, Date().timeIntervalSince(lastStroke.at) < 1.5, var last = note(lastStroke.id), last.page == new.page, last.ink == new.ink, last.width == new.width, last.opacity == new.opacity, case .ink(let before) = last.kind {
            last.kind = .ink(before + strokes)
            put(last)
            self.lastStroke = (last.id, Date())
        } else {
            change(paper, page: new.page) { $0.notes.append(new) }
            lastStroke = (new.id, Date())
        }
    }

    func remove(_ ids: Set<String>) {
        guard let paper, let first = paper.layout.notes.first(where: { ids.contains($0.id) }) else { return }
        change(paper, page: first.page) { $0.notes.removeAll { ids.contains($0.id) } }
        if let chosen, ids.contains(chosen) { self.chosen = nil }
    }

    func setOutline(_ outline: [OutlineItem]) {
        guard let paper else { return }
        change(paper, page: stage.page) { $0.outline = outline }
    }

    /// An outline made of the document's own headings.
    func suggestOutline() async {
        guard let paper, !paper.isSuggesting else { return }
        paper.isSuggesting = true
        let found = try? await engine.run(Job(sources: [paper.source], action: .headings)).annotations?.outline
        paper.isSuggesting = false
        paper.hasNoHeadings = found?.isEmpty ?? true
        if let found, !found.isEmpty { change(paper, page: stage.page) { $0.outline = found } }
    }

    // MARK: - Steps

    var canUndo: Bool { paper?.past.isEmpty == false }
    var canRedo: Bool { paper?.future.isEmpty == false }

    func undo() { step(from: \.past, to: \.future) }
    func redo() { step(from: \.future, to: \.past) }

    private func step(from: ReferenceWritableKeyPath<Paper, [Step]>, to: ReferenceWritableKeyPath<Paper, [Step]>) {
        guard let paper, let step = paper[keyPath: from].popLast() else { return }
        paper[keyPath: to].append(Step(layout: paper.layout, page: step.page))
        paper.layout = step.layout
        lastStroke = nil
        if note(chosen) == nil { chosen = nil }
        if stage.page != step.page { stage.turn(to: step.page) }
    }

    // MARK: - The results

    var changed: [Paper] { shelf.ready.compactMap(paper(of:)).filter { $0.changes != nil } }
    var isUnsaved: Bool { shelf.ready.compactMap(paper(of:)).contains(where: \.isUnsaved) }

    func jobs() -> [WorkQueue.Item] {
        shelf.ready.compactMap { entry in
            guard let changes = paper(of: entry)?.changes else { return nil }
            return .init(kind: .note, title: entry.name, sources: [entry.source], steps: [.annotate(changes)])
        }
    }

    func markDelivered() { changed.forEach { $0.saved = $0.layout } }

    /// Everything noted down in a document, to be read without it.
    static func report(_ paper: Paper, name: String) -> String {
        let bundle = AppLocale.bundle
        var lines = [name, ""]
        for (page, notes) in Dictionary(grouping: paper.layout.notes.filter { !$0.isLink }, by: \.page).sorted(by: { $0.key < $1.key }) {
            lines.append(String(localized: "Page \(page)", bundle: bundle))
            for note in notes {
                let marked = paper.text(under: note), words = note.words.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !marked.isEmpty || !words.isEmpty else { continue }
                lines.append("- " + String(localized: note.title, bundle: bundle) + (marked.isEmpty ? "" : ": “\(marked)”"))
                if !words.isEmpty { lines.append("  " + words.replacingOccurrences(of: "\n", with: "\n  ")) }
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}

extension Reading.Paper {
    /// The words a note marks.
    func text(under note: Note) -> String {
        guard let page = document.page(at: note.page - 1), let quads = note.quads else { return "" }
        // Half of the letters' height, or the lines above and below come along.
        let parts = quads.compactMap { page.selection(for: $0.bounds.insetBy(dx: 1, dy: $0.bounds.height * 0.3))?.string }
        return MacFault.mended(parts.joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ").precomposedStringWithCanonicalMapping)
    }
}

extension Note {
    var isLink: Bool { if case .link = kind { true } else { false } }
    var quads: [Quad]? {
        switch kind {
        case .highlight(let quads), .underline(let quads), .strike(let quads): quads
        default: nil
        }
    }

    var title: String.LocalizationValue {
        switch kind {
        case .highlight: "Highlight"
        case .underline: "Underline"
        case .strike: "Strike out"
        case .sticker: "Note"
        case .text: "Write"
        case .ink: "Drawing"
        case .box: "Rectangle"
        case .oval: "Oval"
        case .line(_, _, let isArrow): isArrow ? "Arrow" : "Line"
        case .stamp, .picture: "Stamp"
        case .link: "Link"
        case .other(let name): name == "Stamp" ? "Stamp" : "Something else"
        }
    }

    var symbol: String {
        switch kind {
        case .highlight: "highlighter"
        case .underline: "underline"
        case .strike: "strikethrough"
        case .sticker: "note.text"
        case .text: "textformat"
        case .ink: "scribble"
        case .box: "rectangle"
        case .oval: "oval"
        case .line(_, _, let isArrow): isArrow ? "arrow.up.right" : "line.diagonal"
        case .stamp, .picture: "seal"
        case .link: "link"
        case .other(let name): name == "Stamp" ? "seal" : name == "FileAttachment" ? "paperclip" : "square.dashed"
        }
    }
}

/// What the pointer does on a page.
enum Tool: String, CaseIterable, Identifiable {
    case choose, highlight, underline, strike, sticker, text, pen, box, oval, line, arrow, stamp, link

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .choose: "Read and choose"
        case .highlight: "Highlight"
        case .underline: "Underline"
        case .strike: "Strike out"
        case .sticker: "Note"
        case .text: "Write"
        case .pen: "Pen"
        case .box: "Rectangle"
        case .oval: "Oval"
        case .line: "Line"
        case .arrow: "Arrow"
        case .stamp: "Stamp"
        case .link: "Link"
        }
    }

    var symbol: String {
        switch self {
        case .choose: "cursorarrow"
        case .highlight: "highlighter"
        case .underline: "underline"
        case .strike: "strikethrough"
        case .sticker: "note.text"
        case .text: "textformat"
        case .pen: "scribble"
        case .box: "rectangle"
        case .oval: "oval"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        case .stamp: "seal"
        case .link: "link"
        }
    }

    static let shapes: [Tool] = [.box, .oval, .line, .arrow]
    var marksWords: Bool { [.highlight, .underline, .strike].contains(self) }
}
