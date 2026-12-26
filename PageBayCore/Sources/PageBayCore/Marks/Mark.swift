import CoreGraphics
import CoreText
import Foundation

/// Something put on top of the pages of a document.
public enum Mark: Codable, Equatable, Sendable {
    case numbers(Numbers)
    case words(Words)
    case picture(Picture)
    case edges(Edges)

    public struct Numbers: Codable, Equatable, Sendable {
        public enum Position: String, Codable, CodingKeyRepresentable, CaseIterable, Sendable { case topLeft, topCenter, topRight, bottomLeft, bottomCenter, bottomRight }

        /// "{n}" stands for the number and "{total}" for the last one.
        public var format: String
        public var position: Position
        /// The number of the first page that gets one.
        public var first: Int
        /// Pages at the start that get none, such as a cover.
        public var skipped: Int
        /// In points on a sheet as wide as A4.
        public var size: Double

        public init(format: String = "{n}", position: Position = .bottomCenter, first: Int = 1, skipped: Int = 0, size: Double = 11) {
            self.format = format
            self.position = position
            self.first = first
            self.skipped = skipped
            self.size = size
        }

        func text(on page: Int, of count: Int) -> String? {
            guard page > skipped else { return nil }
            return format.replacingOccurrences(of: "{n}", with: String(first + page - skipped - 1))
                .replacingOccurrences(of: "{total}", with: String(first + count - skipped - 1))
        }
    }

    /// Words along the upper and the lower edge of the pages.
    public struct Edges: Codable, Equatable, Sendable {
        public enum Pages: String, Codable, CaseIterable, Sendable { case all, odd, even }

        /// "{n}" and "{total}" as in `Numbers`.
        public var texts: [Numbers.Position: String]
        public var pages: Pages
        public var first: Int
        public var skipped: Int
        public var size: Double

        public init(texts: [Numbers.Position: String] = [:], pages: Pages = .all, first: Int = 1, skipped: Int = 0, size: Double = 9) {
            self.texts = texts
            self.pages = pages
            self.first = first
            self.skipped = skipped
            self.size = size
        }

        /// By the place of the page, not by the number written on it.
        func texts(on page: Int, of count: Int) -> [Numbers.Position: String] {
            guard pages == .all || (page % 2 == 1) == (pages == .odd) else { return [:] }
            return texts.compactMapValues { Numbers(format: $0, first: first, skipped: skipped).text(on: page, of: count) }.filter { !$0.value.allSatisfy(\.isWhitespace) }
        }
    }

    /// Large pale words across the page.
    public struct Words: Codable, Equatable, Sendable {
        public enum Tint: String, Codable, CaseIterable, Sendable { case grey, red, blue }

        public var text: String
        public var tint: Tint
        public var opacity: Double
        public var isDiagonal: Bool
        /// How much of the page's diagonal, or of its width, the words take.
        public var size: Double

        public init(text: String, tint: Tint = .grey, opacity: Double = 0.25, isDiagonal: Bool = true, size: Double = 0.6) {
            self.text = text
            self.tint = tint
            self.opacity = opacity
            self.isDiagonal = isDiagonal
            self.size = size
        }
    }

    /// A signature, a stamp or a logo.
    public struct Picture: Codable, Equatable, Sendable {
        public var path: String
        /// Of the picture on the upright page, from 0 to 1, from the lower left.
        public var center: CGPoint
        /// Share of the page's width.
        public var width: Double
        public var opacity: Double
        /// Leaves the paper it was written on behind.
        public var isCutOut: Bool
        /// nil for every page. Those a document does not have are passed over.
        public var pages: [Int]?

        public init(path: String, center: CGPoint = CGPoint(x: 0.5, y: 0.5), width: Double = 0.3, opacity: Double = 1, isCutOut: Bool = false, pages: [Int]? = nil) {
            self.path = path
            self.center = center
            self.width = width
            self.opacity = opacity
            self.isCutOut = isCutOut
            self.pages = pages
        }
    }
}

/// Draws marks on pages: in the result, and in the app before there is one.
public struct MarkPainter: Sendable {
    private let marks: [(mark: Mark, image: CGImage?)]

    public init(_ marks: [Mark]) throws {
        self.marks = try marks.map { mark in
            guard case .picture(let picture) = mark else { return (mark, nil) }
            guard let image = MarkPicture.open(picture.path, isCutOut: picture.isCutOut) else { throw Failure(.notAnImage) }
            return (mark, image)
        }
    }

    /// With pictures that are open already.
    public init(_ marks: [(mark: Mark, image: CGImage?)]) { self.marks = marks }

    public func covers(_ page: Int, of count: Int) -> Bool {
        marks.contains { mark, _ in
            switch mark {
            case .numbers(let numbers): numbers.text(on: page, of: count) != nil
            case .words(let words): !words.text.isEmpty
            case .picture(let picture): picture.pages?.contains(page) ?? true
            case .edges(let edges): !edges.texts(on: page, of: count).isEmpty
            }
        }
    }

    /// On an upright page of this size whose lower left corner is at zero.
    public func draw(on page: Int, of count: Int, size: CGSize, in context: CGContext) {
        for (mark, image) in marks {
            context.saveGState()
            switch mark {
            case .numbers(let numbers): if let text = numbers.text(on: page, of: count) { draw([numbers.position: text], numbers.size, size, context) }
            case .edges(let edges): draw(edges.texts(on: page, of: count), edges.size, size, context)
            case .words(let words): draw(words, size, context)
            case .picture(let picture):
                if let image, picture.pages?.contains(page) ?? true {
                    context.setAlpha(picture.opacity)
                    context.interpolationQuality = .high
                    context.draw(image, in: Self.frame(of: picture, shape: CGSize(width: image.width, height: image.height), on: size))
                }
            }
            context.restoreGState()
        }
    }

    /// Where a picture of this shape lies on a page.
    public static func frame(of picture: Mark.Picture, shape: CGSize, on page: CGSize) -> CGRect {
        let width = page.width * picture.width, height = width * shape.height / max(1, shape.width)
        return CGRect(x: page.width * picture.center.x - width / 2, y: page.height * picture.center.y - height / 2, width: width, height: height)
    }

    // MARK: - Text

    private func line(_ text: String, _ font: String, _ size: Double, _ color: CGColor) -> (line: CTLine, width: Double, font: CTFont) {
        let font = CTFontCreateWithName(font as CFString, size, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): color]))
        return (line, CTLineGetTypographicBounds(line, nil, nil, nil), font)
    }

    private func draw(_ texts: [Mark.Numbers.Position: String], _ points: Double, _ size: CGSize, _ context: CGContext) {
        // Scans come with pages of any size: always as on a sheet of A4.
        let scale = min(size.width, size.height) / 595, margin = 34 * scale, ink = CGColor(gray: 0.1, alpha: 1)
        for (position, text) in texts {
            let isOnTop = position.rawValue.hasPrefix("top"), beside = texts.keys.count { $0.rawValue.hasPrefix("top") == isOnTop }
            let natural = line(text, "ArialMT", points * scale, ink).width, room = (size.width - 2 * margin) / Double(beside) - (beside > 1 ? 8 * scale : 0)
            // Smaller rather than over its neighbour.
            let (line, width, font) = line(text, "ArialMT", points * scale * min(1, room / max(natural, 0.01)), ink)
            let x = switch position {
            case .topLeft, .bottomLeft: margin
            case .topCenter, .bottomCenter: (size.width - width) / 2
            case .topRight, .bottomRight: size.width - margin - width
            }
            context.textPosition = CGPoint(x: x, y: isOnTop ? size.height - margin * 0.8 - CTFontGetCapHeight(font) : margin * 0.8)
            CTLineDraw(line, context)
        }
    }

    private func draw(_ words: Mark.Words, _ size: CGSize, _ context: CGContext) {
        let color = switch words.tint {
        case .grey: CGColor(srgbRed: 0.35, green: 0.37, blue: 0.42, alpha: words.opacity)
        case .red: CGColor(srgbRed: 0.8, green: 0.1, blue: 0.1, alpha: words.opacity)
        case .blue: CGColor(srgbRed: 0.1, green: 0.3, blue: 0.75, alpha: words.opacity)
        }
        let natural = line(words.text, "Arial-BoldMT", 100, color).width
        guard natural > 0 else { return }
        let room = words.size * (words.isDiagonal ? hypot(size.width, size.height) : size.width)
        // One short word would be taller than the page has room for.
        let (line, width, font) = line(words.text, "Arial-BoldMT", min(100 * room / natural, min(size.width, size.height) * 0.3), color)
        context.translateBy(x: size.width / 2, y: size.height / 2)
        if words.isDiagonal { context.rotate(by: atan2(size.height, size.width)) }
        context.textPosition = CGPoint(x: -width / 2, y: -CTFontGetCapHeight(font) / 2)
        CTLineDraw(line, context)
    }
}

extension Workspace {
    func mark(_ file: OpenedPDF, with marks: [Mark], to output: URL, progress: (Int, Int) -> Void) throws {
        let painter = try MarkPainter(marks), pages = (0..<file.pageCount).filter { painter.covers($0 + 1, of: file.pageCount) }
        guard !pages.isEmpty else { throw Failure(.nothingSelected) }
        let places = try places(for: pages, in: file), layer = url("marks.pdf")
        guard let context = CGContext(layer as CFURL, mediaBox: nil, nil) else { throw Failure(.cannotWrite) }
        for (done, place) in places.enumerated() {
            var box = CGRect(origin: .zero, size: place.size)
            context.beginPage(mediaBox: &box)
            painter.draw(on: place.page + 1, of: file.pageCount, size: place.size, in: context)
            context.endPage()
            progress(done + 1, places.count)
        }
        context.closePDF()
        try lay(layer, over: places, of: file, to: output)
        if let protection = file.protection { try protect(output, like: protection) }
    }
}
