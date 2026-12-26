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
        let objects = try PDFObjects(of: file.url, with: qpdf, in: folder)
        guard let document = CGPDFDocument(file.url as CFURL) else { throw Failure(.damaged) }
        let form = objects.form(of: document)
        // Those filled in before whose look the file leaves to the reader.
        let wanted = form.fields.compactMap { field -> (field: FormField, values: [String])? in
            if let new = values[field.id] { return (field, new) }
            let isBare = field.places.contains { objects.dictionary(objects.dictionary($0.reference)?["/AP"])?["/N"] == nil }
            return isBare && !field.values.isEmpty ? (field, field.values) : nil
        }
        guard values.keys.allSatisfy({ id in form.fields.contains { $0.id == id } }), !wanted.isEmpty else { throw Failure(.nothingSelected) }

        var changes: [String: PDFObjects.Change] = [:], looks: [(place: FormField.Place, state: String?)] = []
        let layer = url("fields.pdf")
        guard let context = CGContext(layer as CFURL, mediaBox: nil, nil) else { throw Failure(.cannotWrite) }
        func change(_ reference: String, _ work: (inout [String: Any]) -> Void) {
            var item = objects.dictionary(reference) ?? [:]
            if case .value(let known as [String: Any])? = changes[reference] { item = known }
            work(&item)
            changes[reference] = .value(item)
        }
        func paint(_ field: FormField, _ place: FormField.Place, _ values: [String], state: String? = nil) {
            var box = CGRect(origin: .zero, size: place.look.size)
            context.beginPage(mediaBox: &box)
            FieldPainter.draw(field, place, values, in: context)
            context.endPage()
            looks.append((place, state))
        }
        for (field, values) in wanted {
            let values = field.maximum.map { most in values.map { String($0.prefix(most)) } } ?? values
            let isTick = field.kind == .check || field.kind == .radio
            change(field.id) { item in
                if isTick { item["/V"] = "/" + (values.first ?? "Off") } else if values.count > 1 { item["/V"] = values.map { "u:" + $0 } } else { item["/V"] = "u:" + (values.first ?? "") }
                // Which rows are chosen, and the same text with styles: old.
                item["/I"] = nil
                item["/RV"] = nil
            }
            for place in field.places {
                guard isTick, let on = place.value else {
                    paint(field, place, values)
                    continue
                }
                change(place.reference) { $0["/AS"] = "/" + (values.contains(on) ? on : "Off") }
                // Its own looks are the maker's; only when it has none.
                if objects.dictionary(objects.dictionary(objects.dictionary(place.reference)?["/AP"])?["/N"])?["/" + on] == nil {
                    paint(field, place, [on], state: on)
                    paint(field, place, [], state: "Off")
                }
            }
        }
        context.closePDF()

        if !looks.isEmpty {
            let drawn = try PDFObjects(of: layer, with: qpdf, in: folder, streams: "field")
            guard drawn.pages.count == looks.count else { throw Failure(.toolFailed, "boxes were lost") }
            let (taken, moved) = objects.taking(drawn)
            changes.merge(taken) { own, _ in own }
            for (page, look) in zip(drawn.pages, looks) {
                guard let content = drawn.dictionary(page)?["/Contents"] as? String, let reference = moved(content) as? String, case .stream(_, let data)? = changes[reference] else {
                    throw Failure(.toolFailed, "a box has no look")
                }
                let size = look.place.look.size, turn = FieldPainter.turned(size, by: look.place.look.turn, into: CGRect(origin: .zero, size: look.place.look.turn % 180 == 0 ? size : CGSize(width: size.height, height: size.width)))
                changes[reference] = .stream(["/Type": "/XObject", "/Subtype": "/Form", "/BBox": [0, 0, size.width, size.height], "/Matrix": [turn.a, turn.b, turn.c, turn.d, turn.tx, turn.ty],
                                              "/Resources": moved(drawn.resources(ofPage: page))], data: data)
                change(look.place.reference) { item in
                    guard let state = look.state else {
                        item["/AP"] = ["/N": reference]
                        return
                    }
                    var states = (item["/AP"] as? [String: Any])?["/N"] as? [String: Any] ?? [:]
                    states["/" + state] = reference
                    item["/AP"] = ["/N": states]
                }
            }
        }
        // Drawn already, and Adobe's second kind of form would show the old
        // entries instead.
        let catalog = objects.catalog, held = catalog["/AcroForm"]
        var own = objects.dictionary(held) ?? [:]
        own["/NeedAppearances"] = nil
        own["/XFA"] = nil
        // With every box in the list: Acrobat goes by that alone.
        let listed = (objects.value(own["/Fields"]) as? [Any] ?? []).compactMap { $0 as? String }
        own["/Fields"] = form.fields.map { objects.root(of: $0.id) }.reduce(into: listed) { if !$0.contains($1) { $0.append($1) } }
        if let reference = held as? String { changes[reference] = .value(own) } else if let reference = objects.catalogReference {
            changes[reference] = .value(catalog.merging(["/AcroForm": own]) { $1 })
        }
        try objects.write(changes, to: output, with: qpdf, in: folder)
        try check(output, pages: file.pageCount)
        if let protection = file.protection { try protect(output, like: protection) }
    }
}
