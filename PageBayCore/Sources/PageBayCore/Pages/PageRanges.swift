import Foundation

/// "1-3, 7, 10-" as page numbers. Each part between commas is one group, so
/// the same text can pick pages for one file or cut a file into several.
public enum PageRanges {
    public static func parse(_ text: String, pageCount: Int) throws -> [[Int]] {
        let parts = text.split(whereSeparator: { ",;".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { throw Failure(.nothingSelected) }
        return try parts.map { part in
            // "10-" runs to the end, "-4" from the start.
            let ends = part.split(omittingEmptySubsequences: false, whereSeparator: { "-–—".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }
            guard ends.count <= 2, ends.contains(where: { !$0.isEmpty }),
                  let first = ends[0].isEmpty ? 1 : Int(ends[0]),
                  let last = ends.count == 1 ? first : (ends[1].isEmpty ? pageCount : Int(ends[1])),
                  (1...pageCount).contains(first), (1...pageCount).contains(last) else { throw Failure(.badRange) }
            return first <= last ? Array(first...last) : Array((last...first).reversed())
        }
    }

    /// Every `size` pages; the last group takes what is left.
    public static func every(_ size: Int, pageCount: Int) throws -> [[Int]] {
        guard size > 0, pageCount > 0 else { throw Failure(.badRange) }
        return stride(from: 1, through: pageCount, by: size).map { Array($0...min($0 + size - 1, pageCount)) }
    }

    /// Runs of pages the way qpdf and people write them: "1-3,7".
    public static func text(_ pages: [Int]) -> String {
        var runs: [(Int, Int)] = []
        for page in pages {
            if let last = runs.last, last.1 + 1 == page { runs[runs.count - 1].1 = page } else { runs.append((page, page)) }
        }
        return runs.map { $0.0 == $0.1 ? "\($0.0)" : "\($0.0)-\($0.1)" }.joined(separator: ",")
    }
}
