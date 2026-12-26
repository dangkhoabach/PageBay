import AppKit
import PageBayCore
import PDFKit

/// A page that draws the notes laid on it along with itself, by the painter of
/// the result: a layer of their own would cover the words under a highlight.
final class NotedPage: PDFPage, @unchecked Sendable {
    struct Laid: Sendable { let note: Note, image: CGImage? }
    /// PDFKit makes the pages in a way that skips the first values given here,
    /// so what is kept has to be sound as bare zeroes: an optional is.
    private var laid: [Laid]?
    private static let lock = NSLock()

    /// PDFKit draws pages wherever it likes, not only on the main thread.
    var notes: [Laid] {
        get { Self.lock.withLock { laid ?? [] } }
        set { Self.lock.withLock { laid = newValue } }
    }
    override func draw(with box: PDFDisplayBox, to context: CGContext) {
        super.draw(with: box, to: context)
        let notes = notes
        guard !notes.isEmpty else { return }
        context.saveGState()
        transform(context, for: box)
        for item in notes { NotePainter.draw(item.note, image: item.image, in: context) }
        context.restoreGState()
    }
}

private final class PageMaker: NSObject, PDFDocumentDelegate, Sendable {
    static let shared = PageMaker()
    func classForPage() -> AnyClass { NotedPage.self }
}

extension PDFDocument {
    /// With pages that can carry notes. Before any of them is asked for.
    func takeNotes() { delegate = PageMaker.shared }
}

/// A document to scroll through, and to mark with the tool in hand.
final class ReaderView: PDFView {
    let overlay = ReaderOverlay()
    private let links = LinkKeeper()
    fileprivate let work: Reading
    private let stage: Stage
    private var paper: Reading.Paper?
    /// Notes laid on the pages here, and those the file brought along.
    private var laid: [Int: [Note]] = [:]
    private var own: [String: PDFAnnotation] = [:]
    private var hasOwn = false
    private var away: Set<String> = []
    private var images: [String: CGImage] = [:]
    var settings = NoteSettings()

    fileprivate enum Grip {
        case whole(Note, from: CGPoint)
        case corner(Note, fixed: CGPoint)
        case end(Note, isStart: Bool)
        /// A new one, pulled open.
        case new(from: CGPoint)
        case stroke([CGPoint])
        /// Words are being chosen, to be marked when the button is let go.
        case words
        /// Nothing yet: maybe a click on a note or a link.
        case click(Note, at: CGPoint)
    }
    private var grip: Grip?
    private var gripPage: PDFPage?
    fileprivate var draft: Note? { didSet { if draft != oldValue { overlay.needsDisplay = true } } }
    /// Just laid down: shown over the page until the page itself shows it.
    fileprivate var settling: Note? { didSet { if settling != oldValue { overlay.needsDisplay = true } } }

    init(work: Reading = .shared, stage: Stage = .shared) {
        (self.work, self.stage) = (work, stage)
        super.init(frame: .zero)
        overlay.reader = self
        autoScales = true
        displaysPageBreaks = true
        pageShadowsEnabled = true
        backgroundColor = Theme.windowColor
        delegate = links
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(turned), name: .PDFViewPageChanged, object: self)
        center.addObserver(self, selector: #selector(moved), name: .PDFViewScaleChanged, object: self)
        center.addObserver(self, selector: #selector(moved), name: .PDFViewDisplayModeChanged, object: self)
        center.addObserver(self, selector: #selector(pagesChanged), name: .PDFViewVisiblePagesChanged, object: self)
    }

    required init?(coder: NSCoder) { nil }

    // MARK: - What is shown

    func show(_ new: Reading.Paper, tool: Tool, mode: PDFDisplayMode) {
        if displayMode != mode { displayMode = mode }
        if paper !== new {
            overlay.commit()
            (paper, laid, own, hasOwn, away, draft, grip) = (new, [:], [:], false, [], nil, nil)
            document = new.document
            if let scroll = documentView?.enclosingScrollView?.contentView {
                scroll.postsBoundsChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: scroll)
            }
            autoScales = true
        }
        if let page = document?.page(at: stage.page - 1), currentPage !== page { go(to: page) }
        lay(new)
        overlay.needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    private func page(_ number: Int) -> PDFPage? { document?.page(at: number - 1) }
    private func number(_ page: PDFPage) -> Int { (document?.index(for: page) ?? 0) + 1 }

    /// Lays the notes on the pages. One the file brought along is drawn by the
    /// system until it is changed.
    private func lay(_ paper: Reading.Paper) {
        guard let original = paper.original else { return }
        if !hasOwn {
            hasOwn = true
            for (number, notes) in Dictionary(grouping: original.notes, by: \.page) {
                var left = page(number)?.annotations.filter { !["Popup", "Widget"].contains($0.type ?? "") } ?? []
                for note in notes {
                    guard let index = left.firstIndex(where: { abs($0.bounds.minX - note.bounds.minX) + abs($0.bounds.minY - note.bounds.minY) < 6 && $0.type == note.type }) else { continue }
                    own[note.id] = left.remove(at: index)
                }
            }
        }
        let known = Dictionary(uniqueKeysWithValues: original.notes.map { ($0.id, $0) }), now = Dictionary(uniqueKeysWithValues: paper.layout.notes.map { ($0.id, $0) })
        var hasChanged = false
        let new = Dictionary(grouping: paper.layout.notes.filter { known[$0.id] != $0 && !away.contains($0.id) && !$0.isLink }, by: \.page)
        for number in Set(new.keys).union(laid.keys) where new[number] != laid[number] {
            (page(number) as? NotedPage)?.notes = (new[number] ?? []).map { .init(note: $0, image: image(of: $0)) }
            hasChanged = true
        }
        laid = new
        for (id, annotation) in own {
            let isShown = now[id] == known[id] && !away.contains(id)
            if annotation.shouldDisplay != isShown {
                annotation.shouldDisplay = isShown
                annotation.shouldPrint = isShown
                hasChanged = true
            }
        }
        // Asked of the view as a whole; PDFKit keeps its pictures of the pages
        // whatever else is said to have changed.
        if hasChanged { needsDisplay = true }
    }

    // MARK: - What was searched for

    private var found: [Int: [NSRange]] = [:]
    private var front: DocumentSearch.Match?

    func show(matches: [DocumentSearch.Match], current: DocumentSearch.Match?) {
        guard (matches.isEmpty ? 0 : matches.count) != found.values.reduce(0, { $0 + $1.count }) || current != front else { return }
        found = Dictionary(grouping: matches, by: \.page).mapValues { $0.map(\.range) }
        let isNew = current != front
        front = current
        if isNew, let current, let page = page(current.page), let selection = page.selection(for: current.range) { go(to: selection.bounds(for: page).insetBy(dx: -20, dy: -90), on: page) }
        light()
    }

    /// Only on the pages in sight: a document can be full of them.
    private func light() {
        let selections = visiblePages.flatMap { page in
            (found[number(page)] ?? []).compactMap { range -> PDFSelection? in
                let selection = page.selection(for: range)
                selection?.color = front?.page == number(page) && front?.range == range ? .systemOrange : NSColor(srgbRed: 1, green: 0.86, blue: 0.27, alpha: 1)
                return selection
            }
        }
        if !selections.isEmpty || highlightedSelections?.isEmpty == false { highlightedSelections = selections }
    }

    func image(of note: Note) -> CGImage? {
        guard case .picture(let path) = note.kind else { return nil }
        if images[path] == nil { images[path] = MarkPicture.open(path, isCutOut: false) }
        return images[path]
    }

    @objc private func turned() {
        guard let currentPage else { return }
        let page = number(currentPage)
        // Not while SwiftUI is at work on the change that brought us here.
        DispatchQueue.main.async { [self] in if stage.page != page, paper?.id == stage.entry?.id { stage.turn(to: page) } }
    }

    @objc private func moved() { overlay.follow() }

    /// Boxes of a form are filled in on their own page, where the result knows
    /// of it.
    @objc private func pagesChanged() {
        light()
        for page in visiblePages { for box in page.annotations where box.type == "Widget" && !box.isReadOnly { box.isReadOnly = true } }
    }

    // MARK: - Finding what is under the pointer

    private func place(_ event: NSEvent) -> (page: PDFPage, point: CGPoint)? {
        let point = convert(event.locationInWindow, from: nil)
        return page(for: point, nearest: false).map { ($0, convert(point, to: $0)) }
    }

    private func note(at point: CGPoint, on page: PDFPage) -> Note? {
        let number = number(page), reach = 4 / max(0.2, scaleFactor)
        return paper?.layout.notes.last { $0.page == number && $0.isHit(at: point, reach: reach) && !$0.isLink } ?? paper?.layout.notes.last { $0.page == number && $0.isLink && $0.frame.contains(point) }
    }

    // MARK: - The mouse

    override func mouseDown(with event: NSEvent) {
        overlay.commit()
        window?.makeFirstResponder(self)
        guard paper?.original != nil, let (page, point) = place(event) else { return super.mouseDown(with: event) }
        gripPage = page
        if let chosen = work.note(work.chosen), chosen.page == number(page), let grip = overlay.grip(at: convert(event.locationInWindow, from: nil), of: chosen) {
            self.grip = grip
            return
        }
        switch work.tool {
        case .choose:
            guard let note = note(at: point, on: page) else {
                work.chosen = nil
                return super.mouseDown(with: event)
            }
            if note.isLink { grip = .click(note, at: point) } else if note.canMove {
                work.chosen = note.id
                if event.clickCount == 2, case .text = note.kind { return write(note) }
                grip = .whole(note, from: point)
            } else {
                // Words under a highlight can still be chosen.
                grip = .click(note, at: point)
                work.chosen = nil
                super.mouseDown(with: event)
                if NSEvent.pressedMouseButtons & 1 == 0 { mouseUp(with: event) }
            }
        case .highlight, .underline, .strike:
            if page.numberOfCharacters > 0 {
                grip = .words
                super.mouseDown(with: event)
                if NSEvent.pressedMouseButtons & 1 == 0 { mouseUp(with: event) }
            } else { grip = .new(from: point) }
        case .sticker:
            let size = NotePainter.stickerSize
            finish(Note(page: number(page), kind: .sticker, frame: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), turn: page.turn, ink: settings.highlight))
            grip = nil
        case .text:
            if let note = note(at: point, on: page), case .text = note.kind { return write(note) }
            write(Note(page: number(page), kind: .text(font: settings.font, size: settings.textSize), frame: upright(NotePainter.room(for: "", font: settings.font, size: settings.textSize), at: point, on: page), turn: page.turn, ink: settings.textInk))
        case .stamp:
            if let note = work.stamp?.note(page: number(page), turn: page.turn, near: point, image: image) { finish(note) }
        case .pen: grip = .stroke([point])
        case .link:
            if let note = note(at: point, on: page), note.isLink {
                work.chosen = note.id
                grip = .whole(note, from: point)
            } else {
                work.chosen = nil
                grip = .new(from: point)
            }
        case .box, .oval, .line, .arrow: grip = .new(from: point)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let grip, let page = gripPage else { return super.mouseDragged(with: event) }
        let point = convert(convert(event.locationInWindow, from: nil), to: page), isStraight = event.modifierFlags.contains(.shift)
        switch grip {
        case .words, .click(_, _):
            if case .click(let note, _) = grip, note.isLink { return }
            super.mouseDragged(with: event)
        case .whole(var note, let start):
            hide(note)
            note.move(by: CGVector(dx: point.x - start.x, dy: point.y - start.y))
            draft = note
        case .corner(var note, let fixed):
            hide(note)
            let old = note.bounds
            var size = CGSize(width: max(6, abs(point.x - fixed.x)), height: max(6, abs(point.y - fixed.y)))
            if note.keepsShape || isStraight {
                let scale = max(size.width / max(1, old.width), size.height / max(1, old.height))
                size = CGSize(width: old.width * scale, height: old.height * scale)
            }
            note.fit(into: CGRect(x: point.x < fixed.x ? fixed.x - size.width : fixed.x, y: point.y < fixed.y ? fixed.y - size.height : fixed.y, width: size.width, height: size.height))
            draft = note
        case .end(var note, let isStart):
            hide(note)
            if case .line(let from, let to, let isArrow) = note.kind {
                let other = isStart ? to : from, new = isStraight ? Self.straightened(point, from: other) : point
                note.kind = .line(from: isStart ? new : from, to: isStart ? to : new, isArrow: isArrow)
            }
            draft = note
        case .new(let start): draft = pulled(from: start, to: isStraight ? Self.straightened(point, from: start, isBox: work.tool != .line && work.tool != .arrow) : point, on: page)
        case .stroke(var points):
            if isStraight { points = [points[0], point] } else if let last = points.last, hypot(last.x - point.x, last.y - point.y) > 1 / max(0.5, scaleFactor) { points.append(point) }
            self.grip = .stroke(points)
            draft = Note(page: number(page), kind: .ink([points]), turn: page.turn, ink: settings.penInk, width: settings.penWidth)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let grip, let page = gripPage else { return super.mouseUp(with: event) }
        let draft = draft
        defer { (self.grip, gripPage, self.draft, away) = (nil, nil, nil, []) ; if let paper { lay(paper) } }
        if let draft, draft.quads == nil {
            settling = draft
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in if self?.settling == draft { self?.settling = nil } }
        }
        let point = convert(convert(event.locationInWindow, from: nil), to: page)
        switch grip {
        case .words:
            super.mouseUp(with: event)
            markSelection(work.tool)
        case .click(let note, let start):
            guard hypot(point.x - start.x, point.y - start.y) * scaleFactor < 3 else { return note.isLink ? () : super.mouseUp(with: event) }
            if note.isLink { follow(note) } else {
                super.mouseUp(with: event)
                clearSelection()
                work.chosen = note.id
            }
        case .whole, .corner, .end: if let draft { work.put(draft) }
        case .new:
            guard let draft, draft.bounds.width + draft.bounds.height > 6 else { return }
            finish(draft)
        case .stroke(let points): work.stroke(draft ?? Note(page: number(page), kind: .ink([points]), turn: page.turn, ink: settings.penInk, width: settings.penWidth))
        }
    }

    private func hide(_ note: Note) {
        guard away.insert(note.id).inserted, let paper else { return }
        lay(paper)
    }

    private static func straightened(_ point: CGPoint, from start: CGPoint, isBox: Bool = false) -> CGPoint {
        let (x, y) = (point.x - start.x, point.y - start.y), length = max(abs(x), abs(y))
        if isBox { return CGPoint(x: start.x + (x < 0 ? -length : length), y: start.y + (y < 0 ? -length : length)) }
        let angle = (atan2(y, x) / (.pi / 4)).rounded() * .pi / 4, far = hypot(x, y)
        return CGPoint(x: start.x + cos(angle) * far, y: start.y + sin(angle) * far)
    }

    private func pulled(from start: CGPoint, to point: CGPoint, on page: PDFPage) -> Note {
        let box = CGRect(x: min(start.x, point.x), y: min(start.y, point.y), width: abs(point.x - start.x), height: abs(point.y - start.y)), quad = Note.Quad(box, turn: page.turn)
        let kind: Note.Kind = switch work.tool {
        case .highlight: .highlight([quad])
        case .underline: .underline([quad])
        case .strike: .strike([quad])
        case .oval: .oval
        case .line, .arrow: .line(from: start, to: point, isArrow: work.tool == .arrow)
        case .link: .link(.web(""))
        default: .box
        }
        return Note(page: number(page), kind: kind, frame: box, turn: page.turn, ink: settings.ink(for: work.tool), width: settings.shapeWidth)
    }

    /// Lays it down, and leaves it in hand to be written on or moved.
    private func finish(_ note: Note) {
        work.put(note)
        guard !work.tool.marksWords else { return }
        if work.tool != .link { work.tool = .choose }
        work.chosen = note.id
    }

    /// The words that are chosen, on every page they are on.
    func markSelection(_ tool: Tool) {
        guard let selection = currentSelection, tool.marksWords, selection.string?.contains(where: { !$0.isWhitespace }) == true else { return }
        var quads: [(page: PDFPage, quads: [Note.Quad])] = []
        for line in selection.selectionsByLine() where line.string?.contains(where: { !$0.isWhitespace }) == true {
            for page in line.pages {
                let box = line.bounds(for: page)
                guard box.width > 0.5, box.height > 0.5 else { continue }
                if let index = quads.firstIndex(where: { $0.page === page }) { quads[index].quads.append(.init(box, turn: page.turn)) } else { quads.append((page, [.init(box, turn: page.turn)])) }
            }
        }
        work.put(all: quads.map { page, quads in
            Note(page: number(page), kind: tool == .highlight ? .highlight(quads) : tool == .underline ? .underline(quads) : .strike(quads), turn: page.turn, ink: settings.ink(for: tool))
        })
        clearSelection()
    }

    // MARK: - Links

    func follow(_ note: Note) {
        guard case .link(let target) = note.kind else { return }
        switch target {
        case .page(let number, let top):
            guard let page = page(number) else { return }
            go(to: PDFDestination(page: page, at: CGPoint(x: kPDFDestinationUnspecifiedValue, y: top.map { CGFloat($0) } ?? kPDFDestinationUnspecifiedValue)))
        case .web(let address): Self.open(address)
        }
    }

    /// A document may name any program or file; only addresses are followed.
    static func open(_ address: String) {
        guard let url = URL(string: address), ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return NSSound.beep() }
        NSWorkspace.shared.open(url)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        var words: String?
        if let (page, point) = place(event), let note = note(at: point, on: page) {
            switch note.kind {
            case .link(.web(let address)): words = address
            case .link(.page(let number, _)): words = String(localized: "Page \(number)", bundle: AppLocale.bundle)
            default: words = note.words.isEmpty ? nil : note.words
            }
        }
        if toolTip != words { toolTip = words }
    }

    override func setCursorFor(_ area: PDFAreaOfInterest) {
        switch work.tool {
        case .choose: super.setCursorFor(area)
        case .highlight, .underline, .strike, .text: NSCursor.iBeam.set()
        default: NSCursor.crosshair.set()
        }
    }

    // MARK: - Writing on the page

    /// A box that reads upright, whose upper left corner is at the point.
    private func upright(_ size: CGSize, at point: CGPoint, on page: PDFPage) -> CGRect {
        switch page.turn {
        case 90: CGRect(x: point.x, y: point.y, width: size.height, height: size.width)
        case 180: CGRect(x: point.x - size.width, y: point.y, width: size.width, height: size.height)
        case 270: CGRect(x: point.x - size.height, y: point.y - size.width, width: size.height, height: size.width)
        default: CGRect(x: point.x, y: point.y - size.height, width: size.width, height: size.height)
        }
    }

    func write(_ note: Note) {
        guard let page = page(note.page) else { return }
        work.chosen = nil
        hide(note)
        overlay.write(note, on: page) { [weak self] new in
            guard let self else { return }
            away = []
            if let new, !new.words.allSatisfy(\.isWhitespace) { finish(new) } else if new != nil { work.remove([note.id]) }
            if let paper { lay(paper) }
        }
    }

    /// The box its words need, from the corner where they begin.
    func fitted(_ note: Note) -> Note {
        guard case .text(let font, let size) = note.kind, let page = page(note.page) else { return note }
        var new = note
        let corner = switch note.turn {
        case 90: CGPoint(x: note.frame.minX, y: note.frame.minY)
        case 180: CGPoint(x: note.frame.maxX, y: note.frame.minY)
        case 270: CGPoint(x: note.frame.maxX, y: note.frame.maxY)
        default: CGPoint(x: note.frame.minX, y: note.frame.maxY)
        }
        let box = page.bounds(for: .cropBox), room = switch note.turn {
        case 90: box.maxY - corner.y
        case 180: corner.x - box.minX
        case 270: corner.y - box.minY
        default: box.maxX - corner.x
        }
        new.frame = upright(NotePainter.room(for: note.words, font: font, size: size, width: max(40, room - 6)), at: corner, on: page)
        return new
    }

    // MARK: - Keys

    override func keyDown(with event: NSEvent) {
        guard var note = work.note(work.chosen) else {
            if event.keyCode == 53, work.tool != .choose { return work.tool = .choose }
            return super.keyDown(with: event)
        }
        let length = event.modifierFlags.contains(.shift) ? 10.0 : 1.0
        let step: CGVector? = switch event.specialKey {
        case .leftArrow: CGVector(dx: -length, dy: 0)
        case .rightArrow: CGVector(dx: length, dy: 0)
        case .upArrow: CGVector(dx: 0, dy: length)
        case .downArrow: CGVector(dx: 0, dy: -length)
        default: nil
        }
        if event.keyCode == 53 { work.chosen = nil } else if event.specialKey == .delete || event.specialKey == .deleteForward || event.specialKey == .backspace {
            work.remove([note.id])
        } else if let step, note.canMove {
            let angle = Double(note.turn) * .pi / 180
            note.move(by: CGVector(dx: step.dx * cos(angle) - step.dy * sin(angle), dy: step.dx * sin(angle) + step.dy * cos(angle)))
            work.put(note)
        } else { super.keyDown(with: event) }
    }

    override func copy(_ sender: Any?) {
        super.copy(sender)
        let board = NSPasteboard.general
        guard let text = board.string(forType: .string), case let mended = MacFault.mended(text), mended != text else { return }
        board.clearContents()
        board.setString(mended, forType: .string)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        if let (page, point) = place(event), let note = note(at: point, on: page) {
            work.chosen = note.id
            let menu = NSMenu(), bundle = AppLocale.bundle
            if note.isLink { menu.addItem(PageMenu.Item(String(localized: "Follow the Link", bundle: bundle)) { [weak self] in self?.follow(note) }) }
            menu.addItem(PageMenu.Item(String(localized: "Delete", bundle: bundle)) { [work] in work.remove([note.id]) })
            return menu
        }
        let menu = super.menu(for: event)
        guard currentSelection?.string?.isEmpty == false else { return menu }
        let tools: [(Tool, String.LocalizationValue)] = [(.highlight, "Highlight"), (.underline, "Underline"), (.strike, "Strike out")]
        for (index, tool) in tools.enumerated() {
            menu?.insertItem(PageMenu.Item(String(localized: tool.1, bundle: AppLocale.bundle)) { [weak self] in self?.markSelection(tool.0) }, at: index)
        }
        menu?.insertItem(.separator(), at: 3)
        return menu
    }

    /// So that a note in the list can be seen where it is.
    func reveal(_ note: Note) {
        guard let page = page(note.page) else { return }
        go(to: note.bounds.insetBy(dx: -20, dy: -80), on: page)
        overlay.needsDisplay = true
    }
}

/// Not the view itself: PDFView would ask its delegate, and so itself, for ever.
@MainActor
private final class LinkKeeper: NSObject, @MainActor PDFViewDelegate {
    func pdfViewWillClick(onLink sender: PDFView, with url: URL) { ReaderView.open(url.absoluteString) }
}

extension PDFPage {
    var turn: Int { (rotation % 360 + 360) % 360 }
}

extension Note {
    fileprivate var type: String {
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

    fileprivate var keepsShape: Bool {
        switch kind {
        case .stamp, .picture, .other: true
        default: false
        }
    }

    fileprivate func isHit(at point: CGPoint, reach: Double) -> Bool {
        guard bounds.insetBy(dx: -reach, dy: -reach).contains(point) else { return false }
        func isNear(_ a: CGPoint, _ b: CGPoint) -> Bool {
            let (x, y) = (b.x - a.x, b.y - a.y), square = x * x + y * y, along = square == 0 ? 0 : min(1, max(0, ((point.x - a.x) * x + (point.y - a.y) * y) / square))
            return hypot(point.x - a.x - along * x, point.y - a.y - along * y) < width / 2 + reach
        }
        switch kind {
        case .highlight(let quads), .underline(let quads), .strike(let quads): return quads.contains { $0.bounds.insetBy(dx: -1, dy: -1).contains(point) }
        case .line(let from, let to, _): return isNear(from, to)
        case .ink(let strokes): return strokes.contains { stroke in stroke.count == 1 ? isNear(stroke[0], stroke[0]) : zip(stroke, stroke.dropFirst()).contains { isNear($0, $1) } }
        // An empty frame can be looked through.
        case .box, .oval: return fill != nil || !frame.insetBy(dx: width + reach, dy: width + reach).contains(point)
        default: return true
        }
    }
}

// MARK: - Over the pages

/// What belongs to the note in hand, over the pages: its edge, its handles,
/// and the words being written.
final class ReaderOverlay: NSView {
    weak var reader: ReaderView?
    private var writer: (view: Writer, note: Note, page: PDFPage, done: (Note?) -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        let view = super.hitTest(point)
        return view === self ? nil : view
    }

    /// The pages have moved under it.
    func follow() {
        guard writer != nil || reader?.draft != nil || reader?.settling != nil || reader?.work.chosen != nil else { return }
        needsDisplay = true
        arrange()
    }

    private func way(from page: PDFPage) -> CGAffineTransform? {
        guard let reader else { return nil }
        func place(_ x: Double, _ y: Double) -> CGPoint { convert(reader.convert(CGPoint(x: x, y: y), from: page), from: reader) }
        let zero = place(0, 0), right = place(100, 0), up = place(0, 100)
        return CGAffineTransform(a: (right.x - zero.x) / 100, b: (right.y - zero.y) / 100, c: (up.x - zero.x) / 100, d: (up.y - zero.y) / 100, tx: zero.x, ty: zero.y)
    }

    private var chosen: (note: Note, page: PDFPage)? {
        guard let reader, let note = reader.draft ?? reader.work.note(reader.work.chosen), let page = reader.document?.page(at: note.page - 1) else { return nil }
        return (note, page)
    }

    override func draw(_ rect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        for note in [reader?.settling, reader?.draft].compactMap(\.self) { lay(note, in: context) }
        guard let (note, page) = chosen, let way = way(from: page) else { return }
        let color = NSColor(srgbRed: 0.21, green: 0.33, blue: 0.54, alpha: 1)
        color.setStroke()
        if case .line = note.kind {} else if reader?.draft == nil || note.canMove {
            let edge = NSBezierPath(rect: note.bounds.applying(way).insetBy(dx: -2, dy: -2))
            edge.lineWidth = 1
            edge.setLineDash([4, 3], count: 2, phase: 0)
            edge.stroke()
        }
        for point in handles(of: note) {
            let place = point.applying(way), dot = NSBezierPath(ovalIn: NSRect(x: place.x - 4.5, y: place.y - 4.5, width: 9, height: 9))
            NSColor.white.setFill()
            dot.fill()
            dot.lineWidth = 1.5
            dot.stroke()
        }
    }

    /// A link has no look of its own, and ink laid over a page from here would
    /// cover its words.
    private func lay(_ note: Note, in context: CGContext) {
        guard !note.isLink, let page = reader?.document?.page(at: note.page - 1), let way = way(from: page) else { return }
        context.saveGState()
        context.concatenate(way)
        if case .highlight = note.kind { context.setAlpha(0.45) }
        NotePainter.draw(note, image: reader?.image(of: note), in: context)
        context.restoreGState()
    }

    private func handles(of note: Note) -> [CGPoint] {
        if case .line(let from, let to, _) = note.kind { return [from, to] }
        guard note.canGrow else { return [] }
        let box = note.bounds
        return [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)]
    }

    /// For a point of the reader on one of the handles.
    fileprivate func grip(at point: CGPoint, of note: Note) -> ReaderView.Grip? {
        guard let reader, let page = reader.document?.page(at: note.page - 1) else { return nil }
        let handles = handles(of: note)
        guard let index = handles.map({ reader.convert($0, from: page) }).firstIndex(where: { hypot($0.x - point.x, $0.y - point.y) < 9 }) else { return nil }
        if case .line = note.kind { return .end(note, isStart: index == 0) }
        return .corner(note, fixed: handles[(index + 2) % 4])
    }

    // MARK: - Writing

    final class Writer: NSTextView {
        var onEnd: () -> Void = {}
        override func cancelOperation(_ sender: Any?) { onEnd() }
        override func keyDown(with event: NSEvent) {
            // ⌘↩ is done, ↩ alone another line.
            if event.keyCode == 36, event.modifierFlags.contains(.command) { onEnd() } else { super.keyDown(with: event) }
        }
    }

    func write(_ note: Note, on page: PDFPage, done: @escaping (Note?) -> Void) {
        commit()
        let view = Writer(frame: .zero)
        view.isRichText = false
        view.allowsUndo = true
        view.drawsBackground = true
        view.backgroundColor = note.fill.map { NSColor(srgbRed: $0[0], green: $0[1], blue: $0[2], alpha: 1) } ?? NSColor.white.withAlphaComponent(0.85)
        view.textColor = NSColor(srgbRed: note.ink[0], green: note.ink[1], blue: note.ink[2], alpha: 1)
        view.insertionPointColor = .black
        view.textContainer?.lineFragmentPadding = 0
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isHorizontallyResizable = false
        view.string = note.words
        view.onEnd = { [weak self] in self?.commit() }
        view.setAccessibilityLabel(String(localized: "Write", bundle: AppLocale.bundle))
        view.wantsLayer = true
        view.layer?.borderWidth = 1
        view.layer?.borderColor = NSColor(srgbRed: 0.43, green: 0.56, blue: 0.77, alpha: 1).cgColor
        addSubview(view)
        writer = (view, note, page, done)
        NotificationCenter.default.addObserver(self, selector: #selector(typed), name: NSText.didChangeNotification, object: view)
        arrange()
        window?.makeFirstResponder(view)
        view.selectAll(nil)
    }

    @objc private func typed() {
        guard let writer, let reader else { return }
        var note = writer.note
        note.words = writer.view.string
        self.writer?.note = reader.fitted(note)
        arrange()
    }

    private func arrange() {
        guard let writer, let reader, let way = way(from: writer.page), case .text(let font, let size) = writer.note.kind else { return }
        let box = writer.note.frame.applying(way), scale = reader.scaleFactor
        writer.view.font = NSFont(name: Typeface(name: font, isBold: false, isItalic: false).name, size: size * scale) ?? .systemFont(ofSize: size * scale)
        writer.view.textContainerInset = NSSize(width: 3 * scale, height: 3 * scale)
        writer.view.frame = NSRect(x: box.minX, y: box.minY, width: max(box.width, 60), height: box.height)
    }

    /// Puts what was written on the page.
    func commit() {
        guard let writer else { return }
        self.writer = nil
        NotificationCenter.default.removeObserver(self, name: NSText.didChangeNotification, object: writer.view)
        var note = writer.note
        note.words = writer.view.string
        writer.view.removeFromSuperview()
        writer.done(note)
    }

    var isWriting: Bool { writer != nil }
}

/// The reader with what lies over it.
final class ReaderBox: NSView {
    let reader = ReaderView()

    init() {
        super.init(frame: .zero)
        for view in [reader, reader.overlay] {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        reader.overlay.wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    /// White paper turns dark grey and black words light grey; colours keep
    /// their hue.
    private static let night: [CIFilter] = {
        // In linear light: paper of 0.13 and words of 0.88 as one sees them.
        let light = 0.75, change = 0.0153 - light
        return [
            CIFilter(name: "CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: change, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: change, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: change, w: 0),
                "inputBiasVector": CIVector(x: light, y: light, z: light, w: 0),
            ])!,
            CIFilter(name: "CIHueAdjust", parameters: [kCIInputAngleKey: Double.pi])!,
        ]
    }()

    var isNight = false {
        didSet {
            guard isNight != oldValue else { return }
            wantsLayer = true
            layerUsesCoreImageFilters = true
            contentFilters = isNight ? Self.night : []
            // What lies around the pages goes through the same filters.
            reader.backgroundColor = isNight ? NSColor(white: 0.994, alpha: 1) : Theme.windowColor
        }
    }
}
