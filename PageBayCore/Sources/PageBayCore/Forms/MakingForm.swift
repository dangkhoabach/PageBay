import CoreGraphics
import Foundation

extension PDFObjects {
    /// What a field says itself or takes from those above it.
    func inherited(_ key: String, _ field: String) -> Any? {
        var node = dictionary(field), steps = 0
        while let current = node, steps < 32 {
            if let item = current[key] { return item }
            (node, steps) = (dictionary(current["/Parent"]), steps + 1)
        }
        return nil
    }

    /// The boxes one can change, with the field each belongs to.
    func boxes(of document: CGPDFDocument, _ form: Form) -> [(box: FormBox, field: FormField, place: FormField.Place)] {
        var found = form.fields.flatMap { field in field.places.map { place in (Self.box(field, place), field, place) } }
        for index in found.indices {
            guard case .radio = found[index].0.kind, let hint = text(dictionary(found[index].2.reference)?["/TU"]) else { continue }
            found[index].0.hint = hint
        }
        // Nothing to fill in here, but there to be signed elsewhere. One that
        // is signed stays as it is.
        for (index, reference) in pages.enumerated() {
            guard let page = document.page(at: index + 1) else { continue }
            for note in value(dictionary(reference)?["/Annots"]) as? [Any] ?? [] {
                guard let note = note as? String, let widget = dictionary(note), widget["/Subtype"] as? String == "/Widget", value(inherited("/FT", note)) as? String == "/Sig", inherited("/V", note) == nil,
                      let frame = rectangle(widget["/Rect"])?.applying(Self.drawing(page)), frame.width > 1, frame.height > 1 else { continue }
                let size = Recogniser.uprightSize(of: page), turn = ((value(dictionary(widget["/MK"])?["/R"]) as? Int ?? 0) - Int(page.rotationAngle) + 720) % 360
                let hasFrame = dictionary(widget["/MK"])?["/BC"] != nil, flags = value(inherited("/Ff", note)) as? Int ?? 0
                var box = FormBox(id: note, page: index + 1, frame: CGRect(x: frame.minX / size.width, y: frame.minY / size.height, width: frame.width / size.width, height: frame.height / size.height), kind: .signature,
                                  hint: text(widget["/TU"]), isRequired: flags & 2 != 0, isLocked: flags & 1 != 0, hasFrame: hasFrame)
                var node: String? = note, names: [String] = []
                while let current = node, names.count < 32 {
                    text(dictionary(current)?["/T"]).map { names.insert($0, at: 0) }
                    node = dictionary(current)?["/Parent"] as? String
                }
                box.name = names.joined(separator: ".")
                var (field, place) = box.field(on: size, turn: Int(page.rotationAngle))
                place.turn = turn
                field.id = widget["/T"] == nil ? widget["/Parent"] as? String ?? note : note
                found.append((box, field, place))
            }
        }
        return found
    }

    /// From the page's own measures to the upright page.
    static func drawing(_ page: CGPDFPage) -> CGAffineTransform {
        page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: Recogniser.uprightSize(of: page)), rotate: 0, preserveAspectRatio: true)
    }

    private static func box(_ field: FormField, _ place: FormField.Place) -> FormBox {
        let kind: FormBox.Kind = switch field.kind {
        case .text(true, _, _): .paragraph
        case .text(_, _, let cells?): .cells(cells)
        case .text: if case .date? = field.rule?.format { .date } else { .text }
        case .check: .check
        case .radio: .radio(value: place.value ?? "Yes")
        case .choice(let allowsOther): .choice(allowsOther: allowsOther)
        case .list(let allowsSeveral): .list(allowsSeveral: allowsSeveral)
        }
        let isTick = field.kind == .check || field.kind == .radio, look = place.look
        return FormBox(id: place.reference, page: place.page, frame: place.box, kind: kind, name: field.name, hint: field.hint, isRequired: field.isRequired, isLocked: field.isLocked, options: field.options,
                       values: isTick ? field.values.filter { $0 == place.value } : field.values, maximum: field.maximum, fontSize: look.fontSize, alignment: look.alignment, hasFrame: look.edgeWidth > 0)
    }
}

extension Workspace {
    func boxes(of file: OpenedPDF) throws -> [FormBox] {
        guard let document = CGPDFDocument(file.url as CFURL) else { throw Failure(.damaged) }
        let objects = try PDFObjects(of: file.url, with: qpdf, in: folder)
        return objects.boxes(of: document, objects.form(of: document)).map(\.box)
    }

    /// Puts boxes on the pages, changes those that have the `id` of one that
    /// is there, and takes others away. What is not named stays.
    func setBoxes(_ file: OpenedPDF, _ boxes: [FormBox], removed: [String], to output: URL) throws {
        let maker = try FormMaker(file, in: self)
        guard !boxes.isEmpty || !removed.isEmpty, removed.allSatisfy({ maker.known[$0] != nil }) else { throw Failure(.nothingSelected) }
        guard boxes.allSatisfy({ (1...file.pageCount).contains($0.page) }) else { throw Failure(.badRange) }
        removed.forEach(maker.remove)
        let places = BlankFinder.names(for: boxes.filter { $0.name.trimmingCharacters(in: .whitespaces).isEmpty }, in: maker.writer.document)
        for box in boxes {
            var box = box
            if let name = places[box.id] { box.name = name }
            box.frame = box.frame.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard box.frame.width > 0, box.frame.height > 0 else { throw Failure(.badRange) }
            maker.set(box)
        }
        try maker.finish(to: output)
    }
}

private final class FormMaker {
    typealias Known = (box: FormBox, field: FormField, place: FormField.Place)

    let writer: FormWriter
    /// The boxes of the file as they are by now, by their object.
    private(set) var known: [String: Known] = [:]
    /// Those that no longer look as the file has them.
    private var changed: [String] = []
    private var names: Set<String> = []
    private var radios: [String: String] = [:]
    /// Fields whose ticks may have to change with one another.
    private var groups: Set<String> = []

    init(_ file: OpenedPDF, in workspace: Workspace) throws {
        writer = try FormWriter(file, in: workspace)
        let objects = writer.objects
        for item in objects.boxes(of: writer.document, writer.form) {
            known[item.place.reference] = item
            if case .radio = item.box.kind { radios[item.box.name] = item.field.id }
            if writer.isBare(item.field) { changed.append(item.place.reference) }
        }
        names = Set(known.values.map(\.box.name) + fields.compactMap { objects.text(objects.dictionary($0)?["/T"]) })
        for item in known.values where !fields.contains(objects.root(of: item.field.id)) { fields.append(objects.root(of: item.field.id)) }
    }

    /// The outermost fields.
    private var fields: [String] {
        get { (writer.facts["/Fields"] as? [Any] ?? []).compactMap { $0 as? String } }
        set { writer.facts["/Fields"] = newValue }
    }

    // MARK: - One box

    func set(_ box: FormBox) {
        guard let old = known[box.id] else { return add(box) }
        guard box != old.box else { return }
        // A box of another sort is another box, and so is a choice that goes
        // to another group while others stay.
        guard Self.sort(box.kind) == Self.sort(old.box.kind) else {
            remove(box.id)
            return add(box)
        }
        change(box, old)
    }

    private static func sort(_ kind: FormBox.Kind) -> String {
        switch kind {
        case .text, .paragraph, .cells, .date: "/Tx"
        case .check: "/Btn"
        case .radio(let value): "/Btn " + value
        case .choice, .list: "/Ch"
        case .signature: "/Sig"
        }
    }

    private func add(_ box: FormBox) {
        var box = box
        if case .radio(let value) = box.kind {
            let others = radios[box.name].map { group in known.values.compactMap { item -> String? in if item.field.id == group, case .radio(let own) = item.box.kind { own } else { nil } } } ?? []
            var own = value.isEmpty ? box.hint ?? "1" : value, count = 1
            while others.contains(own) || own == "Off" { (count, own) = (count + 1, "\(value.isEmpty ? "" : value + " ")\(count + 1)") }
            box.kind = .radio(value: own)
            box.name = Self.clean(box.name)
        } else { box.name = unique(box.name) }
        guard let page = writer.document.page(at: box.page) else { return }
        let turn = ((Int(page.rotationAngle) % 360) + 360) % 360
        var (field, place) = box.field(on: Recogniser.uprightSize(of: page), turn: turn)
        var item: [String: Any] = ["/Type": "/Annot", "/Subtype": "/Widget", "/F": 4, "/P": writer.objects.pages[box.page - 1], "/Rect": rectangle(box, page)]
        if case .radio = box.kind {
            let group = radios[box.name] ?? {
                let group = writer.add(["/FT": "/Btn", "/Ff": 1 << 15, "/T": "u:" + unique(box.name), "/TU": "u:" + box.name, "/V": "/Off", "/Kids": [Any]()])
                fields.append(group)
                radios[box.name] = group
                return group
            }()
            item["/Parent"] = group
            field.id = group
        } else {
            item["/T"] = "u:" + box.name
            item["/FT"] = Self.sort(box.kind)
        }
        let reference = writer.add(item)
        if field.id == box.id {
            field.id = reference
            fields.append(reference)
        } else { writer[field.id]["/Kids"] = (writer.objects.value(writer[field.id]["/Kids"]) as? [Any] ?? []) + [reference] }
        place.reference = reference
        field.places = [place]
        box.id = reference
        known[reference] = (box, field, place)
        describe(box, nil, field, place)
        changed.append(reference)
        list(reference, box)
    }

    private func change(_ box: FormBox, _ old: Known) {
        var box = box
        guard let page = writer.document.page(at: box.page) else { return }
        let siblings = known.values.filter { $0.field.id == old.field.id }
        if box.name != old.box.name {
            if case .radio = box.kind, siblings.count > 1 {
                // The others may follow, or stay.
                remove(box.id)
                return add(box)
            }
            names.remove(old.box.name)
            rename(old, &box)
        }
        let isMoved = box.page != old.box.page
        var (field, place) = box.field(on: Recogniser.uprightSize(of: page), turn: ((Int(page.rotationAngle) % 360) + 360) % 360, old: (old.field, old.place))
        if box.frame != old.box.frame || isMoved { writer[box.id]["/Rect"] = rectangle(box, page) }
        if isMoved {
            unlist(box.id, page: old.box.page)
            writer[box.id]["/P"] = writer.objects.pages[box.page - 1]
            list(box.id, box)
        }
        field.places = old.field.places.map { $0.reference == box.id ? place : $0 }
        place = field.places.first { $0.reference == box.id } ?? place
        known[box.id] = (box, field, place)
        describe(box, old.box, field, place)
        let isTick = box.kind == .check || Self.sort(box.kind).hasPrefix("/Btn")
        // What the maker of the form drew for a tick grows with its box.
        if box.hasFrame != old.box.hasFrame || place.look.turn != old.place.look.turn || !isTick && (box.frame.size != old.box.frame.size || box.fontSize != old.box.fontSize || box.alignment != old.box.alignment) { changed.append(box.id) }
        guard box.kind != old.box.kind || box.values != old.box.values || box.options != old.box.options || box.maximum != old.box.maximum || box.name != old.box.name || box.hint != old.box.hint || box.isLocked != old.box.isLocked || box.isRequired != old.box.isRequired else { return }
        // The same field in other places.
        for var item in siblings where item.place.reference != box.id {
            let (kind, values) = (item.box.kind, item.box.values)
            if !isTick { (item.box.kind, item.box.values, item.box.options, item.box.maximum) = (box.kind, box.values, box.options, box.maximum) }
            (item.box.name, item.box.isLocked, item.box.isRequired) = (box.name, box.isLocked, box.isRequired)
            (item.field, item.field.places) = (field, field.places)
            known[item.place.reference] = item
            if !isTick, item.box.kind != kind || item.box.values != values { changed.append(item.place.reference) }
        }
        if !isTick, box.kind != old.box.kind || box.values != old.box.values || box.options != old.box.options || box.maximum != old.box.maximum { changed.append(box.id) }
    }

    func remove(_ id: String) {
        guard let old = known.removeValue(forKey: id) else { return }
        unlist(id, page: old.box.page)
        changed.removeAll { $0 == id }
        drop(id)
        guard !known.values.contains(where: { $0.field.id == old.field.id }) else {
            if !old.box.values.isEmpty, case .radio = old.box.kind { writer[old.field.id]["/V"] = "/Off" }
            return
        }
        names.remove(old.box.name)
        if radios[old.box.name] == old.field.id { radios[old.box.name] = nil }
        writer.facts["/CO"] = (writer.objects.value(writer.facts["/CO"]) as? [Any])?.filter { $0 as? String != old.field.id }
    }

    /// Out of the tree of fields, with those above it that have nothing else.
    private func drop(_ reference: String) {
        fields.removeAll { $0 == reference }
        guard let parent = writer[reference]["/Parent"] as? String, let kids = writer.objects.value(writer[parent]["/Kids"]) as? [Any] else { return }
        let rest = kids.filter { $0 as? String != reference }
        writer[parent]["/Kids"] = rest
        if rest.isEmpty { drop(parent) }
    }

    // MARK: - On the page

    private func rectangle(_ box: FormBox, _ page: CGPDFPage) -> [Double] {
        let size = Recogniser.uprightSize(of: page)
        let frame = CGRect(x: box.frame.minX * size.width, y: box.frame.minY * size.height, width: box.frame.width * size.width, height: box.frame.height * size.height).applying(PDFObjects.drawing(page).inverted())
        return [frame.minX, frame.minY, frame.maxX, frame.maxY].map { (Double($0) * 1000).rounded() / 1000 }
    }

    private func notes(_ page: Int) -> [Any] { writer.objects.value(writer[writer.objects.pages[page - 1]]["/Annots"]) as? [Any] ?? [] }

    private func unlist(_ reference: String, page: Int) {
        writer[writer.objects.pages[page - 1]]["/Annots"] = notes(page).filter { $0 as? String != reference }
    }

    /// Before the first box further on: the tabulator key follows this order.
    private func list(_ reference: String, _ box: FormBox) {
        func isAfter(_ note: Any) -> Bool {
            guard let note = note as? String, let other = known[note]?.box, other.page == box.page else { return false }
            let isSameRow = abs(other.frame.midY - box.frame.midY) < min(other.frame.height, box.frame.height) / 2
            return isSameRow ? other.frame.minX > box.frame.minX : other.frame.midY < box.frame.midY
        }
        var all = notes(box.page)
        all.insert(reference, at: all.firstIndex(where: isAfter) ?? all.count)
        writer[writer.objects.pages[box.page - 1]]["/Annots"] = all
    }

    // MARK: - Names

    /// A point parts the names of fields within one another.
    private static func clean(_ name: String) -> String {
        name.replacing(".", with: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private func unique(_ name: String) -> String {
        let name = Self.clean(name), base = name.isEmpty ? "Field" : name
        var own = base, count = 1
        while names.contains(own) { (count, own) = (count + 1, "\(base) \(count + 1)") }
        names.insert(own)
        return own
    }

    private func rename(_ old: Known, _ box: inout FormBox) {
        let id = old.field.id, above = writer[id]["/Parent"].map { _ in old.box.name.split(separator: ".").dropLast().joined(separator: ".") + "." } ?? ""
        if !above.isEmpty, box.name.hasPrefix(above) {
            let own = Self.clean(String(box.name.dropFirst(above.count)))
            box.name = above + own
            names.insert(box.name)
            writer[id]["/T"] = "u:" + own
        } else {
            // No longer below the others, whose words it takes along.
            box.name = unique(box.name)
            if !above.isEmpty {
                for key in ["/FT", "/Ff", "/V", "/DV", "/DA", "/Q", "/MaxLen", "/Opt"] { writer[id][key] = writer.objects.inherited(key, id) }
                drop(id)
                writer[id]["/Parent"] = nil
                fields.append(id)
            }
            writer[id]["/T"] = "u:" + box.name
        }
        if case .radio = box.kind { radios[box.name] = id }
    }

    // MARK: - What a box says

    private func describe(_ box: FormBox, _ old: FormBox?, _ field: FormField, _ place: FormField.Place) {
        func isNew<Value: Equatable>(_ path: KeyPath<FormBox, Value>) -> Bool { old.map { $0[keyPath: path] != box[keyPath: path] } ?? true }
        let objects = writer.objects, id = field.id
        var flags = objects.value(writer[id]["/Ff"] ?? objects.inherited("/Ff", id)) as? Int ?? 0
        let before = flags
        func set(_ bit: Int, _ isOn: Bool) { flags = isOn ? flags | 1 << (bit - 1) : flags & ~(1 << (bit - 1)) }
        if isNew(\.isLocked) { set(1, box.isLocked) }
        if isNew(\.isRequired) { set(2, box.isRequired) }
        if isNew(\.kind) {
            switch box.kind {
            case .text, .paragraph, .cells, .date:
                set(13, box.kind == .paragraph)
                if case .cells = box.kind { set(25, true) } else { set(25, false) }
                let isDate = box.kind == .date
                if isDate || old?.kind == .date {
                    var actions = objects.dictionary(writer[id]["/AA"]) ?? [:]
                    for (key, name) in [("/F", "AFDate_FormatEx"), ("/K", "AFDate_KeystrokeEx")] { actions[key] = isDate ? ["/S": "/JavaScript", "/JS": "u:\(name)(\"dd/mm/yyyy\");"] : nil }
                    writer[id]["/AA"] = actions.isEmpty ? nil : actions
                }
            case .choice(let allowsOther):
                set(18, true)
                set(19, allowsOther)
                set(22, false)
            case .list(let allowsSeveral):
                set(18, false)
                set(19, false)
                set(22, allowsSeveral)
            case .check, .radio, .signature: break
            }
        }
        if flags != before { writer[id]["/Ff"] = flags }
        if isNew(\.hint) {
            // The hint of a choice is its own, not that of its group.
            let hint = box.hint ?? (box.kind == .date ? box.name + " (dd/mm/yyyy)" : box.name)
            writer[id == box.id ? id : { if case .radio = box.kind { box.id } else { id } }()]["/TU"] = hint.isEmpty ? nil : "u:" + hint
        }
        if isNew(\.kind) || isNew(\.maximum), Self.sort(box.kind) == "/Tx" { writer[id]["/MaxLen"] = field.maximum }
        if isNew(\.options), Self.sort(box.kind) == "/Ch" { writer[id]["/Opt"] = box.options.map { $0.value == $0.title ? "u:" + $0.value as Any : ["u:" + $0.value, "u:" + $0.title] } }
        if isNew(\.alignment) { writer[box.id]["/Q"] = box.alignment }
        if isNew(\.fontSize) {
            let own = objects.text(writer[box.id]["/DA"] ?? objects.inherited("/DA", box.id) ?? writer.facts["/DA"]) ?? "", size = String(format: "%g", box.fontSize)
            let isTick = Self.sort(box.kind).hasPrefix("/Btn")
            writer[box.id]["/DA"] = "u:" + (old == nil || !own.contains("Tf") ? "\(isTick ? "/ZaDb" : "/Helv") \(size) Tf 0 g" : own.replacing(/\S+\s+Tf/, with: size + " Tf"))
        }
        if box.hasFrame != (old?.hasFrame ?? false) || old == nil || place.look.turn != objects.value(objects.dictionary(writer[box.id]["/MK"])?["/R"]) as? Int ?? 0 {
            var marks = objects.dictionary(writer[box.id]["/MK"]) ?? [:]
            marks["/R"] = place.look.turn == 0 ? nil : place.look.turn
            marks["/BC"] = place.look.edge.isEmpty ? nil : place.look.edge
            if old == nil, Self.sort(box.kind).hasPrefix("/Btn") { marks["/CA"] = box.kind == .check ? "u:4" : "u:l" }
            writer[box.id]["/MK"] = marks
            writer[box.id]["/BS"] = box.hasFrame ? ["/W": place.look.edgeWidth, "/S": "/S"] : nil
        }
        guard box.kind != .signature, isNew(\.values) || isNew(\.maximum) else { return }
        if Self.sort(box.kind).hasPrefix("/Btn") {
            // Of a group, the last one that says so is chosen.
            let state = objects.value(writer[id]["/V"] ?? objects.inherited("/V", id)) as? String
            if !field.values.isEmpty { writer[id]["/V"] = "/" + field.values[0] } else if state == nil || state == place.value.map({ "/" + $0 }) { writer[id]["/V"] = "/Off" }
            groups.insert(id)
        } else if old != nil || !field.values.isEmpty { writer.set(field, to: field.values) }
    }

    // MARK: - The end

    func finish(to output: URL) throws {
        for item in known.values where groups.contains(item.field.id) {
            let on = item.place.value.map { "/" + $0 }
            writer[item.place.reference]["/AS"] = writer.objects.value(writer[item.field.id]["/V"]) as? String == on ? on : "/Off"
        }
        var done: Set<String> = []
        for id in changed where done.insert(id).inserted {
            guard let item = known[id] else { continue }
            if item.place.value != nil { writer.paintTick(item.field, item.place) } else { writer.paint(item.field, item.place, item.box.kind == .signature ? [] : item.field.values) }
        }
        // The fonts other programs write with.
        var resources = writer.objects.dictionary(writer.facts["/DR"]) ?? [:], fonts = writer.objects.dictionary(resources["/Font"]) ?? [:]
        if fonts["/Helv"] == nil { fonts["/Helv"] = ["/Type": "/Font", "/Subtype": "/Type1", "/BaseFont": "/Helvetica", "/Encoding": "/WinAnsiEncoding"] }
        if fonts["/ZaDb"] == nil { fonts["/ZaDb"] = ["/Type": "/Font", "/Subtype": "/Type1", "/BaseFont": "/ZapfDingbats"] }
        resources["/Font"] = fonts
        writer.facts["/DR"] = resources
        if writer.facts["/DA"] == nil { writer.facts["/DA"] = "u:/Helv 0 Tf 0 g" }
        try writer.write(to: output)
    }
}
