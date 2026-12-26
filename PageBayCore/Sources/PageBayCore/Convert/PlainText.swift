import Foundation
import PDFKit

extension Workspace {
    /// The words of the pages, an empty line between two of them. Returns
    /// false when there are none.
    func writeText(of file: OpenedPDF, to output: URL, progress: (Int, Int) -> Void) throws -> Bool {
        var pages: [String] = []
        // The document keeps the text of every page it was asked for.
        for start in stride(from: 0, to: file.pageCount, by: 100) {
            try autoreleasepool {
                guard let document = PDFDocument(url: file.url) else { throw Failure(.damaged) }
                for index in start..<min(start + 100, file.pageCount) {
                    let lines = MacFault.mended((document.page(at: index)?.string ?? "").precomposedStringWithCanonicalMapping).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                    pages.append(lines.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
                    progress(index + 1, file.pageCount)
                }
            }
        }
        let text = pages.filter { !$0.isEmpty }.joined(separator: "\n\n")
        guard !text.isEmpty else { return false }
        do { try Data((text + "\n").utf8).write(to: output) } catch { throw Failure(.cannotWrite) }
        return true
    }
}
