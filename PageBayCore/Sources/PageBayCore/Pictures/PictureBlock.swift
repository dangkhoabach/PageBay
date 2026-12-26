import CoreGraphics
import Foundation

/// Where a picture stands on a page, whatever its own pixels are: as one sees
/// it, turned by less than half a quarter.
public struct PicturePlacement: Codable, Equatable, Sendable {
    /// Its middle on the upright page, from 0 to 1, from the lower left.
    public var center: CGPoint
    /// Before it is turned, as shares of the page's width and height.
    public var size: CGSize
    /// In degrees against the clock.
    public var angle: Double
    /// Left and right changed places since it was read.
    public var isFlipped: Bool

    public init(center: CGPoint, size: CGSize, angle: Double = 0, isFlipped: Bool = false) {
        self.center = center
        self.size = size
        self.angle = angle
        self.isFlipped = isFlipped
    }

    /// Its corners on a page of that size, from the lower left one against the
    /// clock.
    public func corners(on page: CGSize) -> [CGPoint] {
        [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)].map { $0.applying(transform(on: page)) }
    }

    /// From a square of one to the page.
    public func transform(on page: CGSize) -> CGAffineTransform {
        CGAffineTransform(translationX: -0.5, y: -0.5).concatenating(CGAffineTransform(scaleX: size.width * page.width * (isFlipped ? -1 : 1), y: size.height * page.height))
            .concatenating(CGAffineTransform(rotationAngle: angle * .pi / 180)).concatenating(CGAffineTransform(translationX: center.x * page.width, y: center.y * page.height))
    }

    /// As much of the place as a picture of that shape fills.
    func fitted(_ shape: CGSize, on page: CGSize) -> PicturePlacement {
        var fitted = self
        let scale = min(size.width * page.width / shape.width, size.height * page.height / shape.height)
        fitted.size = CGSize(width: shape.width * scale / page.width, height: shape.height * scale / page.height)
        return fitted
    }

    func isClose(to other: PicturePlacement) -> Bool {
        zip([center.x, center.y, size.width, size.height, angle / 100], [other.center.x, other.center.y, other.size.width, other.size.height, other.angle / 100]).allSatisfy { abs($0 - $1) < 0.001 }
    }
}

/// A picture of a page, as it is there.
public struct PictureBlock: Codable, Equatable, Identifiable, Sendable {
    /// Its place among the pictures of the page, the lowest first.
    public var id: Int
    public var placement: PicturePlacement
    /// Its own width and height.
    public var pixels: CGSize
    /// Most of the page is under it: a scan, or the ground everything else
    /// stands on.
    public var fillsPage: Bool
    /// Part of a text: it cannot be changed alone.
    public var isLocked: Bool
}

/// What is to become of a picture, or a picture where there was none.
public struct PictureEdit: Codable, Equatable, Sendable {
    public enum Order: String, Codable, CaseIterable, Sendable { case kept, front, back }

    /// From 1.
    public var page: Int
    /// nil for a new one, which comes to the front unless told otherwise.
    public var picture: Int?
    /// Where it was: another place means another file.
    public var before: PicturePlacement?
    /// Where it is to be; nil to take it away.
    public var placement: PicturePlacement?
    /// Of the picture to put there, which is made to fit in.
    public var file: String?
    public var order: Order

    public init(page: Int, picture: Int?, before: PicturePlacement? = nil, placement: PicturePlacement?, file: String? = nil, order: Order = .kept) {
        self.page = page
        self.picture = picture
        self.before = before
        self.placement = placement
        self.file = file
        self.order = order
    }
}

extension PageGlyphs {
    /// The pictures one can see something of.
    var shownPictures: [(picture: DrawnPicture, block: PictureBlock)] {
        let sheet = CGRect(origin: .zero, size: size)
        var shown: [(picture: DrawnPicture, block: PictureBlock)] = []
        for picture in pictures {
            let t = picture.transform
            var width = hypot(t.a, t.b), height = hypot(t.c, t.d), angle = atan2(t.b, t.a) * 180 / .pi, center = CGPoint(x: 0.5, y: 0.5).applying(t)
            while angle > 45 { (width, height, angle) = (height, width, angle - 90) }
            while angle <= -45 { (width, height, angle) = (height, width, angle + 90) }
            // A frame that was cut is what one sees of it.
            var seen = picture.frame.intersection(picture.clip)
            if abs(angle) < 0.01, !seen.isNull { (width, height, center, angle) = (seen.width, seen.height, CGPoint(x: seen.midX, y: seen.midY), 0) }
            seen = seen.intersection(sheet)
            guard !seen.isNull, seen.width > 0, seen.height > 0, width > 0.01, height > 0.01 else { continue }
            let facts = streams[picture.place.stream].content.commands[picture.place.command].operands.last, own = picture.stream.flatMap(CGPDFStreamGetDictionary)
            func pixels(_ long: String, _ short: String) -> Double {
                if case .dictionary(let items)? = facts { return (items[short] ?? items[long])?.number ?? 0 }
                return own?.number(long) ?? 0
            }
            let place = PicturePlacement(center: CGPoint(x: center.x / size.width, y: center.y / size.height), size: CGSize(width: width / size.width, height: height / size.height), angle: angle)
            let isLocked = picture.isFixed || abs(t.a * t.d - t.b * t.c) < 1e-6
            let block = PictureBlock(id: shown.count, placement: place, pixels: CGSize(width: pixels("Width", "W"), height: pixels("Height", "H")), fillsPage: seen.width * seen.height > sheet.width * sheet.height * 0.8, isLocked: isLocked)
            shown.append((picture, block))
        }
        return shown
    }
}
