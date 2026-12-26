import CoreGraphics
import Foundation

extension Workspace {
    /// The pages as pieces of a text document, for a file of another kind.
    /// Pages without words have to be recognised first. nil when there is
    /// nothing on them. Without `media`, pictures are left out.
    func stories(of file: OpenedPDF, media: ((PagePicture) throws -> String)?, progress: (Int, Int) -> Void) throws -> [PageStory]? {
        let notes = try PageNotes(of: file, in: self), file = notes.file, scanFont = Self.scanFont(of: file)
        var stories: [PageStory] = []
        // The document keeps what it read of every page.
        for start in stride(from: 0, to: file.pageCount, by: 20) {
            guard let document = CGPDFDocument(file.url as CFURL) else { throw Failure(.damaged) }
            let drawn = notes.drawn.flatMap { CGPDFDocument($0 as CFURL) }
            for index in start..<min(start + 20, file.pageCount) {
                guard let page = document.page(at: index + 1) else { throw Failure(.damaged) }
                try autoreleasepool { stories.append(try PageStory(page, scanFont: scanFont, notes: notes.pages[index], drawn: drawn?.page(at: index + 1), media: media)) }
                progress(index + 1, file.pageCount)
            }
        }
        return stories.contains { !$0.items.isEmpty } ? stories : nil
    }

    /// What most of a few scanned pages say. A file that does not begin with
    /// scans is taken for typed.
    private static func scanFont(of file: OpenedPDF) -> String? {
        guard let document = CGPDFDocument(file.url as CFURL) else { return nil }
        var votes: [String: Int] = [:], tried = 0
        for index in 0..<file.pageCount where tried < 12 && votes.values.reduce(0, +) < 5 {
            autoreleasepool {
                guard let page = document.page(at: index + 1), PageGlyphs(page).isScan else { return }
                tried += 1
                if let font = PageLayout(page).scanFont { votes[font, default: 0] += 1 }
            }
            if index == 2, tried == 0 { break }
        }
        return votes.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key
    }
}
