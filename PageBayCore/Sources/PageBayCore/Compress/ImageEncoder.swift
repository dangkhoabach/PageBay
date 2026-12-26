import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Reads an image out of a PDF and makes smaller data for it.
enum ImageEncoder {
    struct Encoded {
        var data: Data
        /// The entries of the image's dictionary that describe the data.
        var entries: [String: Any]
    }

    /// nil for anything that would not come out right: masks, CMYK, palettes,
    /// custom decoding. Those stay as they are.
    /// The document is read by one thread at a time; the picture is opened here
    /// and not at each use.
    static func decode(_ image: PlacedImage, _ dictionary: [String: Any], _ objects: PDFObjects, _ reading: NSLock) -> CGImage? {
        guard (objects.value(dictionary["/ImageMask"]) as? Bool) != true, dictionary["/Decode"] == nil, dictionary["/Mask"] == nil,
              objects.value(dictionary["/BitsPerComponent"]) as? Int ?? 8 == 8,
              let width = dictionary["/Width"] as? Int, let height = dictionary["/Height"] as? Int,
              let components = components(dictionary["/ColorSpace"], objects) else { return nil }
        var format = CGPDFDataFormat.raw
        guard let data = reading.withLock({ CGPDFStreamCopyData(image.stream, &format) }) else { return nil }
        guard format == .raw else {
            guard let source = CGImageSourceCreateWithData(data, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        guard CFDataGetLength(data) >= width * height * components, let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8 * components, bytesPerRow: width * components,
                       space: components == 3 ? sRGB : grey, bitmapInfo: [], provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }

    private static func components(_ space: Any?, _ objects: PDFObjects) -> Int? {
        switch objects.value(space) {
        case let name as String: return ["/DeviceRGB": 3, "/DeviceGray": 1][name]
        case let parts as [Any]:
            switch parts.first as? String {
            case "/ICCBased": return (objects.dictionary(parts.last)?["/N"] as? Int).flatMap { [1, 3].contains($0) ? $0 : nil }
            case "/CalRGB": return 3
            case "/CalGray": return 1
            default: return nil
            }
        default: return nil
        }
    }

    static func jpeg(_ image: CGImage, scale: Double, quality: Double, isGrey: Bool) -> Encoded? {
        guard let small = draw(image, scale: scale, grey: isGrey), let data = jpegData(small, quality: quality) else { return nil }
        return Encoded(data: data, entries: ["/Width": small.width, "/Height": small.height, "/BitsPerComponent": 8,
                                                     "/Filter": "/DCTDecode", "/ColorSpace": isGrey ? "/DeviceGray" : "/DeviceRGB"])
    }

    static func jpegData(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(target) ? data as Data : nil
    }

    /// The picture as a JPEG, in grey when there is no colour in it.
    static func jpeg(_ image: CGImage, quality: Double) -> CGImage? {
        guard let encoded = jpeg(image, scale: 1, quality: quality, isGrey: !hasColour(image)), let provider = CGDataProvider(data: encoded.data as CFData) else { return nil }
        return CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Black and white, one bit a pixel, in fax compression.
    static func blackAndWhite(_ image: CGImage, scale: Double) -> Encoded? {
        guard let small = draw(image, scale: scale, grey: true), let pixels = small.dataProvider?.data as Data? else { return nil }
        let width = small.width, height = small.height, stride = small.bytesPerRow, row = (width + 7) / 8
        var bits = Data(count: row * height)
        let black = threshold(pixels, width: width, height: height, stride: stride)
        bits.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
            for y in 0..<height { for x in 0..<width where !black[y * width + x] { out[y * row + x / 8] |= 0x80 >> (x % 8) } }
        }
        return fax(bits, width: width, height: height)
    }

    /// Pixels of one bit, 1 for white.
    static func fax(_ bits: Data, width: Int, height: Int) -> Encoded? {
        let row = (width + 7) / 8
        guard let provider = CGDataProvider(data: bits as CFData),
              let page = CGImage(width: width, height: height, bitsPerComponent: 1, bitsPerPixel: 1, bytesPerRow: row, space: grey,
                                 bitmapInfo: [], provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        let file = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(file, UTType.tiff.identifier as CFString, 1, nil) else { return nil }
        let fax = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 4]] as CFDictionary
        CGImageDestinationAddImage(target, page, fax)
        guard CGImageDestinationFinalize(target), let strip = faxStrip(of: file as Data) else { return nil }
        return Encoded(data: strip, entries: [
            "/Width": width, "/Height": height, "/BitsPerComponent": 1, "/Filter": "/CCITTFaxDecode", "/ColorSpace": "/DeviceGray",
            "/DecodeParms": ["/K": -1, "/Columns": width, "/Rows": height, "/BlackIs1": true] as [String: Any],
        ])
    }

    /// The compressed data inside a TIFF file, when it is a single strip.
    private static func faxStrip(of tiff: Data) -> Data? {
        let little = tiff.first == 0x49
        func number(_ offset: Int, _ size: Int) -> Int {
            guard offset + size <= tiff.count else { return 0 }
            return (0..<size).reduce(0) { $0 | Int(tiff[offset + (little ? $1 : size - 1 - $1)]) << (8 * $1) }
        }
        let directory = number(4, 4)
        var start = 0, length = 0, strips = 0
        for index in 0..<number(directory, 2) {
            let entry = directory + 2 + index * 12
            let value = number(entry + 2, 2) == 3 ? number(entry + 8, 2) : number(entry + 8, 4)
            if number(entry, 2) == 273 { start = value; strips = number(entry + 4, 4) }
            if number(entry, 2) == 279 { length = value }
        }
        guard strips == 1, length > 0, start + length <= tiff.count else { return nil }
        return tiff.subdata(in: start..<start + length)
    }

    /// A pixel is black when it is clearly darker than its surroundings, so a
    /// shadow across the paper does not turn into a black patch.
    private static func threshold(_ pixels: Data, width: Int, height: Int, stride: Int) -> [Bool] {
        let radius = max(8, width / 60)
        // Runs over on a very large page, which does no harm: the difference
        // between two sums still comes out right.
        var sums = [UInt32](repeating: 0, count: (width + 1) * (height + 1))
        var black = [Bool](repeating: false, count: width * height)
        pixels.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            for y in 0..<height {
                var line: UInt32 = 0
                for x in 0..<width {
                    line &+= UInt32(p[y * stride + x])
                    sums[(y + 1) * (width + 1) + x + 1] = sums[y * (width + 1) + x + 1] &+ line
                }
            }
            for y in 0..<height {
                let top = max(0, y - radius), bottom = min(height, y + radius + 1)
                for x in 0..<width {
                    let left = max(0, x - radius), right = min(width, x + radius + 1)
                    let sum = sums[bottom * (width + 1) + right] &- sums[top * (width + 1) + right]
                        &- sums[bottom * (width + 1) + left] &+ sums[top * (width + 1) + left]
                    let average = Double(sum) / Double((bottom - top) * (right - left)), value = Double(p[y * stride + x])
                    black[y * width + x] = value < 60 || value < average * 0.82
                }
            }
        }
        return black
    }

    private static func draw(_ image: CGImage, scale: Double, grey isGrey: Bool) -> CGImage? {
        let width = max(1, Int((Double(image.width) * scale).rounded())), height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: isGrey ? grey : sRGB,
                                      bitmapInfo: isGrey ? 0 : CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// Looks for a stamp or a coloured signature on a small copy: scanners
    /// save plain black text as colour pictures too.
    static func hasColour(_ image: CGImage) -> Bool {
        if image.colorSpace?.model == .monochrome { return false }
        let width = 240, height = 320
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: sRGB,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return true }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return true }
        var coloured = 0
        for index in 0..<width * height {
            let (red, green, blue) = (Int(pixels[index * 4]), Int(pixels[index * 4 + 1]), Int(pixels[index * 4 + 2]))
            if max(red, green, blue) - min(red, green, blue) > 40 { coloured += 1 }
        }
        return coloured * 4000 > width * height
    }

    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let grey = CGColorSpaceCreateDeviceGray()
}
