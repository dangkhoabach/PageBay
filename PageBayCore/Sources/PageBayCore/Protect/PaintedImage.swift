import CoreGraphics
import Foundation
import ImageIO

/// Copies of images with nothing left in some places.
enum PaintedImage {
    /// `holes` have four corners each, in the unit square of the image. nil when
    /// the image is of a kind that cannot be written again.
    static func copy(of reference: String, _ stream: CGPDFStreamRef, _ holes: [[CGPoint]], _ writer: inout StreamWriter) throws -> String? {
        guard let (kept, data) = emptied(reference, stream, holes, writer.objects) else { return nil }
        var facts = kept
        let own = CGPDFStreamGetDictionary(stream)
        // The shape of what was there is in its mask as well.
        for key in ["SMask", "Mask"] {
            guard let mask = own?.stream(key) else { continue }
            guard let source = facts["/" + key] as? String, let copy = try copy(of: source, mask, holes, &writer) else { return nil }
            facts["/" + key] = copy
        }
        return try writer.add(data, facts)
    }

    private static func emptied(_ reference: String, _ stream: CGPDFStreamRef, _ holes: [[CGPoint]], _ objects: PDFObjects) -> (facts: [String: Any], data: Data)? {
        guard let all = objects.dictionary(reference), let width = objects.value(all["/Width"]) as? Int, let height = objects.value(all["/Height"]) as? Int,
              width > 0, height > 0, width < 60_000, height < 60_000, width * height < 120_000_000, all["/Matte"] == nil, all["/SMaskInData"] == nil else { return nil }
        var facts = all.filter { ["/Type", "/Subtype", "/Width", "/Height", "/ImageMask", "/BitsPerComponent", "/ColorSpace", "/Decode", "/Interpolate", "/Intent", "/SMask", "/Mask"].contains($0.key) }
        var format = CGPDFDataFormat.raw
        guard let packed = CGPDFStreamCopyData(stream, &format) as Data? else { return nil }
        let isStencil = objects.value(all["/ImageMask"]) as? Bool == true
        if format == .raw {
            let bits = isStencil ? 1 : objects.value(all["/BitsPerComponent"]) as? Int ?? 0, inks = isStencil ? 1 : inks(all["/ColorSpace"], objects), row = (width * bits * inks + 7) / 8
            guard bits > 0, inks > 0, packed.count >= row * height else { return nil }
            var pixels = Data(packed.prefix(row * height))
            empty(&pixels, width, height, row, bits * inks, holes)
            if bits * inks == 1, let fax = ImageEncoder.fax(pixels, width: width, height: height) {
                facts.merge(fax.entries.filter { ["/Filter", "/DecodeParms"].contains($0.key) }) { $1 }
                return (facts, fax.data)
            }
            return (facts, pixels)
        }
        // Its own numbers, whatever colours they stand for.
        let inks = isStencil ? 0 : all["/ColorSpace"] == nil && format == .JPEG2000 ? -1 : inks(all["/ColorSpace"], objects)
        guard let source = CGImageSourceCreateWithData(packed as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width == width, image.height == height, image.bitsPerComponent == 8,
              [.none, .noneSkipLast].contains(image.alphaInfo), let space = image.colorSpace, [1, 3].contains(space.numberOfComponents), space.model != .indexed, inks == space.numberOfComponents || inks == -1,
              objects.dictionary(all["/ColorSpace"]) == nil, (objects.value(all["/ColorSpace"]) as? [Any])?.first as? String != "/Indexed", (all["/Mask"] as? [Any]) == nil, var pixels = image.dataProvider?.data as Data? else { return nil }
        empty(&pixels, width, height, image.bytesPerRow, image.bitsPerPixel, holes)
        let plain = space.numberOfComponents == 1 ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: pixels as CFData), let made = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: image.bitsPerPixel, bytesPerRow: image.bytesPerRow, space: plain, bitmapInfo: image.bitmapInfo, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let jpeg = ImageEncoder.jpegData(made, quality: 0.9) else { return nil }
        facts["/Filter"] = "/DCTDecode"
        if inks == -1 { facts["/ColorSpace"] = space.numberOfComponents == 1 ? "/DeviceGray" : "/DeviceRGB" }
        facts["/BitsPerComponent"] = 8
        return (facts, jpeg)
    }

    /// Numbers in one pixel, or 0 for a space nobody knows.
    private static func inks(_ space: Any?, _ objects: PDFObjects) -> Int {
        switch objects.value(space) {
        case let name as String: return ["/DeviceGray": 1, "/DeviceRGB": 3, "/DeviceCMYK": 4][name] ?? 0
        case let parts as [Any]:
            switch parts.first as? String {
            case "/ICCBased": return objects.dictionary(parts.last)?["/N"] as? Int ?? 0
            case "/Indexed", "/Separation", "/CalGray", "/DeviceGray": return 1
            case "/CalRGB", "/Lab", "/DeviceRGB": return 3
            case "/DeviceCMYK": return 4
            case "/DeviceN": return parts.count > 1 ? (objects.value(parts[1]) as? [Any])?.count ?? 0 : 0
            default: return 0
            }
        default: return 0
        }
    }

    private static func empty(_ pixels: inout Data, _ width: Int, _ height: Int, _ row: Int, _ depth: Int, _ holes: [[CGPoint]]) {
        // The first row of an image is its upper one.
        let holes = holes.map { $0.map { CGPoint(x: $0.x * Double(width), y: (1 - $0.y) * Double(height)) } }
        pixels.withUnsafeMutableBytes { bytes in
            for y in 0..<height {
                for hole in holes {
                    guard let span = span(hole, y, width) else { continue }
                    let first = span.lowerBound * depth, end = span.upperBound * depth
                    var bit = first
                    while bit < end {
                        if bit % 8 == 0, end - bit >= 8 {
                            let count = (end - bit) / 8
                            memset(bytes.baseAddress! + y * row + bit / 8, 0, count)
                            bit += count * 8
                        } else {
                            bytes[y * row + bit / 8] &= ~(0x80 >> UInt8(bit % 8))
                            bit += 1
                        }
                    }
                }
            }
        }
    }

    /// The pixels of a row that a hole has a part of.
    private static func span(_ hole: [CGPoint], _ row: Int, _ width: Int) -> Range<Int>? {
        let top = Double(row), bottom = top + 1
        var low = Double.infinity, high = -Double.infinity
        for index in 0..<4 {
            let (a, b) = (hole[index], hole[(index + 1) % 4]), rise = b.y - a.y
            var (from, to) = (0.0, 1.0)
            if abs(rise) < 1e-9 { guard (top...bottom).contains(a.y) else { continue } } else {
                (from, to) = (max(0, min((top - a.y) / rise, (bottom - a.y) / rise)), min(1, max((top - a.y) / rise, (bottom - a.y) / rise)))
                guard from <= to else { continue }
            }
            for share in [from, to] { (low, high) = (min(low, a.x + (b.x - a.x) * share), max(high, a.x + (b.x - a.x) * share)) }
        }
        let first = max(0, min(Double(width), low.rounded(.down))), end = max(0, min(Double(width), high.rounded(.up)))
        return first < end ? Int(first)..<Int(end) : nil
    }
}
