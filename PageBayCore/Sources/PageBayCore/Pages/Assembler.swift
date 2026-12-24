import Foundation

/// One page of the result: which source it comes from and how it is turned.
public struct PagePick: Codable, Hashable, Sendable {
    public var source: Int
    /// From 1.
    public var page: Int
    /// Clockwise, added to the turn the page already has: 0, 90, 180 or 270.
    public var turn: Int

    public init(source: Int, page: Int, turn: Int = 0) {
        self.source = source
        self.page = page
        self.turn = turn
    }
}

extension Workspace {
    /// Cuts a file into pieces of `size` pages in one go. Asking for them one
    /// by one would read the whole file again for each.
    func cut(_ file: OpenedPDF, every size: Int) throws -> [URL] {
        let pieces = url("pieces")
        try FileManager.default.createDirectory(at: pieces, withIntermediateDirectories: true)
        try qpdf.run([file.url.path, "--object-streams=generate", "--split-pages=\(size)", pieces.appendingPathComponent("%d.pdf").path], in: folder)
        // Named after their pages with leading zeros, so by name is in order.
        let made = try FileManager.default.contentsOfDirectory(atPath: pieces.path).sorted()
        guard made.count == (file.pageCount + size - 1) / size else { throw Failure(.toolFailed, "\(made.count) pieces") }
        return try made.enumerated().map { index, name in
            let part = url("part-\(index + 1).pdf")
            try FileManager.default.moveItem(at: pieces.appendingPathComponent(name), to: part)
            try check(part, pages: min(size, file.pageCount - index * size))
            if let protection = file.protection { try protect(part, like: protection) }
            return part
        }
    }

    /// Puts pages together in the given order. The first page's file lends the
    /// result its outline, form and information, as qpdf's primary input.
    func assemble(_ picks: [PagePick], from files: [OpenedPDF], to output: URL) throws {
        guard let first = picks.first else { throw Failure(.nothingSelected) }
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
        try check(output, pages: picks.count)
        if let protection = files[first.source].protection { try protect(output, like: protection) }
    }
}
