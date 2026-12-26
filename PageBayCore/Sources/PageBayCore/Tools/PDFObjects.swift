import CoreGraphics
import Foundation

/// The objects of a file as qpdf's JSON gives them, to find what a page uses
/// and to write replacements back.
struct PDFObjects {
    private let header: [String: Any]
    private let objects: [String: Any]
    let pages: [String]
    /// The file these are the objects of: the one asked about, or a mended
    /// copy of it.
    private var file: URL
    private let isMended: Bool

    /// With a name for `streams`, their data is written to files that begin
    /// with it.
    init(of file: URL, with qpdf: QPDF, in folder: URL, streams: String? = nil) throws {
        let question = ["--json=2", "--json-key=qpdf", "--json-key=pages"]
            + (streams.map { ["--json-stream-data=file", "--json-stream-prefix=" + folder.appendingPathComponent($0).path] } ?? [])
        var file = file, (data, isDamaged) = try qpdf.ask(question + [file.path], in: folder)
        if isDamaged {
            // qpdf mends a file when it comes across the damage. Among objects
            // that are being replaced it does not, and others get lost.
            let mended = folder.appendingPathComponent("mended-\(UUID().uuidString).pdf")
            try qpdf.run([file.path, mended.path], in: folder)
            (file, data) = (mended, try qpdf.run(question + [mended.path], in: folder))
        }
        self.file = file
        isMended = isDamaged
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let parts = root["qpdf"] as? [Any], parts.count == 2,
              let header = parts[0] as? [String: Any], let objects = parts[1] as? [String: Any],
              let pages = root["pages"] as? [[String: Any]] else { throw Failure(.toolFailed, "qpdf's description of the file") }
        self.header = header.filter { $0.key != "pushedinheritedpageresources" && $0.key != "calledgetallpages" }
        self.objects = objects
        self.pages = pages.compactMap { $0["object"] as? String }
    }

    /// Follows a reference ("12 0 R") to its value, or to a stream's dictionary.
    func value(_ item: Any?) -> Any? {
        guard let reference = item as? String, reference.hasSuffix(" R"),
              let object = objects["obj:" + reference] as? [String: Any] else { return item }
        return object["value"] ?? (object["stream"] as? [String: Any])?["dict"]
    }

    func dictionary(_ item: Any?) -> [String: Any]? { value(item) as? [String: Any] }

    /// Resources may come from any parent of the page.
    func resources(ofPage reference: String) -> [String: Any] {
        var node = dictionary(reference)
        for _ in 0..<64 {
            guard let current = node else { break }
            if let found = dictionary(current["/Resources"]) { return found }
            node = dictionary(current["/Parent"])
        }
        return [:]
    }

    /// A signature names the bytes it covers.
    var isSigned: Bool {
        objects.values.contains { (($0 as? [String: Any])?["value"] as? [String: Any])?["/ByteRange"] != nil }
    }

    private var trailer: [String: Any] { (objects["trailer"] as? [String: Any])?["value"] as? [String: Any] ?? [:] }

    /// Text as the file means it. qpdf marks how it was written.
    func text(_ item: Any?) -> String? {
        guard let text = value(item) as? String else { return nil }
        if text.hasPrefix("u:") { return String(text.dropFirst(2)) }
        guard text.hasPrefix("b:") else { return nil }
        let signs = Array(text.dropFirst(2))
        return String(String.UnicodeScalarView(stride(from: 0, to: signs.count - 1, by: 2).compactMap { UInt8(String(signs[$0...$0 + 1]), radix: 16).map(Unicode.Scalar.init) }))
    }

    /// What the file says about itself, in any of the places for it.
    var details: [String] {
        let names = (dictionary(trailer["/Info"]) ?? [:]).keys.map { String($0.dropFirst()) }.sorted()
        return names + (hidden.isEmpty ? [] : ["Metadata"])
    }

    /// The objects with a hidden description, without it. The document has
    /// one, and so may every page and picture that came from another program.
    private var hidden: [String: Change] {
        var changes: [String: Change] = [:]
        for (key, object) in objects where key.hasPrefix("obj:") {
            guard let object = object as? [String: Any] else { continue }
            let stream = (object["stream"] as? [String: Any])?["dict"] as? [String: Any]
            guard let own = stream ?? object["value"] as? [String: Any] else { continue }
            let left = own.filter { name, item in
                switch name {
                // By what they hold: a resource may have any of these names.
                case "/Metadata": dictionary(item)?["/Subtype"] as? String != "/XML"
                case "/PieceInfo": dictionary(item) == nil
                case "/LastModified": (value(item) as? String)?.hasPrefix("u:D:") != true
                default: true
                }
            }
            if left.count < own.count { changes[String(key.dropFirst(4))] = stream == nil ? .value(left) : .dictionary(left) }
        }
        return changes
    }

    /// The pages without the boxes of a form.
    var withoutBoxes: [String: Change] {
        pages.reduce(into: [:]) { changes, page in
            guard var item = dictionary(page), let notes = value(item["/Annots"]) as? [Any] else { return }
            let rest = notes.filter { dictionary($0)?["/Subtype"] as? String != "/Widget" }
            guard rest.count < notes.count else { return }
            item["/Annots"] = rest.isEmpty ? nil : rest
            changes[page] = .value(item)
        }
    }

    /// Everything the file says about itself, taken out. qpdf's own way keeps
    /// the date of the last change and what is hidden in pages and pictures.
    var withoutDetails: [String: Change] {
        var changes = hidden
        if trailer["/Info"] != nil { changes["trailer"] = .value(trailer.filter { $0.key != "/Info" }) }
        return changes
    }

    var catalogReference: String? { trailer["/Root"] as? String }
    var catalog: [String: Any] { dictionary(trailer["/Root"]) ?? [:] }

    /// A value with everything it refers to in place of the references.
    func inlined(_ item: Any, _ depth: Int = 0) -> Any {
        guard depth < 16 else { return NSNull() }
        switch value(item) {
        case let items as [Any]: return items.map { inlined($0, depth + 1) }
        case let items as [String: Any]: return items.mapValues { inlined($0, depth + 1) }
        case let other: return other ?? NSNull()
        }
    }

    /// The same objects, now that their file has another name.
    func moved(to place: URL) -> PDFObjects {
        var copy = self
        if !isMended { copy.file = place }
        return copy
    }

    /// Parts of the pages can be switched on and off.
    var hasLayers: Bool { catalog["/OCProperties"] != nil }

    /// Every page with only what is needed to draw it, and its links.
    var barePages: [String: Change] {
        let kept: Set = ["/Type", "/Parent", "/MediaBox", "/CropBox", "/Rotate", "/UserUnit", "/Resources", "/Contents", "/Group"]
        return Dictionary(uniqueKeysWithValues: pages.map { reference in
            let own = dictionary(reference) ?? [:]
            var page = own.filter { kept.contains($0.key) }
            let links = (value(own["/Annots"]) as? [Any] ?? []).compactMap(dictionary).filter { $0["/Subtype"] as? String == "/Link" }
                .map { $0.filter { ["/Type", "/Subtype", "/Rect", "/Border", "/H", "/A", "/Dest"].contains($0.key) } }
            if !links.isEmpty { page["/Annots"] = links }
            return (reference, .value(page))
        })
    }

    /// Pages drawn with something PDF/A does not take the way macOS writes it:
    /// a font without its letters, or a mix of inks nobody described.
    var pagesNotToKeep: Set<Int> {
        let refused = Set(objects.keys.filter { key in
            let item = (objects[key] as? [String: Any])?["value"]
            if let mix = item as? [Any] { return mix.first as? String == "/DeviceN" }
            guard let font = item as? [String: Any], font["/Type"] as? String == "/Font", let kind = font["/Subtype"] as? String, !["/Type0", "/Type3"].contains(kind) else { return false }
            return dictionary(font["/FontDescriptor"])?.keys.contains { $0.hasPrefix("/FontFile") } != true
        })
        guard !refused.isEmpty else { return [] }
        return Set(pages.indices.filter { index in
            var seen: Set<String> = [], open: [Any] = [resources(ofPage: pages[index])]
            while let item = open.popLast() {
                switch item {
                case let text as String:
                    guard text.hasSuffix(" R"), seen.insert(text).inserted else { continue }
                    if refused.contains("obj:" + text) { return true }
                    if let value = value(text), !(value is String) { open.append(value) }
                case let items as [Any]: open += items
                case let items as [String: Any]: open += items.filter { $0.key != "/Parent" }.values
                default: break
                }
            }
            return false
        })
    }

    /// What PDF/A wants said and macOS leaves out: that the letters of a font
    /// are numbered as in its file, and that links are there in print too.
    var archiveCorrections: [String: Change] {
        var changes: [String: Change] = [:]
        for (key, object) in objects where key.hasPrefix("obj:") {
            guard var item = (object as? [String: Any])?["value"] as? [String: Any] else { continue }
            switch item["/Subtype"] as? String {
            case "/CIDFontType2" where item["/CIDToGIDMap"] == nil: item["/CIDToGIDMap"] = "/Identity"
            case "/Link" where item["/F"] == nil: item["/F"] = 4
            default: continue
            }
            changes[String(key.dropFirst(4))] = .value(item)
        }
        return changes
    }

    enum Change {
        case value(Any)
        case stream(_ dictionary: [String: Any], data: URL)
        /// Of a stream whose data stays.
        case dictionary([String: Any])

        fileprivate var json: [String: Any] {
            switch self {
            case .value(let value): ["value": value]
            case .stream(let dictionary, let data): ["stream": ["dict": dictionary, "datafile": data.path]]
            case .dictionary(let dictionary): ["stream": ["dict": dictionary]]
            }
        }
    }

    /// Packs again what is packed already, which takes its time.
    static let smallest = ["--recompress-flate", "--compression-level=9"]

    /// Writes a copy of the file with some objects replaced or added.
    func write(_ changes: [String: Change], to output: URL, with qpdf: QPDF, in folder: URL,
               options: [String] = []) throws {
        var arguments = [file.path]
        let update = folder.appendingPathComponent("update.json")
        defer { try? FileManager.default.removeItem(at: update) }
        if !changes.isEmpty {
            let changed = Dictionary(uniqueKeysWithValues: changes.map { ($0.key == "trailer" ? $0.key : "obj:" + $0.key, $0.value.json) })
            let json = try JSONSerialization.data(withJSONObject: ["qpdf": [header, changed]])
            guard (try? json.write(to: update)) != nil else { throw Failure(.cannotWrite) }
            arguments.append("--update-from-json=" + update.path)
        }
        try qpdf.run(arguments + ["--object-streams=generate"] + options + [output.path], in: folder)
    }

    // MARK: - Objects of another file

    /// Free from here on.
    var highestNumber: Int {
        objects.keys.compactMap { $0.hasPrefix("obj:") ? Int($0.dropFirst(4).prefix { $0 != " " }) : nil }.max() ?? 0
    }

    /// The objects of another file under numbers that are free here, and what
    /// turns a reference of that file into one of this.
    func taking(_ other: PDFObjects) -> (changes: [String: Change], moved: (Any) -> Any) {
        let free = highestNumber
        func number(_ reference: String) -> Int? { reference.wholeMatch(of: /(\d+) \d+ R/).flatMap { Int($0.1) } }
        func moved(_ item: Any) -> Any {
            switch item {
            case let text as String: number(text).map { "\($0 + free) 0 R" } ?? text
            case let items as [Any]: items.map(moved)
            case let items as [String: Any]: items.mapValues(moved)
            default: item
            }
        }
        var changes: [String: Change] = [:]
        for (key, object) in other.objects {
            guard key.hasPrefix("obj:"), let object = object as? [String: Any], let reference = moved(String(key.dropFirst(4))) as? String else { continue }
            if let stream = object["stream"] as? [String: Any] {
                guard let dictionary = moved(stream["dict"] ?? [:]) as? [String: Any], let data = stream["datafile"] as? String else { continue }
                changes[reference] = .stream(dictionary, data: URL(fileURLWithPath: data))
            } else if let value = object["value"] { changes[reference] = .value(moved(value)) }
        }
        return (changes, moved)
    }

    /// What is drawn on each page of `other`, as drawings for this file.
    func drawings(of other: PDFObjects, _ places: [(transform: CGAffineTransform, size: CGSize)]) throws -> (changes: [String: Change], references: [String]) {
        var (changes, moved) = taking(other), references: [String] = []
        guard places.count == other.pages.count else { throw Failure(.toolFailed, "pages of the text layer were lost") }
        for (place, source) in zip(places, other.pages) {
            guard let content = other.dictionary(source)?["/Contents"] as? String, let reference = moved(content) as? String, case .stream(_, let data)? = changes[reference] else { throw Failure(.toolFailed, "the text layer has no page") }
            let (t, size) = (place.transform, place.size)
            changes[reference] = .stream(["/Type": "/XObject", "/Subtype": "/Form", "/BBox": [0, 0, size.width, size.height],
                                          "/Matrix": [t.a, t.b, t.c, t.d, t.tx, t.ty], "/Resources": moved(other.resources(ofPage: source))], data: data)
            references.append(reference)
        }
        return (changes, references)
    }

    /// Lays the only thing drawn on each page of `other` over a page of this
    /// file. What a page draws itself stays as it is, byte for byte.
    func laying(_ other: PDFObjects, over places: [(page: Int, transform: CGAffineTransform, size: CGSize)], in folder: URL) throws -> [String: Change] {
        var (changes, references) = try drawings(of: other, places.map { ($0.transform, $0.size) }), next = highestNumber + other.highestNumber
        func add(_ words: String) throws -> String {
            next += 1
            let file = folder.appendingPathComponent("words-\(next)")
            guard (try? Data(words.utf8).write(to: file)) != nil else { throw Failure(.cannotWrite) }
            changes["\(next) 0 R"] = .stream([:], data: file)
            return "\(next) 0 R"
        }
        let before = try add("q\n")
        for (place, reference) in zip(places, references) {
            guard pages.indices.contains(place.page), var page = dictionary(pages[place.page]) else { throw Failure(.toolFailed, "the text layer has no page") }
            var resources = resources(ofPage: pages[place.page]), drawings = dictionary(resources["/XObject"]) ?? [:], name = "/Words"
            while drawings[name] != nil { name += "x" }
            drawings[name] = reference
            resources["/XObject"] = drawings
            page["/Resources"] = resources
            let own = page["/Contents"].map { value($0) as? [Any] ?? [$0] } ?? []
            page["/Contents"] = [before] + own + [try add("\nQ q \(name) Do Q\n")]
            changes[pages[place.page]] = .value(page)
        }
        return changes
    }
}
