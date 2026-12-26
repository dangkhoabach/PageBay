import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A picture for a Word file.
struct PagePicture {
    var data: Data
    var isJPEG: Bool

    init(data: Data, isJPEG: Bool) {
        self.data = data
        self.isJPEG = isJPEG
    }

    /// A part of a page, as one sees it.
    init?(_ frame: CGRect, of page: CGPDFPage, transform: CGAffineTransform) {
        let scale = min(4, 2400 / max(frame.width, frame.height, 1))
        guard let context = Self.context(Int(frame.width * scale), Int(frame.height * scale)) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -frame.minX, y: -frame.minY)
        context.concatenate(transform)
        context.drawPDFPage(page)
        guard let data = context.makeImage().flatMap(Self.png) else { return nil }
        self.init(data: data, isJPEG: false)
    }

    /// A picture of a page with its own pixels, turned the way it stands there.
    init?(_ picture: DrawnPicture) {
        guard let stream = picture.stream, let facts = CGPDFStreamGetDictionary(stream) else { return nil }
        let t = picture.transform, isPlain = abs(t.b) < 0.01 && abs(t.c) < 0.01 && t.a > 0 && t.d > 0
        var format = CGPDFDataFormat.raw
        guard let data = CGPDFStreamCopyData(stream, &format) as Data? else { return nil }
        let hasMask = facts.stream("SMask") != nil || facts.stream("Mask") != nil || facts.array("Mask") != nil
        if format == .jpegEncoded, isPlain, !hasMask, facts.array("Decode") == nil, let source = CGImageSourceCreateWithData(data as CFData, nil),
           let kind = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])?[kCGImagePropertyColorModel] as? String, kind != kCGImagePropertyColorModelCMYK as String {
            self.init(data: data, isJPEG: true)
            return
        }
        let own = format == .raw ? Self.image(facts, data) : CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        guard var image = own else { return nil }
        if let mask = facts.stream("SMask"), let maskFacts = CGPDFStreamGetDictionary(mask), let maskData = CGPDFStreamCopyData(mask, &format) as Data?,
           let shape = format == .raw ? Self.image(maskFacts, maskData, isMask: true) : CGImageSourceCreateWithData(maskData as CFData, nil).flatMap({ CGImageSourceCreateImageAtIndex($0, 0, nil) }) {
            image = image.masking(shape) ?? image
        }
        // Through a context: the right way up, and in colours every program
        // knows.
        let turned = isPlain ? CGSize(width: image.width, height: image.height) : {
            let along = hypot(t.a, t.b), up = hypot(t.c, t.d), scale = max(Double(image.width) / max(along, 0.1), Double(image.height) / max(up, 0.1))
            return CGSize(width: picture.frame.width * scale, height: picture.frame.height * scale)
        }()
        let shrink = min(1, 4000 / max(turned.width, turned.height, 1)), size = CGSize(width: max(1, turned.width * shrink), height: max(1, turned.height * shrink))
        guard let context = Self.context(Int(size.width), Int(size.height)) else { return nil }
        context.interpolationQuality = .high
        context.scaleBy(x: size.width / picture.frame.width, y: size.height / picture.frame.height)
        context.translateBy(x: -picture.frame.minX, y: -picture.frame.minY)
        context.concatenate(t)
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let made = context.makeImage() else { return nil }
        // Photographs would be large as PNG.
        if !hasMask, isPlain, format != .raw, let jpeg = Self.encoded(made, .jpeg) { self.init(data: jpeg, isJPEG: true) } else if let png = Self.png(made) { self.init(data: png, isJPEG: false) } else { return nil }
    }

    private static func context(_ width: Int, _ height: Int) -> CGContext? {
        guard width > 0, height > 0, width * height < 60_000_000 else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func png(_ image: CGImage) -> Data? { encoded(image, .png) }

    private static func encoded(_ image: CGImage, _ kind: UTType) -> Data? {
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, kind.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(target) ? data as Data : nil
    }

    /// Pixels as a PDF has them.
    private static func image(_ facts: CGPDFDictionaryRef, _ data: Data, isMask: Bool = false) -> CGImage? {
        guard let width = facts.integer("Width") ?? facts.integer("W"), let height = facts.integer("Height") ?? facts.integer("H"), width > 0, height > 0, width < 60_000, height < 60_000 else { return nil }
        let isStencil = facts.boolean("ImageMask") == true, bits = isStencil ? 1 : facts.integer("BitsPerComponent") ?? 8
        var space = CGColorSpaceCreateDeviceGray(), decode = facts.array("Decode").map { list in (0..<list.count).map { CGFloat(list.number(at: $0) ?? 0) } }
        func named(_ name: String?) -> CGColorSpace? {
            switch name {
            case "DeviceGray", "CalGray", "G": CGColorSpaceCreateDeviceGray()
            case "DeviceRGB", "CalRGB", "RGB": CGColorSpace(name: CGColorSpace.sRGB)
            case "DeviceCMYK", "CMYK": CGColorSpaceCreateDeviceCMYK()
            default: nil
            }
        }
        func listed(_ list: CGPDFArrayRef) -> CGColorSpace? {
            if list.name(at: 0) == "ICCBased" { return [1: named("DeviceGray"), 3: named("DeviceRGB"), 4: named("DeviceCMYK")][list.stream(at: 1).flatMap(CGPDFStreamGetDictionary)?.integer("N") ?? 3] ?? nil }
            return named(list.name(at: 0))
        }
        if isStencil {
            // Painted where the pixel is nought.
            decode = decode?.first == 1 ? [1, 0] : nil
        } else if !isMask {
            if let list = facts.array("ColorSpace") {
                if list.name(at: 0) == "Indexed" || list.name(at: 0) == "I" {
                    guard let base = list.array(at: 1).flatMap(listed) ?? named(list.name(at: 1)), let last = list.number(at: 2), let table = list.stream(at: 3)?.data ?? list.string(at: 3),
                          (0...255).contains(last), table.count >= (Int(last) + 1) * base.numberOfComponents, let own = CGColorSpace(indexedBaseSpace: base, last: Int(last), colorTable: [UInt8](table)) else { return nil }
                    space = own
                } else {
                    guard let own = listed(list) else { return nil }
                    space = own
                }
            } else if let own = named(facts.name("ColorSpace") ?? facts.name("CS")) { space = own } else { return nil }
        }
        let components = space.model == .indexed ? 1 : space.numberOfComponents, row = (width * components * bits + 7) / 8
        guard data.count >= row * height, let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: bits, bitsPerPixel: bits * components, bytesPerRow: row, space: space, bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider, decode: decode, shouldInterpolate: true, intent: .defaultIntent)
    }
}
