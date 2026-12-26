import CoreGraphics
import Foundation

/// One page of the result: which source it comes from and how it is turned.
public struct PagePick: Codable, Hashable, Sendable {
    public var source: Int
    /// From 1.
    public var page: Int
    /// Clockwise, added to the turn the page already has: 0, 90, 180 or 270.
    public var turn: Int
    /// What is left of the page after its margins were cut, as shares of the
    /// upright page before that turn, from the lower left.
    public var crop: CGRect?
    /// A new page without anything on it, of this size. It has no source.
    public var blank: CGSize?

    public init(source: Int, page: Int, turn: Int = 0, crop: CGRect? = nil, blank: CGSize? = nil) {
        self.source = source
        self.page = page
        self.turn = turn
        self.crop = crop
        self.blank = blank
    }
}

extension Workspace {
    /// Cuts a file into pieces of `size` pages in one go. Asking for them one
    /// by one would read the whole file again for each.
    func cut(_ file: OpenedPDF, every size: Int) throws -> [URL] {
        // An outline of a single page leads nowhere.
        let signposts = size > 1 ? try signposts(of: file) : nil
        let pieces = url("pieces")
        try FileManager.default.createDirectory(at: pieces, withIntermediateDirectories: true)
        try qpdf.run([file.url.path, "--object-streams=generate", "--split-pages=\(size)", pieces.appendingPathComponent("%d.pdf").path], in: folder)
        // Named after their pages with leading zeros, so by name is in order.
        let made = try FileManager.default.contentsOfDirectory(atPath: pieces.path).sorted()
        guard made.count == (file.pageCount + size - 1) / size else { throw Failure(.toolFailed, "\(made.count) pieces") }
        return try made.enumerated().map { index, name in
            let part = url("part-\(index + 1).pdf")
            try FileManager.default.moveItem(at: pieces.appendingPathComponent(name), to: part)
            let count = min(size, file.pageCount - index * size)
            if let signposts, signposts.hasOutline { try guide((1...count).map { PagePick(source: 0, page: index * size + $0) }, through: [signposts], titles: [], in: part) }
            try check(part, pages: count)
            if let protection = file.protection { try protect(part, like: protection) }
            return part
        }
    }

    /// A file with these empty pages, and the picks that take them from it.
    func withBlanks(_ picks: [PagePick], _ files: inout [OpenedPDF]) throws -> [PagePick] {
        guard picks.contains(where: { $0.blank != nil }) else { return picks }
        let file = url("blank.pdf")
        guard let context = CGContext(file as CFURL, mediaBox: nil, nil) else { throw Failure(.cannotWrite) }
        var picks = picks, count = 0
        for index in picks.indices {
            guard let size = picks[index].blank else { continue }
            var box = CGRect(origin: .zero, size: size)
            context.beginPage(mediaBox: &box)
            context.endPage()
            count += 1
            (picks[index].source, picks[index].page) = (files.count, count)
        }
        context.closePDF()
        files.append(OpenedPDF(url: file, pageCount: count, protection: nil))
        return picks
    }

    /// Puts pages together in the given order. The first page's file lends the
    /// result its form and information, as qpdf's primary input; the outlines
    /// of all files come along, under `titles` if there are any.
    func assemble(_ picks: [PagePick], from files: [OpenedPDF], signposts: [Signposts], titles: [String?] = [], to output: URL) throws {
        guard let first = picks.first(where: { $0.blank == nil }) ?? picks.first else { throw Failure(.nothingSelected) }
        guard picks.allSatisfy({ files.indices.contains($0.source) && (1...files[$0.source].pageCount).contains($0.page) }) else {
            throw Failure(.badRange)
        }
        var arguments = [files[first.source].url.path, "--object-streams=generate", "--pages"]
        var index = 0
        while index < picks.count {
            let source = picks[index].source
            let run = picks[index...].prefix { $0.source == source }
            arguments += [source == first.source ? "." : files[source].url.path, PageRanges.text(run.map(\.page))]
            index += run.count
        }
        arguments.append("--")
        for turn in [90, 180, 270] {
            let turned = picks.indices.filter { picks[$0].turn == turn }.map { $0 + 1 }
            if !turned.isEmpty { arguments.append("--rotate=+\(turn):" + PageRanges.text(turned)) }
        }
        try qpdf.run(arguments + [output.path], in: folder)
        try guide(picks, through: signposts, titles: titles, boxes: boxes(of: picks, in: files), in: output)
        try check(output, pages: picks.count)
        if let protection = files[first.source].protection { try protect(output, like: protection) }
    }

    /// Where the margins were cut, in each page's own measures.
    private func boxes(of picks: [PagePick], in files: [OpenedPDF]) throws -> [Int: CGRect] {
        var documents: [Int: CGPDFDocument] = [:], boxes: [Int: CGRect] = [:]
        for (index, pick) in picks.enumerated() {
            guard let crop = pick.crop?.intersection(CGRect(x: 0, y: 0, width: 1, height: 1)), crop.width > 0.02, crop.height > 0.02 else { continue }
            if documents[pick.source] == nil { documents[pick.source] = CGPDFDocument(files[pick.source].url as CFURL) }
            guard let page = documents[pick.source]?.page(at: pick.page) else { throw Failure(.damaged) }
            boxes[index] = page.own(crop)
        }
        return boxes
    }
}
