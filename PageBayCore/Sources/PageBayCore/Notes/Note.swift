import CoreGraphics
import Foundation

/// Something laid on a page that can be taken off again: a highlight, a few
/// words, a drawing, a stamp, a link. Places are in the page's own measures.
public struct Note: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: Codable, Equatable, Sendable {
        case highlight([Quad]), underline([Quad]), strike([Quad])
        /// A small sign; its words are read beside the page.
        case sticker
        case text(font: String, size: Double)
        case ink([[CGPoint]])
        case box, oval
        case line(from: CGPoint, to: CGPoint, isArrow: Bool)
        /// Its words in a frame, with a second, smaller line.
        case stamp(below: String)
        case picture(path: String)
        case link(Target)
        /// Of a kind PageBay does not make: it can only be taken away, and a
        /// stamp moved.
        case other(String)
    }

    public enum Target: Codable, Equatable, Sendable {
        /// From 1, and how high on the page.
        case page(Int, top: Double?)
        case web(String)
    }

    /// The corners around some words, as one reads them: lower left, lower
    /// right, upper right, upper left.
    public struct Quad: Codable, Equatable, Sendable {
        public var a: CGPoint, b: CGPoint, c: CGPoint, d: CGPoint

        public init(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) { (self.a, self.b, self.c, self.d) = (a, b, c, d) }

        /// Of a box on a page that is turned by so much to be read.
        public init(_ box: CGRect, turn: Int = 0) {
            let corners = [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)], first = ((turn / 90) % 4 + 4) % 4
            self.init(corners[first], corners[(first + 1) % 4], corners[(first + 2) % 4], corners[(first + 3) % 4])
        }

        public var bounds: CGRect { CGRect(around: [a, b, c, d]) }
    }

    /// Its object in the file, or a name of its own when it is new.
    public var id: String
    /// From 1.
    public var page: Int
    public var kind: Kind
    /// Of the kinds that have no points of their own.
    public var frame: CGRect
    /// How the page is turned to be read: 0, 90, 180 or 270.
    public var turn: Int
    /// Red, green and blue.
    public var ink: [Double]
    public var fill: [Double]?
    public var width: Double
    public var opacity: Double
    public var words: String
    public var author: String?
    public var date: Date?

    public init(id: String = UUID().uuidString, page: Int, kind: Kind, frame: CGRect = .zero, turn: Int = 0, ink: [Double] = [1, 0.8, 0.2], fill: [Double]? = nil, width: Double = 2, opacity: Double = 1, words: String = "", date: Date? = Date()) {
        self.id = id
        self.page = page
        self.kind = kind
        self.frame = frame
        self.turn = turn
        self.ink = ink
        self.fill = fill
        self.width = width
        self.opacity = opacity
        self.words = words
        self.date = date
    }

    public var isNew: Bool { !id.hasSuffix(" R") && !id.hasPrefix("@") }

    /// Everything it covers.
    public var bounds: CGRect {
        switch kind {
        case .highlight(let quads): CGRect(around: quads.map(\.bounds)).insetBy(dx: -1, dy: -1)
        case .underline(let quads), .strike(let quads): CGRect(around: quads.map(\.bounds)).insetBy(dx: -2, dy: -2)
        case .ink(let strokes): CGRect(around: strokes.flatMap(\.self)).insetBy(dx: -width, dy: -width)
        case .line(let from, let to, let isArrow): CGRect(around: [from, to]).insetBy(dx: -width * (isArrow ? 4 : 1) - 1, dy: -width * (isArrow ? 4 : 1) - 1)
        case .sticker, .text, .box, .oval, .stamp, .picture, .link, .other: frame
        }
    }

    /// Words that are marked stay with their words.
    public var canMove: Bool {
        switch kind {
        case .highlight, .underline, .strike: false
        case .other(let name): name == "Stamp"
        default: true
        }
    }

    public var canGrow: Bool {
        switch kind {
        case .highlight, .underline, .strike, .sticker: false
        default: canMove
        }
    }

    public mutating func move(by way: CGVector) {
        func moved(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x + way.dx, y: point.y + way.dy) }
        frame = frame.offsetBy(dx: way.dx, dy: way.dy)
        switch kind {
        case .ink(let strokes): kind = .ink(strokes.map { $0.map(moved) })
        case .line(let from, let to, let isArrow): kind = .line(from: moved(from), to: moved(to), isArrow: isArrow)
        default: break
        }
    }

    /// Gives it other bounds; what is drawn in them grows along.
    public mutating func fit(into new: CGRect) {
        let old = bounds, (across, up) = (new.width / max(old.width, 0.1), new.height / max(old.height, 0.1))
        switch kind {
        case .ink(let strokes): kind = .ink(strokes.map { $0.map { CGPoint(x: new.minX + ($0.x - old.minX) * across, y: new.minY + ($0.y - old.minY) * up) } })
        default: frame = new
        }
    }
}

/// An entry of the outline.
public struct OutlineItem: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var title: String
    /// nil for one that leads nowhere, or out of the document.
    public var page: Int?
    public var top: Double?
    public var isOpen: Bool
    public var kids: [OutlineItem]
    /// Its place in the file's outline, counted from the top with all below.
    var origin: Int?

    public init(title: String, page: Int?, top: Double? = nil, isOpen: Bool = true, kids: [OutlineItem] = []) {
        id = UUID()
        self.title = title
        self.page = page
        self.top = top
        self.isOpen = isOpen
        self.kids = kids
    }
}

/// What lies on the pages of a file, or what is to be done about it.
public struct Annotations: Codable, Equatable, Sendable {
    /// To write: those that are new or changed.
    public var notes: [Note]
    /// To write: those that go.
    public var removed: [String]
    /// To write: nil leaves the outline as it is.
    public var outline: [OutlineItem]?

    public init(notes: [Note] = [], removed: [String] = [], outline: [OutlineItem]? = nil) {
        self.notes = notes
        self.removed = removed
        self.outline = outline
    }
}

extension CGRect {
    init(around points: [CGPoint]) {
        let xs = points.map(\.x), ys = points.map(\.y)
        self.init(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0))
    }

    init(around boxes: [CGRect]) { self = boxes.dropFirst().reduce(boxes.first ?? .zero) { $0.union($1) } }
}
