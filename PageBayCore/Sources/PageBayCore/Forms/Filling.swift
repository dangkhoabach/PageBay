import CoreGraphics
import Foundation

extension Workspace {
    func form(of file: OpenedPDF) throws -> Form {
        guard let document = CGPDFDocument(file.url as CFURL) else { throw Failure(.damaged) }
        return try PDFObjects(of: file.url, with: qpdf, in: folder).form(of: document)
    }

    /// Writes values into the boxes, by the field's `id`, and draws each box
    /// as it will look: other programs rarely know every accent themselves.
    func fill(_ file: OpenedPDF, _ values: [String: [String]], to output: URL) throws {
        let writer = try FormWriter(file, in: self), objects = writer.objects, form = writer.form
        guard values.keys.allSatisfy({ id in form.fields.contains { $0.id == id } }) else { throw Failure(.nothingSelected) }
        let sums = form.worked(values).filter { id, value in form.fields.contains { $0.id == id && $0.values != value } }
        let values = values.merging(sums) { $1 }
        // Those filled in before whose look the file leaves to the reader.
        let wanted = form.fields.compactMap { field -> (field: FormField, values: [String])? in
            if let new = values[field.id] { return (field, new) }
            return writer.isBare(field) ? (field, field.values) : nil
        }
        guard !wanted.isEmpty else { throw Failure(.nothingSelected) }

        for (field, values) in wanted {
            let values = field.maximum.map { most in values.map { String($0.prefix(most)) } } ?? values
            let isTick = field.kind == .check || field.kind == .radio
            writer.set(field, to: values)
            for place in field.places {
                guard isTick, let on = place.value else {
                    writer.paint(field, place, values)
                    continue
                }
                // Its own looks are the maker's; only when it has none.
                if objects.dictionary(objects.dictionary(objects.dictionary(place.reference)?["/AP"])?["/N"])?["/" + on] == nil { writer.paintTick(field, place) }
            }
        }
        try writer.write(to: output)
    }
}

/// Changes the boxes of a form and gives them their looks.
final class FormWriter {
    let objects: PDFObjects
    let document: CGPDFDocument
    let form: Form
    /// What the document says about its form as a whole.
    var facts: [String: Any]
    private let file: OpenedPDF
    private let workspace: Workspace
    private var changes: [String: PDFObjects.Change] = [:]
    private var looks: [(place: FormField.Place, state: String?)] = []
    private let layer: URL
    private let context: CGContext
    private var highest: Int

    init(_ file: OpenedPDF, in workspace: Workspace) throws {
        (self.file, self.workspace, layer) = (file, workspace, workspace.url("fields.pdf"))
        objects = try PDFObjects(of: file.url, with: workspace.qpdf, in: workspace.folder)
        guard let document = CGPDFDocument(file.url as CFURL) else { throw Failure(.damaged) }
        guard let context = CGContext(layer as CFURL, mediaBox: nil, nil) else { throw Failure(.cannotWrite) }
        (self.document, self.context, highest) = (document, context, objects.highestNumber)
        form = objects.form(of: document)
        // Drawn already, and Adobe's second kind of form would show the old
        // entries instead.
        facts = objects.dictionary(objects.catalog["/AcroForm"]) ?? [:]
        facts["/NeedAppearances"] = nil
        facts["/XFA"] = nil
        // With every box in the list: Acrobat goes by that alone.
        let listed = (objects.value(facts["/Fields"]) as? [Any] ?? []).compactMap { $0 as? String }
        facts["/Fields"] = form.fields.map { objects.root(of: $0.id) }.reduce(into: listed) { if !$0.contains($1) { $0.append($1) } }
    }

    /// As it is by now.
    subscript(_ reference: String) -> [String: Any] {
        get {
            if case .value(let known as [String: Any])? = changes[reference] { return known }
            return objects.dictionary(reference) ?? [:]
        }
        set { changes[reference] = .value(newValue) }
    }

    func add(_ item: [String: Any]) -> String {
        highest += 1
        self["\(highest) 0 R"] = item
        return "\(highest) 0 R"
    }

    /// Filled in, but the file has no look for it.
    func isBare(_ field: FormField) -> Bool {
        !field.values.isEmpty && field.places.contains { objects.dictionary(objects.dictionary($0.reference)?["/AP"])?["/N"] == nil }
    }

    func set(_ field: FormField, to values: [String]) {
        let isTick = field.kind == .check || field.kind == .radio
        if isTick { self[field.id]["/V"] = "/" + (values.first ?? "Off") } else { self[field.id]["/V"] = values.count > 1 ? values.map { "u:" + $0 } : "u:" + (values.first ?? "") }
        // Which rows are chosen, and the same text with styles: old.
        self[field.id]["/I"] = nil
        self[field.id]["/RV"] = nil
        guard isTick else { return }
        for place in field.places { self[place.reference]["/AS"] = "/" + (place.value.map(values.contains) == true ? place.value! : "Off") }
    }

    func paint(_ field: FormField, _ place: FormField.Place, _ values: [String], state: String? = nil) {
        var box = CGRect(origin: .zero, size: place.look.size)
        context.beginPage(mediaBox: &box)
        FieldPainter.draw(field, place, values, in: context)
        context.endPage()
        looks.append((place, state))
    }

    func paintTick(_ field: FormField, _ place: FormField.Place) {
        guard let on = place.value else { return }
        paint(field, place, [on], state: on)
        paint(field, place, [], state: "Off")
    }

    func write(to output: URL) throws {
        context.closePDF()
        if !looks.isEmpty {
            let drawn = try PDFObjects(of: layer, with: workspace.qpdf, in: workspace.folder, streams: "field")
            guard drawn.pages.count == looks.count else { throw Failure(.toolFailed, "boxes were lost") }
            let (taken, moved) = objects.taking(drawn, above: highest)
            changes.merge(taken) { own, _ in own }
            for (page, look) in zip(drawn.pages, looks) {
                guard let content = drawn.dictionary(page)?["/Contents"] as? String, let reference = moved(content) as? String, case .stream(_, let data)? = changes[reference] else {
                    throw Failure(.toolFailed, "a box has no look")
                }
                let size = look.place.look.size, turn = FieldPainter.turned(size, by: look.place.look.turn, into: CGRect(origin: .zero, size: look.place.look.turn % 180 == 0 ? size : CGSize(width: size.height, height: size.width)))
                changes[reference] = .stream(["/Type": "/XObject", "/Subtype": "/Form", "/BBox": [0, 0, size.width, size.height], "/Matrix": [turn.a, turn.b, turn.c, turn.d, turn.tx, turn.ty],
                                              "/Resources": moved(drawn.resources(ofPage: page))], data: data)
                guard let state = look.state else {
                    self[look.place.reference]["/AP"] = ["/N": reference]
                    continue
                }
                var states = (self[look.place.reference]["/AP"] as? [String: Any])?["/N"] as? [String: Any] ?? [:]
                states["/" + state] = reference
                self[look.place.reference]["/AP"] = ["/N": states]
            }
        }
        let catalog = objects.catalog
        if let reference = catalog["/AcroForm"] as? String { self[reference] = facts } else if let reference = objects.catalogReference {
            self[reference] = catalog.merging(["/AcroForm": facts]) { $1 }
        }
        try objects.write(changes, to: output, with: workspace.qpdf, in: workspace.folder)
        try workspace.check(output, pages: file.pageCount)
        if let protection = file.protection { try workspace.protect(output, like: protection) }
    }
}
