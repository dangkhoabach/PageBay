import CoreGraphics
import Foundation

/// A box of a form that is being made: a new one, or one the file has.
public struct FormBox: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: Codable, Equatable, Sendable {
        case text
        /// Text on several lines.
        case paragraph
        /// A place for each letter.
        case cells(Int)
        /// Other programs check what is typed: 31/12/2026.
        case date
        case check
        /// One of those with the same name, and the value it stands for.
        case radio(value: String)
        case choice(allowsOther: Bool)
        case list(allowsSeveral: Bool)
        case signature
    }

    /// Any name for a new one; the object it is in the file otherwise.
    public var id: String
    /// From 1.
    public var page: Int
    /// On the upright page, from 0 to 1, from the lower left.
    public var frame: CGRect
    public var kind: Kind
    /// Made from the words beside it when it is empty.
    public var name: String
    /// Shown by other programs when one points at it, and read aloud.
    public var hint: String?
    public var isRequired: Bool
    public var isLocked: Bool
    public var options: [FormField.Option]
    /// What is in it to begin with. Of a tick or a choice, any value but none.
    public var values: [String]
    /// How many letters fit in.
    public var maximum: Int?
    /// 0: as large as fits.
    public var fontSize: Double
    /// 0 left, 1 middle, 2 right.
    public var alignment: Int
    public var hasFrame: Bool

    public init(id: String = UUID().uuidString, page: Int, frame: CGRect, kind: Kind, name: String = "", hint: String? = nil, isRequired: Bool = false, isLocked: Bool = false,
                options: [FormField.Option] = [], values: [String] = [], maximum: Int? = nil, fontSize: Double = 0, alignment: Int = 0, hasFrame: Bool = false) {
        (self.id, self.page, self.frame, self.kind, self.name, self.hint, self.isRequired, self.isLocked) = (id, page, frame, kind, name, hint, isRequired, isLocked)
        (self.options, self.values, self.maximum, self.fontSize, self.alignment, self.hasFrame) = (options, values, maximum, fontSize, alignment, hasFrame)
    }

    /// As one to fill in, on a page that is `size` large and turned by `turn`.
    /// `old` is what the file has.
    func field(on size: CGSize, turn: Int = 0, old: (field: FormField, place: FormField.Place)? = nil) -> (field: FormField, place: FormField.Place) {
        // Some lie on their side; on another page they stand up.
        let leaning = old.map { $0.place.page == page ? $0.place.turn : 0 } ?? 0, (width, height) = (frame.width * size.width, frame.height * size.height)
        let own = leaning % 180 == 0 ? CGSize(width: width, height: height) : CGSize(width: height, height: width)
        var look = old?.place.look ?? FieldLook(size: own, turn: turn, fill: [], edge: [], edgeWidth: 0, isRound: false, font: "Helvetica", fontSize: 0, ink: [0], alignment: 0)
        (look.turn, look.size, look.fontSize, look.alignment) = ((turn + leaning) % 360, own, fontSize, alignment)
        if hasFrame != (look.edgeWidth > 0) { (look.edge, look.edgeWidth) = hasFrame ? ([0], 0.75) : ([], 0) }
        var value: String?, sort = FormField.Kind.text(isMultiline: false, isPassword: false, cells: nil), maximum = maximum
        switch kind {
        case .text: if case .text(_, true, _)? = old?.field.kind { sort = old!.field.kind }
        case .date, .signature: break
        case .paragraph: sort = .text(isMultiline: true, isPassword: false, cells: nil)
        case .cells(let count): (sort, maximum) = (.text(isMultiline: false, isPassword: false, cells: max(1, count)), max(1, count))
        case .check: (sort, value) = (.check, old?.place.value ?? "Yes")
        case .radio(let own): (sort, value, look.isRound) = (.radio, own, old?.place.look.isRound ?? true)
        case .choice(let allowsOther): sort = .choice(allowsOther: allowsOther)
        case .list(let allowsSeveral): sort = .list(allowsSeveral: allowsSeveral)
        }
        var values = values
        if let value { values = values.isEmpty ? [] : [value] } else if let maximum { values = values.map { String($0.prefix(maximum)) } }
        let place = FormField.Place(page: page, box: frame, value: value, reference: old?.place.reference ?? id, look: look, turn: leaning)
        return (FormField(id: old?.field.id ?? id, name: name, hint: hint, kind: sort, values: values, options: options, places: [place], isLocked: isLocked, isRequired: isRequired, maximum: maximum, rule: old?.field.rule), place)
    }
}

extension FieldPainter {
    /// A box that is being made, on a page that is `size` large, with the
    /// lower left corner of the box at zero.
    public static func draw(_ box: FormBox, on size: CGSize, in context: CGContext) {
        let (field, place) = box.field(on: size)
        draw(field, place, field.values, in: context)
    }
}
