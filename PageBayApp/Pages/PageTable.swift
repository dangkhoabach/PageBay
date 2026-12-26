import Foundation
import Observation
import PageBayCore

/// The pages of a few files laid out side by side, to be put in order, turned
/// and taken out before anything is saved. Every step can be undone.
@MainActor
@Observable
final class PageTable {
    static let shared = PageTable()
    /// The pictures about to become a PDF, a page each.
    static let pictures = PageTable(takesDocuments: false)

    struct File: Identifiable, Equatable {
        let id: UUID
        var source: Source
        var pageCount: Int
        var isSigned = false
        var name: String { URL(fileURLWithPath: source.path).lastPathComponent }
    }

    struct Page: Identifiable, Equatable {
        var id: UUID
        let file: UUID
        /// In its file, from 1.
        let number: Int
        var turn = 0
        /// What is left once its margins were cut: shares of the upright page
        /// before that turn, from the lower left.
        var crop: CGRect?
        /// An empty page of this size, from no file at all.
        var blank: CGSize?
        /// Exactly as its file has it.
        var isAsItCame: Bool { turn == 0 && crop == nil && blank == nil }
    }

    private struct Layout: Equatable {
        var files: [File] = []
        var pages: [Page] = []
        /// Whether the user has put it in an order of their own.
        var isArranged = false
    }

    struct Problem: Identifiable, Equatable {
        let id = UUID()
        let url: URL
        let failure: Failure
        var needsPassword: Bool { [.needsPassword, .wrongPassword].contains(failure.code) }
    }

    private var layout = Layout()
    private var past: [Layout] = []
    private var future: [Layout] = []
    private(set) var selection: Set<UUID> = []
    private(set) var isOpening = false
    /// Files that could not be laid out, one after the other.
    private(set) var problems: [Problem] = []

    /// The order as it was last saved, or empty.
    private var saved: [Page] = []
    private let takesDocuments: Bool

    init(takesDocuments: Bool = true) { self.takesDocuments = takesDocuments }

    /// Whether quitting now would lose more than a list of files.
    var hasUnsavedOrder: Bool { layout.isArranged && !pages.isEmpty && pages != saved }
    var files: [File] { layout.files }
    var pages: [Page] { layout.pages }
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    /// In the order they lie on the table.
    var chosen: [Page] { pages.filter { selection.contains($0.id) } }

    func file(of page: Page) -> File? { files.first { $0.id == page.file } }

    // MARK: - Files

    /// The files' pages go before the given one, or to the end.
    func add(_ urls: [URL], password: String? = nil, before target: UUID? = nil) async {
        isOpening = true
        defer { isOpening = false }
        var new = layout
        for url in urls where accepted(url).isEmpty { problems.append(Problem(url: url, failure: Failure(.unsupported))) }
        for url in urls.flatMap(accepted) {
            let source = Source(path: url.path, password: password)
            do {
                let facts = try await Thumbnails.shared.open(source)
                let file = File(id: UUID(), source: source, pageCount: facts.pageCount, isSigned: facts.isSigned)
                new.files.append(file)
                new.pages += (1...file.pageCount).map { Page(id: UUID(), file: file.id, number: $0) }
            } catch {
                problems.append(Problem(url: url, failure: error as? Failure ?? Failure(.damaged)))
            }
        }
        // Only what was added: the table may have changed while files opened.
        let known = Set(files.map(\.id))
        let added = new.files.filter { !known.contains($0.id) }
        change { layout in
            layout.files += added
            let place = target.flatMap { target in layout.pages.firstIndex { $0.id == target } } ?? layout.pages.endIndex
            layout.pages.insert(contentsOf: new.pages.filter { page in added.contains { $0.id == page.file } }, at: place)
        }
    }

    private func accepted(_ url: URL) -> [URL] {
        FileShelf.files(in: url) { JobRunner.isPicture($0.path) || takesDocuments && FileShelf.isDocument($0) }
    }

    /// Whether pages on the table are read from this file. Written over, it
    /// would hold other pages under the same numbers.
    func holds(_ url: URL) -> Bool {
        func identity(_ url: URL) -> NSObjectProtocol? {
            (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier
        }
        guard let wanted = identity(url) else { return false }
        return files.contains { identity(URL(fileURLWithPath: $0.source.path))?.isEqual(wanted) == true }
    }

    func dismiss(_ problem: Problem) { problems.removeAll { $0.id == problem.id } }

    func removeFile(_ id: UUID) {
        change { layout in
            layout.files.removeAll { $0.id == id }
            layout.pages.removeAll { $0.file == id }
        }
    }

    func clear() {
        change { $0 = Layout() }
    }

    // MARK: - Pages

    /// Puts pages before another one, or at the end, keeping their order.
    func move(_ ids: Set<UUID>, before target: UUID?) {
        change(arranging: true) { layout in
            let moved = layout.pages.filter { ids.contains($0.id) }
            // Dropped on one of themselves: before the next page that stays.
            let from = target.flatMap { target in layout.pages.firstIndex { $0.id == target } } ?? layout.pages.endIndex
            let anchor = layout.pages[from...].first { !ids.contains($0.id) }?.id
            layout.pages.removeAll { ids.contains($0.id) }
            let place = anchor.flatMap { anchor in layout.pages.firstIndex { $0.id == anchor } } ?? layout.pages.endIndex
            layout.pages.insert(contentsOf: moved, at: place)
        }
    }

    /// One place towards the start or the end, for the keyboard.
    func nudge(_ ids: Set<UUID>, forward: Bool) {
        let places = pages.indices.filter { ids.contains(pages[$0].id) }
        guard let first = places.first, let last = places.last else { return }
        if forward {
            guard last + 1 < pages.count else { return }
            move(ids, before: last + 2 < pages.count ? pages[last + 2].id : nil)
        } else {
            guard first > 0 else { return }
            move(ids, before: pages[first - 1].id)
        }
    }

    func turn(_ ids: Set<UUID>, by angle: Int = 90) {
        change(arranging: true) { layout in
            for index in layout.pages.indices where ids.contains(layout.pages[index].id) {
                layout.pages[index].turn = (layout.pages[index].turn + angle + 360) % 360
            }
        }
    }

    /// A second one of each, right after it. The new ones are in hand then.
    func duplicate(_ ids: Set<UUID>) {
        var copies: Set<UUID> = []
        change(arranging: true) { layout in
            layout.pages = layout.pages.flatMap { page -> [Page] in
                guard ids.contains(page.id) else { return [page] }
                var copy = page
                copy.id = UUID()
                copies.insert(copy.id)
                return [page, copy]
            }
        }
        select(copies)
    }

    /// An empty page after the chosen ones, or at the end, as large as the one
    /// before it.
    func addBlank() async {
        let before = chosen.last ?? pages.last
        var size = CGSize(width: 595, height: 842)
        if let before {
            if let blank = before.blank { size = blank } else if let file = file(of: before), let real = await Thumbnails.shared.size(of: file.source, page: before.number) {
                let crop = before.crop ?? CGRect(x: 0, y: 0, width: 1, height: 1), cut = CGSize(width: real.width * crop.width, height: real.height * crop.height)
                size = before.turn % 180 == 0 ? cut : CGSize(width: cut.height, height: cut.width)
            }
        }
        let new = Page(id: UUID(), file: UUID(), number: 0, blank: CGSize(width: (size.width * 100).rounded() / 100, height: (size.height * 100).rounded() / 100))
        change(arranging: true) { layout in
            layout.pages.insert(new, at: before.flatMap { before in layout.pages.firstIndex { $0.id == before.id } }.map { $0 + 1 } ?? layout.pages.endIndex)
        }
        select([new.id])
    }

    func crop(_ ids: Set<UUID>, to box: CGRect?) {
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1), box = box.map { $0.intersection(whole) }.flatMap { $0.width > 0.995 && $0.height > 0.995 ? nil : $0 }
        change(arranging: true) { layout in
            for index in layout.pages.indices where ids.contains(layout.pages[index].id) && layout.pages[index].blank == nil { layout.pages[index].crop = box }
        }
    }

    func remove(_ ids: Set<UUID>) {
        let next = pages.lastIndex { ids.contains($0.id) }.flatMap { last in pages[last...].first { !ids.contains($0.id) }?.id }
        change(arranging: true) { $0.pages.removeAll { ids.contains($0.id) } }
        // So that Delete can go on without the mouse.
        select(next.map { [$0] } ?? [])
    }

    // MARK: - Undo

    private func change(arranging: Bool = false, _ edit: (inout Layout) -> Void) {
        var new = layout
        edit(&new)
        guard new != layout else { return }
        if arranging { new.isArranged = true }
        past.append(layout)
        future = []
        apply(new)
    }

    func undo() {
        guard let last = past.popLast() else { return }
        future.append(layout)
        apply(last)
    }

    func redo() {
        guard let next = future.popLast() else { return }
        past.append(layout)
        apply(next)
    }

    private func apply(_ new: Layout) {
        layout = new
        selection.formIntersection(new.pages.map(\.id))
    }

    // MARK: - Choosing pages

    func select(_ ids: Set<UUID>) {
        selection = ids
    }

    func selectAll() { select(Set(pages.map(\.id))) }

    // MARK: - Saving

    func markSaved() { saved = pages }

    /// The sources the pages come from and the pages in terms of them.
    func job(for pages: [Page]) -> (sources: [Source], action: Job.Action) {
        var used: [File] = []
        let picks = pages.compactMap { page -> PagePick? in
            if let blank = page.blank { return PagePick(source: 0, page: 1, turn: page.turn, blank: blank) }
            guard let file = file(of: page) else { return nil }
            if !used.contains(where: { $0.id == file.id }) { used.append(file) }
            return PagePick(source: used.firstIndex { $0.id == file.id }!, page: page.number, turn: page.turn, crop: page.crop)
        }
        // With more than one document, each has its part of the outline.
        let titles = used.map { JobRunner.isPicture($0.source.path) ? nil : ($0.name as NSString).deletingPathExtension }
        return (used.map(\.source), .assemble(pages: picks, titles: titles.count { $0 != nil } > 1 ? titles : []))
    }
}
