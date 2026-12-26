import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
@testable import PageBayCore

/// Files made on the spot, so that no real document is needed.
final class Samples {
    static let sentences = [
        "Cộng hòa xã hội chủ nghĩa Việt Nam, độc lập, tự do, hạnh phúc.",
        "Biên bản nghiệm thu khối lượng công việc hoàn thành đợt hai.",
        "Hai bên thống nhất các điều khoản dưới đây kể từ ngày ký.",
        "Thời gian nghỉ giữa giờ được tính vào giờ làm việc bình thường.",
        "Tổng giá trị thanh toán đã bao gồm thuế giá trị gia tăng.",
        "The original document stays unchanged on this computer.",
    ]

    let folder: URL
    static let qpdf: URL? = {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let candidates: [String?] = [ProcessInfo.processInfo.environment["PAGEBAY_QPDF"], package.deletingLastPathComponent().appendingPathComponent("build/qpdf").path]
        return candidates.compactMap { $0 }.first(where: FileManager.default.isExecutableFile(atPath:)).map(URL.init(fileURLWithPath:))
    }()
    static let tones = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("PageBayApp/Resources/tones-vi.txt")

    /// The first questions to the system's font service must not come from
    /// several threads at once: some would never get an answer.
    private static let fonts = ["TimesNewRomanPSMT", "TimesNewRomanPS-BoldMT", "Times New Roman", "ArialMT", "Helvetica"].map { CTFontGetSize(CTFontCreateWithName($0 as CFString, 12, nil)) }

    init() {
        _ = Self.fonts
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("PageBayTests-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    func runner() -> JobRunner { JobRunner(root: folder.appendingPathComponent("work"), qpdf: Self.qpdf!, toneTable: Self.tones) }

    /// A file written by hand, object by object; the first is the catalog.
    func raw(_ name: String, _ parts: [String], info: Int? = nil) -> URL {
        let url = url(name), body = "%PDF-1.7\n" + parts.enumerated().map { "\($0.offset + 1) 0 obj\n\($0.element)\nendobj\n" }.joined()
            + "trailer\n<</Root 1 0 R\(info.map { "/Info \($0) 0 R" } ?? "")/Size \(parts.count + 1)>>\n%%EOF\n"
        try! Data(body.utf8).write(to: url)
        return url
    }

    static func stream(_ dictionary: String, _ data: String) -> String { "<<\(dictionary)/Length \(data.utf8.count)>>stream\n\(data)\nendstream" }

    /// Everything in a file, unpacked.
    func plain(_ path: String) throws -> Data {
        let plain = url("plain-\(UUID().uuidString).pdf")
        try QPDF(program: Self.qpdf!).run([path, "--qdf", "--object-streams=disable", plain.path], in: folder)
        return try Data(contentsOf: plain)
    }

    /// Pages with real text; page n starts with "<title> page n".
    func text(_ name: String, pages: Int, title: String = "Alpha") -> URL {
        let url = url(name)
        let context = CGContext(url as CFURL, mediaBox: nil, nil)!
        for page in 1...pages {
            var box = CGRect(x: 0, y: 0, width: 595, height: 842)
            context.beginPage(mediaBox: &box)
            Self.draw(["\(title) page \(page)"] + Self.sentences, in: context, size: 12)
            context.endPage()
        }
        context.closePDF()
        return url
    }

    /// Two pages as a word processor saves them: a whole font, used by its
    /// codes for plain letters and by its numbers for the others, each page with
    /// a name of its own for it.
    func office(_ name: String, _ lines: [(plain: String, other: String)]) -> URL {
        let program = try! Data(contentsOf: URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Arial.ttf")), font = CTFontCreateWithGraphicsFont(CGFont(CGDataProvider(data: program as CFData)!)!, 1000, nil, nil)
        func glyph(_ letter: Int) -> CGGlyph { var (letter, glyph) = (UInt16(letter), CGGlyph()); CTFontGetGlyphsForCharacters(font, &letter, &glyph, 1); return glyph }
        func width(_ glyph: CGGlyph) -> Int { var glyph = glyph; return Int(CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, nil, 1).rounded()) }
        func hex(_ value: Int) -> String { String(format: "%04X", value) }
        let facts = "/Type/FontDescriptor/Flags 32/FontBBox[-665 -325 2000 1040]/ItalicAngle 0/Ascent 905/Descent -212/CapHeight 716/StemV 80", hexed = program.map { String(format: "%02X", $0) }.joined() + ">"
        var parts = ["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[\(lines.indices.map { "\(4 + $0 * 8) 0 R" }.joined(separator: " "))]/Count \(lines.count)/MediaBox[0 0 595 842]>>", Self.stream("/Filter/ASCIIHexDecode/Length1 \(program.count)", hexed)]
        for (index, line) in lines.enumerated() {
            let first = 4 + index * 8, others = Set(line.other.utf16).map(Int.init).sorted()
            let words = "BT /A 12 Tf 60 700 Td (\(line.plain)) Tj /B 12 Tf 0 -100 Td <\(line.other.utf16.map { hex(Int(glyph(Int($0)))) }.joined())> Tj ET"
            let table = "/CIDInit /ProcSet findresource begin 12 dict begin begincmap /CMapName /Own def /CMapType 2 def 1 begincodespacerange <0000> <FFFF> endcodespacerange \(others.count) beginbfchar \(others.map { "<\(hex(Int(glyph($0))))> <\(hex($0))>" }.joined(separator: " ")) endbfchar endcmap end end"
            let names = ["PLAIN\(UnicodeScalar(65 + index)!)+ArialMT", "OTHER\(UnicodeScalar(65 + index)!)+ArialMT"]
            parts += ["<</Type/Page/Parent 2 0 R/Contents \(first + 1) 0 R/Resources<</Font<</A \(first + 2) 0 R/B \(first + 3) 0 R>>>>>>", Self.stream("", words),
                      "<</Type/Font/Subtype/TrueType/BaseFont/\(names[0])/Encoding/WinAnsiEncoding/FirstChar 32/LastChar 126/Widths[\((32...126).map { "\(width(glyph($0)))" }.joined(separator: " "))]/FontDescriptor \(first + 7) 0 R>>",
                      "<</Type/Font/Subtype/Type0/BaseFont/\(names[1])/Encoding/Identity-H/DescendantFonts[\(first + 4) 0 R]/ToUnicode \(first + 5) 0 R>>",
                      "<</Type/Font/Subtype/CIDFontType2/BaseFont/\(names[1])/CIDSystemInfo<</Registry(Adobe)/Ordering(Identity)/Supplement 0>>/CIDToGIDMap/Identity/W[\(others.map { "\(glyph($0))[\(width(glyph($0)))]" }.joined())]/FontDescriptor \(first + 6) 0 R>>",
                      Self.stream("", table), "<<\(facts)/FontName/\(names[1])/FontFile2 3 0 R>>", "<<\(facts)/FontName/\(names[0])/FontFile2 3 0 R>>"]
        }
        return raw(name, parts)
    }

    /// Pages that are pictures of text, like a scanner makes them.
    func scan(_ name: String, pages: Int = 1, resolution: Double = 200, colour: Bool = false, rotation: Int = 0, lossless: Bool = false) -> URL {
        let url = url(name), document = PDFDocument()
        for page in 1...pages {
            let picture = Self.picture(resolution: resolution, colour: colour, title: "Trang số \(page)")
            let data = NSMutableData(), box = CGRect(x: 0, y: 0, width: 595, height: 842)
            let consumer = CGDataConsumer(data: data)!
            var media = box
            let context = CGContext(consumer: consumer, mediaBox: &media, nil)!
            context.beginPage(mediaBox: &media)
            context.draw(lossless ? picture : Self.jpeg(picture, 0.9), in: box)
            context.endPage()
            context.closePDF()
            let made = PDFDocument(data: data as Data)!.page(at: 0)!
            made.rotation = rotation
            document.insert(made, at: document.pageCount)
        }
        document.write(to: url)
        return url
    }

    /// A page drawn by hand, as a PDF or as a scan of one.
    func page(_ name: String, isScan: Bool = false, size: CGSize = CGSize(width: 595, height: 842), _ draw: (CGContext) -> Void) -> URL {
        let url = url(name)
        var box = CGRect(origin: .zero, size: size)
        let context = CGContext(url as CFURL, mediaBox: &box, nil)!
        context.beginPage(mediaBox: &box)
        if isScan {
            let scale = 200 / 72.0, picture = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            picture.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            picture.fill(CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
            picture.scaleBy(x: scale, y: scale)
            draw(picture)
            context.draw(picture.makeImage()!, in: box)
        } else { draw(context) }
        context.endPage()
        context.closePDF()
        return url
    }

    /// A table over three pages, with its head on each.
    func longTable(_ name: String) -> URL {
        let url = url(name), context = CGContext(url as CFURL, mediaBox: nil, nil)!
        for page in 0..<3 {
            var box = CGRect(x: 0, y: 0, width: 595, height: 842)
            context.beginPage(mediaBox: &box)
            Self.table([["STT", "Mã hàng", "Số tiền"]] + (1...28).map { row in ["\(page * 28 + row)", "00\(page * 28 + row)", "\(page * 28 + row).250.000,50"] }, widths: [50, 150, 200], at: CGPoint(x: 72, y: 770), in: context)
            context.endPage()
        }
        context.closePDF()
        return url
    }

    /// A part of a file that is a ZIP archive.
    static func part(_ name: String, of file: URL) throws -> String {
        let tool = Process(), pipe = Pipe()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        tool.arguments = ["-p", file.path, name]
        tool.standardOutput = pipe
        try tool.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        tool.waitUntilExit()
        guard tool.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
        return String(decoding: data, as: UTF8.self)
    }

    static func write(_ text: String, _ x: Double, _ y: Double, _ font: String = "TimesNewRomanPSMT", _ size: Double = 13, in context: CGContext) {
        context.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: CTFontCreateWithName(font as CFString, size, nil)])), context)
    }

    /// Cells from the upper left corner, with their words.
    static func table(_ rows: [[String]], widths: [Double], height: Double = 24, at corner: CGPoint, in context: CGContext) {
        let right = corner.x + widths.reduce(0, +), bottom = corner.y - Double(rows.count) * height
        context.setLineWidth(0.7)
        for row in 0...rows.count { context.strokeLineSegments(between: [CGPoint(x: corner.x, y: corner.y - Double(row) * height), CGPoint(x: right, y: corner.y - Double(row) * height)]) }
        for column in 0...widths.count { let x = corner.x + widths.prefix(column).reduce(0, +); context.strokeLineSegments(between: [CGPoint(x: x, y: corner.y), CGPoint(x: x, y: bottom)]) }
        for (row, cells) in rows.enumerated() { for (column, text) in cells.enumerated() { write(text, corner.x + widths.prefix(column).reduce(0, +) + 6, corner.y - Double(row) * height - 16, in: context) } }
    }

    func photo(_ name: String, type: UTType, width: Int, height: Int, orientation: Int = 1) -> URL {
        let url = url(name)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // Red marks the top left corner of the stored picture.
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: height * 3 / 4, width: width / 4, height: height / 4))
        let target = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(target, context.makeImage()!, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        CGImageDestinationFinalize(target)
        return url
    }

    static func picture(resolution: Double, colour: Bool, title: String) -> CGImage {
        let width = Int(595 * resolution / 72), height = Int(842 * resolution / 72)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: resolution / 72, y: resolution / 72)
        draw([title] + sentences, in: context, size: 13)
        if colour {
            context.setStrokeColor(red: 0.85, green: 0.1, blue: 0.1, alpha: 1)
            context.setLineWidth(5)
            context.strokeEllipse(in: CGRect(x: 380, y: 120, width: 110, height: 110))
        }
        // Paper is never quite even; the same noise each time keeps tests steady.
        let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
        var seed: UInt32 = 7
        for index in 0..<context.bytesPerRow * height where index % 4 != 3 {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            pixels[index] = UInt8(max(0, min(255, Int(pixels[index]) - Int(seed >> 28))))
        }
        return context.makeImage()!
    }

    private static func jpeg(_ image: CGImage, _ quality: Double) -> CGImage {
        let data = NSMutableData()
        let target = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        CGImageDestinationFinalize(target)
        return CGImage(jpegDataProviderSource: CGDataProvider(data: data)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }

    private static func draw(_ lines: [String], in context: CGContext, size: CGFloat) {
        let font = CTFontCreateWithName("Times New Roman" as CFString, size, nil)
        for (index, line) in lines.enumerated() {
            context.textPosition = CGPoint(x: 60, y: 760 - Double(index) * 30)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: [.font: font])), context)
        }
    }
}

func pageText(_ path: String, _ page: Int = 1, password: String? = nil) -> String {
    let document = PDFDocument(url: URL(fileURLWithPath: path))
    if let password { document?.unlock(withPassword: password) }
    return document?.page(at: page - 1)?.string ?? ""
}

/// Largest difference between two pages at 72 dpi, from 0 to 255.
func difference(_ first: URL, _ second: URL, page: Int = 1) -> Int {
    func pixels(_ url: URL) -> [UInt8] {
        let document = PDFDocument(url: url)!, page = document.page(at: page - 1)!
        defer { withExtendedLifetime(document) {} }
        var bytes = [UInt8](repeating: 255, count: 842 * 842)
        bytes.withUnsafeMutableBytes {
            let context = CGContext(data: $0.baseAddress, width: 842, height: 842, bitsPerComponent: 8, bytesPerRow: 842, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
            page.draw(with: .cropBox, to: context)
        }
        return bytes
    }
    return zip(pixels(first), pixels(second)).map { abs(Int($0) - Int($1)) }.max() ?? 255
}

/// An upright page as pixels, `scale` for each point, looked up from the
/// lower left in shares of the page.
struct Drawn {
    private let bytes: [UInt8], width: Int, height: Int

    init(_ path: String, _ page: Int = 1, password: String? = nil, scale: Double = 2) {
        let document = PDFDocument(url: URL(fileURLWithPath: path))!
        if let password { document.unlock(withPassword: password) }
        let page = document.page(at: page - 1)!, box = page.bounds(for: .cropBox), size = page.rotation % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
        let (width, height) = (Int(size.width * scale), Int(size.height * scale))
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        pixels.withUnsafeMutableBytes {
            let context = CGContext(data: $0.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.scaleBy(x: scale, y: scale)
            page.draw(with: .cropBox, to: context)
        }
        (bytes, self.width, self.height) = (pixels, width, height)
        withExtendedLifetime(document) {}
    }

    func color(_ x: Double, _ y: Double) -> [Int] {
        let index = (min(height - 1, Int((1 - y) * Double(height))) * width + min(width - 1, Int(x * Double(width)))) * 4
        return bytes[index..<index + 3].map(Int.init)
    }

    /// Share of the pixels in a part of the page that are not white.
    func ink(_ part: CGRect) -> Double {
        var count = 0, all = 0
        for y in Int((1 - part.maxY) * Double(height))..<Int((1 - part.minY) * Double(height)) {
            for x in Int(part.minX * Double(width))..<Int(part.maxX * Double(width)) {
                all += 1
                if bytes[(y * width + x) * 4..<(y * width + x) * 4 + 3].contains(where: { $0 < 215 }) { count += 1 }
            }
        }
        return Double(count) / Double(max(1, all))
    }
}
