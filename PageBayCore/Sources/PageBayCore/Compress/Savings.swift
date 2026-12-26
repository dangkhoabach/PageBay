import CoreGraphics
import Foundation

/// What a file can do without and still be the same to the last dot.
extension Workspace {
    /// The file with nothing in it twice, its fonts without the letters nobody
    /// wrote with them, and everything packed again.
    func tidied(_ file: OpenedPDF, _ size: Int) throws -> OpenedPDF {
        var objects = try PDFObjects(of: file.url, with: qpdf, in: folder)
        let twins = try objects.withoutTwins(size, qpdf, in: folder), single = url("single.pdf"), tidy = url("tidy-\(UUID().uuidString).pdf")
        if !twins.isEmpty {
            try objects.write(twins, to: single, with: qpdf, in: folder)
            objects = try PDFObjects(of: single, with: qpdf, in: folder)
        }
        defer { try? FileManager.default.removeItem(at: single) }
        guard let document = CGPDFDocument((twins.isEmpty ? file.url : single) as CFURL) else { throw Failure(.damaged) }
        var writer = StreamWriter(objects: objects, changes: objects.withoutPadding, folder: folder)
        if document.numberOfPages == objects.pages.count { try FontTrimmer(objects: objects).trim(nil, of: document, isLarge: true, with: &writer) }
        try objects.write(writer.changes, to: tidy, with: qpdf, in: folder, options: PDFObjects.smallest)
        try check(tidy, pages: file.pageCount)
        return OpenedPDF(url: tidy, pageCount: file.pageCount, protection: file.protection)
    }
}

extension PDFObjects {
    /// Signatures without the zeros behind them. Room is kept for more than most
    /// need, and in a file that is written anew it serves nothing.
    var withoutPadding: [String: Change] {
        all.reduce(into: [:]) { changes, object in
            guard !object.isStream, var item = object.item as? [String: Any], item["/ByteRange"] != nil, let text = item["/Contents"] as? String, text.hasPrefix("b:30"), text.count > 12 else { return }
            let signs = Array(text.utf8.dropFirst(2))
            func number(_ place: Int, _ size: Int) -> Int? { place + size * 2 <= signs.count ? Int(String(decoding: signs[place..<place + size * 2], as: UTF8.self), radix: 16) : nil }
            guard let first = number(2, 1), (0x81...0x84).contains(first), let length = number(4, first - 0x80) else { return }
            let end = 4 + (first - 0x80 + length) * 2
            guard end < signs.count, signs[end...].allSatisfy({ $0 == UInt8(ascii: "0") }) else { return }
            item["/Contents"] = "b:" + String(decoding: signs[..<end], as: UTF8.self)
            changes[object.reference] = .value(item)
        }
    }

    /// The objects that refer to one of several that are the same, referring to
    /// the first of them; none when that saves next to nothing. Files put together from others have their images and
    /// fonts once for each.
    func withoutTwins(_ size: Int, _ qpdf: QPDF, in folder: URL) throws -> [String: Change] {
        // Only what is as long as another has to be read.
        let streams = objects(where: { _, isStream in isStream }), alike = Dictionary(grouping: streams.keys) { Self.words(streams[$0]!, renamed: { _ in "R" }) }.values.filter { $0.count > 1 }.joined()
        guard !alike.isEmpty else { return [:] }
        let sums = try sums(of: Array(alike), qpdf, in: folder)
        let fonts = objects { item, isStream in !isStream && ["/Font", "/FontDescriptor"].contains(item["/Type"] as? String) }
        var first: [String: String] = [:]
        // A font is the same once its letters are.
        for _ in 0..<6 {
            let before = first.count
            var known: [String: String] = [:]
            for (reference, item) in Array(streams.filter { sums[$0.key] != nil }) + Array(fonts) where first[reference] == nil {
                let key = Self.words(item) { first[$0] ?? $0 } + (sums[reference] ?? "")
                guard let other = known[key] else { known[key] = reference; continue }
                let (kept, left) = other.localizedStandardCompare(reference) == .orderedAscending ? (other, reference) : (reference, other)
                known[key] = kept
                first[left] = kept
            }
            for (left, kept) in first { first[left] = first[kept] ?? kept }
            if first.count == before { break }
        }
        // Writing the file once more has to be worth it.
        guard first.keys.reduce(0, { $0 + (value(streams[$1]?["/Length"]) as? Int ?? 0) }) > size / 100 else { return [:] }
        return changing { first[$0] ?? $0 }
    }

    /// A stream of the page tree or of a tagged text is one of its own.
    private func objects(where isWanted: ([String: Any], _ isStream: Bool) -> Bool) -> [String: [String: Any]] {
        all.reduce(into: [:]) { found, object in
            guard let item = object.item as? [String: Any], isWanted(item, object.isStream), !["/Parent", "/StructParent", "/StructParents"].contains(where: { item[$0] != nil }) else { return }
            found[object.reference] = item
        }
    }

    private static func words(_ item: [String: Any], renamed: (String) -> String) -> String {
        func changed(_ item: Any) -> Any {
            switch item {
            case let text as String: text.hasSuffix(" R") ? renamed(text) : text
            case let items as [Any]: items.map(changed)
            case let items as [String: Any]: items.mapValues(changed)
            default: item
            }
        }
        return (try? JSONSerialization.data(withJSONObject: changed(item), options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) } ?? UUID().uuidString
    }
}
