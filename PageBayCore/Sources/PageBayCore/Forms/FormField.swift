import CoreGraphics
import Foundation

/// The form of a document, as far as it can be filled in here.
public struct Form: Codable, Equatable, Sendable {
    public var fields: [FormField] = []
    /// Boxes that are worked out from others in a way that is not known here:
    /// scripts do not run.
    public var hasCalculations = false
    /// Made with a technique only Adobe's own programs can show.
    public var isForeign = false
    /// The fields that are worked out, in the order to do so.
    var order: [String] = []

    public init() {}
}

/// One thing to fill in. It may be on the page in more than one place.
public struct FormField: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: Codable, Equatable, Sendable {
        /// `cells`: a box for each letter.
        case text(isMultiline: Bool, isPassword: Bool, cells: Int?)
        case check
        /// One of several.
        case radio
        case choice(allowsOther: Bool)
        case list(allowsSeveral: Bool)
    }

    public struct Option: Codable, Equatable, Sendable {
        /// What is written in the file.
        public var value: String
        public var title: String

        public init(value: String, title: String) { (self.value, self.title) = (value, title) }
    }

    public struct Place: Codable, Equatable, Sendable {
        /// From 1.
        public var page: Int
        /// On the upright page, from 0 to 1, from the lower left.
        public var box: CGRect
        /// Of a tick or a choice: the value it stands for.
        public var value: String?
        var reference: String
        var look: FieldLook
        /// Of the box as one reads it, in points.
        public var size: CGSize { look.size }
        /// How far it is turned on the upright page, against the clock.
        public var turn: Int
    }

    /// The object it is in the file.
    public var id: String
    public var name: String
    /// What the maker of the form says it is for.
    public var hint: String?
    public var kind: Kind
    /// Empty when nothing is filled in or ticked.
    public var values: [String]
    public var options: [Option]
    public var places: [Place]
    public var isLocked: Bool
    public var isRequired: Bool
    public var maximum: Int?
    var rule: FieldRule?

    /// What there is to read in it.
    public func text(for values: [String]) -> String {
        values.map { value in options.first { $0.value == value }?.title ?? rule?.shown(value) ?? value }.joined(separator: ", ")
    }
}

/// What a box looks like apart from what is in it.
struct FieldLook: Codable, Equatable, Sendable {
    /// Of the box as one reads it, in points.
    var size: CGSize
    /// How far it is turned on the page, against the clock.
    var turn: Int
    var fill: [Double]
    var edge: [Double]
    var edgeWidth: Double
    var isRound: Bool
    var font: String
    /// 0: as large as fits.
    var fontSize: Double
    var ink: [Double]
    /// 0 left, 1 middle, 2 right.
    var alignment: Int
}

extension PDFObjects {
    /// The outermost field a box belongs to.
    func root(of box: String) -> String {
        var root = box, steps = 0
        while steps < 32, let parent = dictionary(root)?["/Parent"] as? String { (root, steps) = (parent, steps + 1) }
        return root
    }

    /// Every box people can fill in, in the order of the pages.
    func form(of document: CGPDFDocument) -> Form {
        let form = dictionary(catalog["/AcroForm"]) ?? [:]
        var result = Form()
        // Which page each box is on, and how that page is turned.
        var pageOf: [String: Int] = [:], order: [String: Int] = [:]
        for (index, page) in pages.enumerated() {
            for note in value(dictionary(page)?["/Annots"]) as? [Any] ?? [] {
                if let reference = note as? String, pageOf[reference] == nil { (pageOf[reference], order[reference]) = (index, order.count) }
            }
        }
        let inherited = ["/FT", "/Ff", "/V", "/DA", "/Q", "/MaxLen", "/Opt"]
        var seen: Set<String> = []

        func walk(_ reference: String, _ above: [String: Any], _ name: String, _ depth: Int) {
            guard depth < 32, seen.insert(reference).inserted, let own = dictionary(reference) else { return }
            var facts = above
            for key in inherited { if let item = own[key] { facts[key] = item } }
            let name = [name, text(own["/T"]) ?? ""].filter { !$0.isEmpty }.joined(separator: ".")
            let kids = (value(own["/Kids"]) as? [Any] ?? []).compactMap { $0 as? String }
            let below = kids.filter { dictionary($0)?["/T"] != nil }
            below.forEach { walk($0, facts, name, depth + 1) }
            guard below.isEmpty else { return }
            let boxes = own["/Rect"] != nil ? [reference] : kids
            if let field = field(reference, own, facts, name, boxes, pageOf, form, document) { result.fields.append(field) }
        }
        for field in value(form["/Fields"]) as? [Any] ?? [] { if let reference = field as? String { walk(reference, form.filter { ["/DA", "/Q"].contains($0.key) }, "", 0) } }
        // Some programs forget to list them, macOS's own among them.
        for (reference, _) in order.sorted(by: { $0.value < $1.value }) where !seen.contains(reference) && dictionary(reference)?["/Subtype"] as? String == "/Widget" {
            walk(root(of: reference), form.filter { ["/DA", "/Q"].contains($0.key) }, "", 0)
        }
        result.fields.sort { (order[$0.places[0].reference] ?? 0) < (order[$1.places[0].reference] ?? 0) }
        result.isForeign = result.fields.isEmpty && form["/XFA"] != nil
        readRules(&result, order: (value(form["/CO"]) as? [Any] ?? []).compactMap { $0 as? String })
        return result
    }

    private func readRules(_ form: inout Form, order: [String]) {
        let names = form.fields.map { (name: $0.name, id: $0.id) }
        for index in form.fields.indices {
            let field = form.fields[index]
            // With the box, where the field is an object of its own.
            guard let actions = dictionary(dictionary(field.id)?["/AA"]) ?? field.places.lazy.compactMap({ self.dictionary(self.dictionary($0.reference)?["/AA"]) }).first else { continue }
            func script(_ key: String) -> String? { text(dictionary(actions[key])?["/JS"]) }
            form.fields[index].rule = FieldRule(calculation: order.contains(field.id) ? script("/C") : nil, format: script("/F")) { name in names.filter { $0.name == name || $0.name.hasPrefix(name + ".") }.map(\.id) }
        }
        form.order = order.filter { id in form.fields.contains { $0.id == id && $0.isCalculated } }
        form.hasCalculations = form.order.count < order.count
    }

    private func field(_ reference: String, _ own: [String: Any], _ facts: [String: Any], _ name: String, _ boxes: [String], _ pageOf: [String: Int],
                       _ form: [String: Any], _ document: CGPDFDocument) -> FormField? {
        let flags = value(facts["/Ff"]) as? Int ?? 0
        func flag(_ bit: Int) -> Bool { flags & 1 << (bit - 1) != 0 }
        let maximum = value(facts["/MaxLen"]) as? Int
        let kind: FormField.Kind
        switch value(facts["/FT"]) as? String {
        case "/Tx":
            // Files to attach, which a paper form does not have either.
            if flag(21) { return nil }
            kind = .text(isMultiline: flag(13), isPassword: flag(14), cells: flag(25) && !flag(13) && !flag(14) ? maximum.flatMap { $0 > 0 ? $0 : nil } : nil)
        case "/Btn":
            // Buttons that do something.
            if flag(17) { return nil }
            kind = flag(16) ? .radio : .check
        case "/Ch": kind = flag(18) ? .choice(allowsOther: flag(19)) : .list(allowsSeveral: flag(22))
        default: return nil
        }

        let options = (value(facts["/Opt"]) as? [Any] ?? []).compactMap { item -> FormField.Option? in
            if let pair = value(item) as? [Any], pair.count == 2, let own = text(pair[0]), let title = text(pair[1]) { return .init(value: own, title: title) }
            return text(item).map { .init(value: $0, title: $0) }
        }
        var places: [FormField.Place] = []
        for box in boxes {
            guard let index = pageOf[box], let widget = dictionary(box), let page = document.page(at: index + 1), let rect = rectangle(widget["/Rect"]),
                  ((value(widget["/F"]) as? Int ?? 0) & 0b10_0010) == 0 else { continue }
            let size = Recogniser.uprightSize(of: page)
            let seen = rect.applying(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
            guard seen.width > 1, seen.height > 1 else { continue }
            var on: String?
            if kind == .check || kind == .radio {
                // One look only, not one for each state: a drawing itself.
                let looks = dictionary(dictionary(widget["/AP"])?["/N"]) ?? [:]
                on = (looks["/BBox"] == nil ? looks : [:]).keys.sorted().first { $0 != "/Off" }.map { String($0.dropFirst()) } ?? "Yes"
            }
            let look = look(of: widget, facts, rect, form)
            places.append(.init(page: index + 1, box: CGRect(x: seen.minX / size.width, y: seen.minY / size.height, width: seen.width / size.width, height: seen.height / size.height),
                                value: on, reference: box, look: look, turn: ((look.turn - Int(page.rotationAngle)) % 360 + 360) % 360))
        }
        guard !places.isEmpty else { return nil }
        let filled: [String]
        if kind == .check || kind == .radio {
            let state = (value(facts["/V"]) as? String).map { String($0.dropFirst()) } ?? ""
            filled = state.isEmpty || state == "Off" ? [] : [state]
        } else if let several = value(facts["/V"]) as? [Any] { filled = several.compactMap(text) } else { filled = text(facts["/V"]).flatMap { $0.isEmpty ? nil : [$0] } ?? [] }
        return FormField(id: reference, name: name, hint: text(own["/TU"]), kind: kind, values: filled, options: options, places: places,
                         isLocked: flag(1), isRequired: flag(2), maximum: maximum.flatMap { $0 > 0 ? $0 : nil })
    }

    func rectangle(_ item: Any?) -> CGRect? {
        guard let numbers = (value(item) as? [Any])?.compactMap({ (value($0) as? NSNumber)?.doubleValue }), numbers.count == 4 else { return nil }
        return CGRect(x: min(numbers[0], numbers[2]), y: min(numbers[1], numbers[3]), width: abs(numbers[2] - numbers[0]), height: abs(numbers[3] - numbers[1]))
    }

    private func look(of widget: [String: Any], _ facts: [String: Any], _ rect: CGRect, _ form: [String: Any]) -> FieldLook {
        let marks = dictionary(widget["/MK"]) ?? [:], turn = ((value(marks["/R"]) as? Int ?? 0) % 360 + 360) % 360
        func numbers(_ item: Any?) -> [Double] { (value(item) as? [Any] ?? []).compactMap { (value($0) as? NSNumber)?.doubleValue } }
        let edge = numbers(marks["/BC"]), style = dictionary(widget["/BS"])
        let width = (value(style?["/W"]) as? NSNumber)?.doubleValue ?? 1

        // "/Helv 12 Tf 0 g": how text in it is to be written.
        var font = "Helvetica", size = 0.0, ink = [0.0], open: [String] = []
        for word in (text(widget["/DA"] ?? facts["/DA"]) ?? "").split(whereSeparator: \.isWhitespace).map(String.init) {
            switch word {
            case "Tf":
                size = open.last.flatMap(Double.init) ?? 0
                if let name = open.dropLast().last { font = (value(dictionary(dictionary(dictionary(form["/DR"])?["/Font"])?[name])?["/BaseFont"]) as? String).map { String($0.dropFirst()) } ?? String(name.dropFirst()) }
            case "g", "rg", "k": ink = open.compactMap(Double.init)
            default:
                open.append(word)
                continue
            }
            open = []
        }
        // Round buttons draw their edge as a ring.
        let isRound = (value(facts["/Ff"]) as? Int ?? 0) & 1 << 15 != 0 && text(marks["/CA"]) ?? "l" == "l"
        return FieldLook(size: turn % 180 == 0 ? rect.size : CGSize(width: rect.height, height: rect.width), turn: turn, fill: numbers(marks["/BG"]), edge: edge,
                         edgeWidth: edge.isEmpty ? 0 : width, isRound: isRound, font: font, fontSize: abs(size), ink: ink, alignment: value(widget["/Q"] ?? facts["/Q"]) as? Int ?? 0)
    }
}
