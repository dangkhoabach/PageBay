import CoreGraphics
import Foundation

public enum CompressionLevel: String, Codable, CaseIterable, Sendable {
    case light, medium, strong
    /// Scanned pages become black and white; everything else as `medium`.
    case blackAndWhite

    var resolution: Double { [.light: 165, .medium: 130, .strong: 100, .blackAndWhite: 130][self]! }
    var quality: Double { [.light: 0.42, .medium: 0.35, .strong: 0.3, .blackAndWhite: 0.35][self]! }
}

public struct CompressionResult: Codable, Equatable, Sendable {
    public var before: Int
    public var after: Int
    /// What was used in the end; nil when the file was already as small as it gets.
    public var level: CompressionLevel?
}

/// Makes the images of one file smaller. Text, forms, links and an earlier
/// recognition stay, because only the image data is exchanged.
struct Compressor {
    private let workspace: Workspace
    private let file: OpenedPDF
    private let originalSize: Int
    private let objects: PDFObjects
    private let document: CGPDFDocument
    private let images: [PlacedImage]
    /// Size of the file rewritten by qpdf with every image left alone.
    private let rewritten: Int

    init(_ file: OpenedPDF, originalSize: Int, in workspace: Workspace) throws {
        self.workspace = workspace
        self.file = file
        self.originalSize = originalSize
        objects = try PDFObjects(of: file.url, with: workspace.qpdf, in: workspace.folder)
        guard let document = CGPDFDocument(file.url as CFURL) else { throw Failure(.damaged) }
        self.document = document
        // Page order, so that a sample is spread over the document.
        images = PlacedImages(in: document, objects: objects).images.values.sorted {
            $0.reference.localizedStandardCompare($1.reference) == .orderedAscending
        }
        let plain = workspace.url("rewritten.pdf")
        try objects.write([:], to: plain, with: workspace.qpdf, in: workspace.folder, options: PDFObjects.smallest)
        rewritten = fileSize(plain)
        try? FileManager.default.removeItem(at: plain)
    }

    /// An image ready to be written smaller, decoded once for every level.
    private struct Prepared {
        var dictionary: [String: Any]
        let picture: CGImage
        let isGrey: Bool
        let size: Int
    }

    private func prepare(_ image: PlacedImage, _ reading: NSLock) -> Prepared? {
        guard let dictionary = objects.dictionary(image.reference), let old = objects.value(dictionary["/Length"]) as? Int,
              let picture = ImageEncoder.decode(image, dictionary, objects, reading) else { return nil }
        return Prepared(dictionary: dictionary, picture: picture, isGrey: !ImageEncoder.hasColour(picture), size: old)
    }

    /// Only a picture that fills the page is a scan.
    private static func isBlackAndWhite(_ level: CompressionLevel, _ image: PlacedImage) -> Bool { level == .blackAndWhite && image.coverage > 0.8 }

    private func smaller(_ image: PlacedImage, _ prepared: Prepared, _ level: CompressionLevel) -> (dictionary: [String: Any], data: Data)? {
        let encoded = Self.isBlackAndWhite(level, image)
            ? ImageEncoder.blackAndWhite(prepared.picture, scale: min(1, 200 / image.resolution))
            : ImageEncoder.jpeg(prepared.picture, scale: min(1, level.resolution / image.resolution), quality: level.quality, isGrey: prepared.isGrey)
        guard let encoded, encoded.data.count < prepared.size else { return nil }
        var dictionary = prepared.dictionary
        for key in ["/DecodeParms", "/Length", "/Intent"] { dictionary[key] = nil }
        dictionary.merge(encoded.entries) { $1 }
        return (dictionary, encoded.data)
    }

    /// Several images at once, as many as there are fast cores and as fit in
    /// memory: an open A4 scan at 300 dpi takes 35 MB.
    private func forEach(_ indices: [Int], _ body: @Sendable (Int) -> Void) {
        let largest = indices.map { index -> Int in
            let dictionary = objects.dictionary(images[index].reference)
            return (dictionary?["/Width"] as? Int ?? 0) * (dictionary?["/Height"] as? Int ?? 0) * 4
        }.max() ?? 0
        let workers = max(1, min(indices.count, ProcessInfo.processInfo.activeProcessorCount / 2 + 1, 600_000_000 / max(1, largest)))
        let queue = Shared(indices[...])
        DispatchQueue.concurrentPerform(iterations: workers) { _ in
            while let index = queue.change({ $0.popFirst() }) { autoreleasepool { body(index) } }
        }
    }

    /// Small documents are measured image by image; in long ones a spread
    /// sample of images stands for the rest.
    func estimate(_ levels: [CompressionLevel], sample: Int = 12) -> [SizeEstimate] {
        let sizes = images.map { objects.value(objects.dictionary($0.reference)?["/Length"]) as? Int ?? 0 }
        let step = max(1, Double(images.count) / Double(sample))
        let picked = Set(images.count <= sample ? Array(images.indices) : (0..<sample).map { Int((Double($0) + 0.5) * step) })
        // What each picture tried out comes to, level by level.
        let results = Shared([Int: [Int]]()), reading = NSLock(), work = Unchecked(self)
        forEach(picked.sorted()) { index in
            let image = work.value.images[index]
            var after = [Int](repeating: sizes[index], count: levels.count)
            if let prepared = work.value.prepare(image, reading) {
                for (place, level) in levels.enumerated() {
                    // Black and white leaves what is not a scan as `medium` does.
                    if level == .blackAndWhite, !Self.isBlackAndWhite(level, image), let medium = levels[..<place].firstIndex(of: .medium) {
                        after[place] = after[medium]
                    } else {
                        after[place] = autoreleasepool { work.value.smaller(image, prepared, level)?.data.count } ?? sizes[index]
                    }
                }
            }
            results.change { $0[index] = after }
        }
        let after = results.value, seen = picked.reduce(0) { $0 + sizes[$1] }, all = sizes.reduce(0, +)
        return levels.enumerated().map { place, level in
            let saved = after.reduce(0) { $0 + sizes[$1.key] - $1.value[place] }
            let share = seen > 0 ? Double(saved) / Double(seen) : 0
            var pages = [Int](repeating: 0, count: file.pageCount)
            for index in images.indices where pages.indices.contains(images[index].firstPage) {
                pages[images[index].firstPage] += after[index]?[place] ?? Int(Double(sizes[index]) * (1 - share))
            }
            let total = rewritten - Int(share * Double(all))
            return SizeEstimate(level: level, bytes: min(originalSize, max(total, 0)), pictures: pages, sample: picked.count, isExact: picked.count == images.count)
        }
    }

    /// Returns false, and leaves nothing behind, when the result would not be
    /// smaller than the original.
    func write(_ level: CompressionLevel, to output: URL, progress: @escaping (Int, Int) -> Void) throws -> Bool {
        let results = Shared<(streams: [String: PDFObjects.Change], done: Int, hasFailed: Bool)>(([:], 0, false)), reading = NSLock()
        defer { images.indices.forEach { try? FileManager.default.removeItem(at: workspace.url("image-\($0)")) } }
        let work = Unchecked((self, progress))
        forEach(Array(images.indices)) { index in
            let (compressor, progress) = work.value, image = compressor.images[index]
            var stream: PDFObjects.Change?, hasFailed = false
            if let prepared = compressor.prepare(image, reading), let result = compressor.smaller(image, prepared, level) {
                let data = compressor.workspace.url("image-\(index)")
                stream = .stream(result.dictionary, data: data)
                hasFailed = (try? result.data.write(to: data)) == nil
            }
            let made = Unchecked(stream)
            // Told one after the other, so that the count never goes back.
            results.change {
                $0.streams[image.reference] = made.value
                $0.done += 1
                $0.hasFailed = $0.hasFailed || hasFailed
                progress($0.done, compressor.images.count)
            }
        }
        let (streams, _, hasFailed) = results.value
        guard !hasFailed else { throw Failure(.cannotWrite) }
        try objects.write(streams, to: output, with: workspace.qpdf, in: workspace.folder, options: PDFObjects.smallest)
        try workspace.check(output, pages: file.pageCount)
        if let protection = file.protection { try workspace.protect(output, like: protection) }
        if fileSize(output) < originalSize { return true }
        try? FileManager.default.removeItem(at: output)
        return false
    }
}

/// Something a few threads change, one at a time.
final class Shared<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value { lock.withLock { stored } }

    @discardableResult
    func change<Answer>(_ edit: (inout Value) -> Answer) -> Answer {
        lock.lock()
        defer { lock.unlock() }
        return edit(&stored)
    }
}

/// What is only read while the threads run.
private struct Unchecked<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
