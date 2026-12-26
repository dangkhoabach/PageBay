import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

public enum PaperSize: String, Codable, CaseIterable, Sendable {
    /// The page is as large as the picture.
    case picture, a4, letter

    var size: CGSize? { [.a4: CGSize(width: 595, height: 842), .letter: CGSize(width: 612, height: 792)][self] }
}

public struct PictureExport: Codable, Equatable, Sendable {
    public enum Format: String, Codable, CaseIterable, Sendable { case jpeg, png }

    public var format: Format
    public var resolution: Int

    public init(format: Format = .jpeg, resolution: Int = 200) {
        self.format = format
        self.resolution = resolution
    }
}

enum Pictures {
    /// How many pages a picture makes. Scanners and fax machines put a whole
    /// document into one TIFF; in other kinds the first picture is the picture.
    static func count(in source: CGImageSource) -> Int {
        CGImageSourceGetType(source) as String? == UTType.tiff.identifier ? CGImageSourceGetCount(source) : min(1, CGImageSourceGetCount(source))
    }

    /// One page per picture. On paper, a wide picture gets a wide page.
    /// Returns the number of pages.
    @discardableResult
    static func write(_ files: [URL], paper: PaperSize, margin: Double, to output: URL, progress: (Int, Int) -> Void = { _, _ in }) throws -> Int {
        guard !files.isEmpty else { throw Failure(.nothingSelected) }
        guard let context = CGContext(output as CFURL, mediaBox: nil, nil) else { throw Failure(.cannotWrite) }
        let pictures = files.flatMap { file in
            let count = CGImageSourceCreateWithURL(file as CFURL, nil).map(count) ?? 1
            return (0..<max(1, count)).map { (file: file, place: $0) }
        }
        for (index, (file, place)) in pictures.enumerated() {
            try autoreleasepool {
                guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                      let image = CGImageSourceCreateImageAtIndex(source, place, nil) else { throw Failure(.notAnImage) }
                let facts = CGImageSourceCopyPropertiesAtIndex(source, place, nil) as? [CFString: Any] ?? [:]
                let orientation = facts[kCGImagePropertyOrientation] as? Int ?? 1
                let upright = orientation >= 5 ? CGSize(width: image.height, height: image.width) : CGSize(width: image.width, height: image.height)

                var page: CGSize, place: CGRect
                if let sheet = paper.size {
                    page = upright.width > upright.height ? CGSize(width: sheet.height, height: sheet.width) : sheet
                    let room = CGSize(width: max(1, page.width - 2 * margin), height: max(1, page.height - 2 * margin))
                    let scale = min(room.width / upright.width, room.height / upright.height)
                    let size = CGSize(width: upright.width * scale, height: upright.height * scale)
                    place = CGRect(x: (page.width - size.width) / 2, y: (page.height - size.height) / 2, width: size.width, height: size.height)
                } else {
                    // Phones write 72 dpi into every photo: anything that low is
                    // no size at all, and the page is made as wide as A4.
                    let claimed = facts[kCGImagePropertyDPIWidth] as? Double ?? 72
                    let scale = claimed > 100 ? 72 / claimed : 595 / upright.width
                    let size = CGSize(width: upright.width * scale, height: upright.height * scale)
                    page = CGSize(width: size.width + 2 * margin, height: size.height + 2 * margin)
                    place = CGRect(origin: CGPoint(x: margin, y: margin), size: size)
                }
                var box = CGRect(origin: .zero, size: page)
                context.beginPage(mediaBox: &box)
                context.translateBy(x: place.minX, y: place.minY)
                context.concatenate(turn(orientation, place.size))
                let isTurned = orientation >= 5
                context.draw(stored(image, of: source, file),
                             in: CGRect(x: 0, y: 0, width: isTurned ? place.height : place.width, height: isTurned ? place.width : place.height))
                context.endPage()
            }
            progress(index + 1, pictures.count)
        }
        context.closePDF()
        return pictures.count
    }

    /// The picture as it goes into a PDF. A JPEG keeps its own pixels; other
    /// kinds would be stored without compression, many times larger.
    private static func stored(_ image: CGImage, of source: CGImageSource, _ file: URL) -> CGImage {
        let isJPEG = CGImageSourceGetType(source) as String? == UTType.jpeg.identifier, isClear = ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let kept = isJPEG ? withoutNotes(file) : (image.bitsPerPixel == 1 || isClear || isDrawing(source) ? image : nil)
        return kept ?? jpeg(image) ?? image
    }

    /// A picture for a page that is there already, and what turns it upright
    /// in a square of one.
    static func open(_ path: String) throws -> (image: CGImage, size: CGSize, turn: CGAffineTransform) {
        let file = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Failure(.notAnImage) }
        let orientation = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])?[kCGImagePropertyOrientation] as? Int ?? 1
        return (stored(image, of: source, file), orientation >= 5 ? CGSize(width: image.height, height: image.width) : CGSize(width: image.width, height: image.height), turn(orientation, CGSize(width: 1, height: 1)))
    }

    /// The same JPEG without what the camera wrote about it, such as where the
    /// photo was taken: a PDF would carry all of it along, unseen.
    private static func withoutNotes(_ file: URL) -> CGImage? {
        guard let bytes = try? Data(contentsOf: file), bytes.starts(with: [0xFF, 0xD8]) else { return nil }
        var kept = Data([0xFF, 0xD8]), index = 2
        while index + 4 <= bytes.count, bytes[index] == 0xFF {
            let marker = bytes[index + 1]
            // The picture itself starts here. What follows its end is a second
            // one or a film, with notes of its own.
            if marker == 0xDA {
                var end = index
                while end + 1 < bytes.count, bytes[end] != 0xFF || bytes[end + 1] != 0xD9 {
                    // Between the scans of a picture are more parts like those
                    // before it; in a scan the byte is followed by these.
                    let isPart = end + 3 < bytes.count && bytes[end] == 0xFF && bytes[end + 1] != 0 && bytes[end + 1] != 0xFF && !(0xD0...0xD7).contains(bytes[end + 1])
                    end += isPart ? 2 + (Int(bytes[end + 2]) << 8 | Int(bytes[end + 3])) : 1
                }
                kept += bytes[index..<min(end + 2, bytes.count)]
                guard let provider = CGDataProvider(data: kept as CFData) else { return nil }
                return CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            }
            let end = index + 2 + (Int(bytes[index + 2]) << 8 | Int(bytes[index + 3]))
            guard end <= bytes.count else { return nil }
            // Of the free-form parts only the size, the colour profile and
            // the kind of colours matter to a reader.
            if !(0xE0...0xEF).contains(marker) && marker != 0xFE || [0xE0, 0xE2, 0xEE].contains(marker) { kept += bytes[index..<end] }
            index = end
        }
        return nil
    }

    /// PNG holds screenshots and drawings, which JPEG would smear.
    private static func isDrawing(_ source: CGImageSource) -> Bool { CGImageSourceGetType(source) as String? == UTType.png.identifier }

    private static func jpeg(_ image: CGImage) -> CGImage? {
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(target), let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// EXIF's eight orientations, for a picture that fills `size` once upright.
    private static func turn(_ orientation: Int, _ size: CGSize) -> CGAffineTransform {
        let (w, h) = (size.width, size.height)
        return switch orientation {
        case 2: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)
        case 3: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case 4: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
        case 5: CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: w, ty: h)
        case 6: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: h)
        case 7: CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case 8: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: w, ty: 0)
        default: .identity
        }
    }

    /// Every page as a picture, the way it looks on screen, annotations included.
    static func export(_ file: URL, _ options: PictureExport, name: (Int) -> URL, progress: (Int, Int) -> Void) throws -> [URL] {
        guard let document = PDFDocument(url: file), let pages = CGPDFDocument(file as CFURL) else { throw Failure(.damaged) }
        return try (0..<document.pageCount).map { index in
            let url = name(index)
            try autoreleasepool {
                guard let page = document.page(at: index), let facts = pages.page(at: index + 1) else { throw Failure(.damaged) }
                let size = Recogniser.uprightSize(of: facts), scale = min(Double(options.resolution) / 72, 12000 / max(size.width, size.height, 1))
                let width = max(1, Int((size.width * scale).rounded())), height = max(1, Int((size.height * scale).rounded()))
                guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
                else { throw Failure(.toolFailed, "no memory for a page") }
                context.setFillColor(gray: 1, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                context.interpolationQuality = .high
                context.scaleBy(x: scale, y: scale)
                page.draw(with: .cropBox, to: context)
                let type: UTType = options.format == .png ? .png : .jpeg
                guard let image = context.makeImage(),
                      let target = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { throw Failure(.cannotWrite) }
                CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.85, kCGImagePropertyDPIWidth: options.resolution,
                                                           kCGImagePropertyDPIHeight: options.resolution] as CFDictionary)
                guard CGImageDestinationFinalize(target) else { throw Failure(.cannotWrite) }
            }
            progress(index + 1, document.pageCount)
            return url
        }
    }
}
