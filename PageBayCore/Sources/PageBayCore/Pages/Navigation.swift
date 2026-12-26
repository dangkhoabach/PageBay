import CoreGraphics
import Foundation

/// The outline of one source and the places its links lead to by name.
struct Signposts {
    struct Entry {
        var title: String
        /// Colour and weight, and an action that leads out of the document.
        var extras: [String: Any]
        /// In the source, from 1, and where on that page.
        var target: (page: Int, view: [Any])?
        var isOpen: Bool
        var kids: [Entry]
    }

    let outline: [Entry]
    fileprivate let names: [String: (page: Int, view: [Any])]
    let pageCount: Int
    var hasOutline: Bool { !outline.isEmpty }

    init(of objects: PDFObjects) {
        let numbers = Dictionary(objects.pages.enumerated().map { ($1, $0 + 1) }) { first, _ in first }
        var names: [String: (page: Int, view: [Any])] = [:]
        func place(_ item: Any?) -> (page: Int, view: [Any])? {
            var found = objects.value(item)
            if let holder = found as? [String: Any] { found = objects.value(holder["/D"]) }
            guard let list = found as? [Any], let first = list.first else { return nil }
            // Some programs write the page's number in place of the page.
            guard let page = (first as? String).flatMap({ numbers[$0] }) ?? (first as? Int).map({ $0 + 1 }), (1...max(1, objects.pages.count)).contains(page) else { return nil }
            return (page, list.dropFirst().map { objects.value($0) ?? NSNull() })
        }
        func collect(_ node: Any?, _ depth: Int) {
            guard depth < 32, let node = objects.dictionary(node) else { return }
            let pairs = objects.value(node["/Names"]) as? [Any] ?? []
            for index in stride(from: 0, to: pairs.count - 1, by: 2) {
                if let name = pairs[index] as? String, let target = place(pairs[index + 1]) { names[name] = target }
            }
            for kid in objects.value(node["/Kids"]) as? [Any] ?? [] { collect(kid, depth + 1) }
        }
        let catalog = objects.catalog
        for (name, target) in objects.dictionary(catalog["/Dests"]) ?? [:] { if let target = place(target) { names[name] = target } }
        collect(objects.dictionary(catalog["/Names"])?["/Dests"], 0)

        let known = names
        (self.names, pageCount) = (known, objects.pages.count)
        var seen: Set<String> = []
        func entries(from first: Any?, _ depth: Int) -> [Entry] {
            var found: [Entry] = [], next = first
            while depth < 32, let reference = next as? String, seen.insert(reference).inserted, let item = objects.dictionary(reference) {
                let action = objects.dictionary(item["/A"]), kind = objects.value(action?["/S"]) as? String
                let target = item["/Dest"] ?? (kind == "/GoTo" ? action?["/D"] : nil)
                var extras: [String: Any] = [:]
                for key in ["/C", "/F"] { extras[key] = item[key].flatMap(objects.value) }
                if let action, ["/URI", "/GoToR", "/Named"].contains(kind) { extras["/A"] = objects.inlined(action) }
                found.append(Entry(title: (objects.value(item["/Title"]) as? String) ?? "u:", extras: extras,
                                     target: (objects.value(target) as? String).flatMap { known[$0] } ?? place(target),
                                     isOpen: (objects.value(item["/Count"]) as? Int ?? 0) > 0, kids: entries(from: item["/First"], depth + 1)))
                next = item["/Next"]
            }
            return found
        }
        outline = entries(from: objects.dictionary(catalog["/Outlines"])?["/First"], 0)
    }

    /// The objects of an outline, and the reference to it; nil for an empty
    /// one. `page` finds a page of a source in the new file.
    static func write(_ top: [(Entry, source: Int)], from next: inout Int, into changes: inout [String: PDFObjects.Change], page: (Int, Int) -> String?) -> String? {
        func write(_ entries: [(Entry, source: Int)], under parent: String) -> [String: Any] {
            let references = entries.map { _ in
                next += 1
                return "\(next) 0 R"
            }
            var shown = 0
            for (index, item) in entries.enumerated() {
                let (entry, source) = item
                var value = entry.extras
                value["/Title"] = entry.title
                value["/Parent"] = parent
                if index > 0 { value["/Prev"] = references[index - 1] }
                if index + 1 < references.count { value["/Next"] = references[index + 1] }
                if let target = entry.target, let place = page(source, target.page) { value["/Dest"] = [place] + target.view }
                let below = write(entry.kids.map { ($0, source) }, under: references[index])
                value.merge(below) { $1 }
                let count = below["/Count"] as? Int ?? 0
                if count > 0 { value["/Count"] = entry.isOpen ? count : -count }
                shown += 1 + (entry.isOpen ? count : 0)
                changes[references[index]] = .value(value)
            }
            guard let first = references.first, let last = references.last else { return [:] }
            return ["/First": first, "/Last": last, "/Count": shown]
        }
        guard !top.isEmpty else { return nil }
        next += 1
        let root = "\(next) 0 R"
        changes[root] = .value(["/Type": "/Outlines"].merging(write(top, under: root)) { $1 })
        return root
    }

    /// The page a link leads to, from 1, and how high on it.
    func lead(of link: [String: Any], in objects: PDFObjects) -> (page: Int, top: Double?)? {
        let action = objects.dictionary(link["/A"])
        guard let item = link["/Dest"] ?? (objects.value(action?["/S"]) as? String == "/GoTo" ? action?["/D"] : nil) else { return nil }
        if let known = target(ofLink: link, in: objects) { return known.page > 0 ? (known.page, Self.top(of: known.view)) : nil }
        guard let list = objects.value(item) as? [Any], let page = (list.first as? String).flatMap(objects.pages.firstIndex) else { return nil }
        return (page + 1, Self.top(of: list.dropFirst().map { objects.value($0) ?? NSNull() }))
    }

    static func top(of view: [Any]) -> Double? {
        let place = view.first as? String == "/XYZ" ? 2 : ["/FitH", "/FitBH"].contains(view.first as? String) ? 1 : view.first as? String == "/FitR" ? 4 : nil
        return place.flatMap { view.indices.contains($0) ? (view[$0] as? NSNumber)?.doubleValue : nil }
    }

    static func view(top: Double?) -> [Any] { top.map { ["/XYZ", NSNull(), $0, NSNull()] } ?? ["/Fit"] }

    /// Where a link leads that names its place, or nil for any other kind.
    fileprivate func target(ofLink link: [String: Any], in objects: PDFObjects) -> (name: String, page: Int, view: [Any])? {
        let action = objects.dictionary(link["/A"])
        guard let name = objects.value(link["/Dest"] ?? (objects.value(action?["/S"]) as? String == "/GoTo" ? action?["/D"] : nil)) as? String else { return nil }
        return names[name].map { (name, $0.page, $0.view) } ?? (name, 0, [])
    }
}

extension Workspace {
    func signposts(of file: OpenedPDF) throws -> Signposts { Signposts(of: try PDFObjects(of: file.url, with: qpdf, in: folder)) }

    /// Gives a file put together from others their outlines and links. qpdf
    /// keeps only the first one's outline, with the names of pages that are
    /// gone, and leads the links of the others to places of the first.
    ///
    /// With titles, every source has an entry of its own, its outline below.
    func guide(_ picks: [PagePick], through signposts: [Signposts], titles: [String?], boxes: [Int: CGRect] = [:], in file: URL) throws {
        let objects = try PDFObjects(of: file, with: qpdf, in: folder)
        guard objects.pages.count == picks.count else { throw Failure(.toolFailed, "pages were lost") }
        var places = [[Int: Int]](repeating: [:], count: signposts.count)
        for (index, pick) in picks.enumerated() where places[pick.source][pick.page] == nil { places[pick.source][pick.page] = index }

        var changes: [String: PDFObjects.Change] = [:], next = objects.highestNumber
        for (index, pick) in picks.enumerated() {
            guard var page = objects.dictionary(objects.pages[index]) else { continue }
            if let box = boxes[index] {
                page["/CropBox"] = [box.minX, box.minY, box.maxX, box.maxY]
                changes[objects.pages[index]] = .value(page)
            }
            guard let notes = objects.value(page["/Annots"]) as? [Any] else { continue }
            var kept: [Any] = [], isChanged = false
            for note in notes {
                guard let link = objects.dictionary(note), link["/Subtype"] as? String == "/Link" else {
                    kept.append(note)
                    continue
                }
                if let target = signposts[pick.source].target(ofLink: link, in: objects) {
                    isChanged = true
                    // Of a page that was left out: nothing to click on.
                    guard let place = places[pick.source][target.page] else { continue }
                    var link = link
                    link["/A"] = nil
                    link["/Dest"] = [objects.pages[place]] + target.view
                    kept.append(link)
                } else { kept.append(note) }
            }
            guard isChanged else { continue }
            page["/Annots"] = kept.isEmpty ? nil : kept
            changes[objects.pages[index]] = .value(page)
        }

        typealias Item = (entry: Signposts.Entry, page: Int?, kids: [Any])
        func chosen(_ entries: [Signposts.Entry], of source: Int) -> [(entry: Signposts.Entry, page: Int?)] {
            var found: [(entry: Signposts.Entry, page: Int?)] = []
            for entry in entries {
                var entry = entry
                let kids = chosen(entry.kids, of: source)
                entry.kids = kids.map(\.entry)
                let place = entry.target.flatMap { places[source][$0.page] }
                let isWhole = places[source].count == signposts[source].pageCount
                guard place != nil || !kids.isEmpty || entry.target == nil && (isWhole || entry.extras["/A"] != nil) else { continue }
                // Its own page is gone, but not those of the parts below it.
                if place == nil, entry.target != nil { entry.target = kids.first { $0.entry.target != nil }?.entry.target }
                found.append((entry, place ?? kids.compactMap(\.page).min()))
            }
            // In the order of the pages, should that have been changed.
            var last = 0
            let order = found.map { item in
                last = item.page ?? last
                return last
            }
            return found.indices.sorted { (order[$0], $0) < (order[$1], $1) }.map { found[$0] }
        }
        var top: [(Signposts.Entry, source: Int)] = []
        let sources = signposts.indices.filter { !places[$0].isEmpty }.sorted { places[$0].values.min()! < places[$1].values.min()! }
        for source in sources {
            let own = chosen(signposts[source].outline, of: source).map(\.entry)
            if titles.indices.contains(source), let title = titles[source], let first = places[source].min(by: { $0.value < $1.value }) {
                top.append((Signposts.Entry(title: "u:" + title, extras: [:], target: (first.key, ["/Fit"]), isOpen: false, kids: own), source))
            } else { top += own.map { ($0, source) } }
        }
        var catalog = objects.catalog
        catalog["/Outlines"] = Signposts.write(top, from: &next, into: &changes) { source, page in places[source][page].map { objects.pages[$0] } }
        if let reference = objects.catalogReference { changes[reference] = .value(catalog) }

        let plain = url("unguided.pdf")
        try FileManager.default.moveItem(at: file, to: plain)
        try objects.moved(to: plain).write(changes, to: file, with: qpdf, in: folder, options: [])
        try? FileManager.default.removeItem(at: plain)
    }
}
