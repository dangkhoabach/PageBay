import CoreGraphics
import Foundation

/// Words found in a paragraph that can be changed.
public struct Occurrence: Codable, Equatable, Sendable {
    /// From 1.
    public var page: Int
    public var block: Int
    /// Among those in the same paragraph.
    public var index: Int
    public var before: String
    public var words: String
    public var after: String
    /// In a paragraph that would be spoiled by a change.
    public var isLocked: Bool
}

extension [TextBlock] {
    public func occurrences(of words: String, wholeWords: Bool, page: Int) -> [Occurrence] {
        flatMap { block in
            let text = SearchText(block.text)
            return text.ranges(of: words, wholeWords: wholeWords).enumerated().map { index, range in
                let around = text.surroundings(of: range)
                return Occurrence(page: page, block: block.id, index: index, before: around.before, words: around.match, after: around.after, isLocked: block.isLocked)
            }
        }
    }
}

extension TextBlock {
    /// Its runs with other words in the place of those found: of all of them,
    /// or of one. They look like the first letter they stand for. nil when
    /// nothing changes.
    public func replacing(_ words: String, with new: String, wholeWords: Bool, only index: Int? = nil) -> [TextRun]? {
        let search = SearchText(text)
        // The same length, but for letters macOS names wrongly.
        guard search.text.utf16.count == text.utf16.count else { return nil }
        let ranges = search.ranges(of: words, wholeWords: wholeWords).enumerated().filter { index == nil || $0.offset == index }.map(\.element)
        guard !ranges.isEmpty else { return nil }
        var result: [TextRun] = [], place = 0
        for run in runs {
            let units = Array(run.text.utf16), end = place + units.count
            var text: [UInt16] = [], at = place
            for range in ranges where range.location < end && range.location + range.length > place {
                if range.location > at { text += units[(at - place)..<(range.location - place)] }
                if range.location >= place { text += Array(Self.cased(new, like: (search.text as NSString).substring(with: range), asked: words).utf16) }
                at = Swift.min(end, range.location + range.length)
            }
            if at < end { text += units[(at - place)...] }
            place = end
            if !text.isEmpty { result.append(TextRun(text: String(decoding: text, as: UTF16.self), style: run.style)) }
        }
        return result == runs ? nil : result
    }

    /// "BÊN A" becomes "BÊN B" where "bên a" was asked for: capitals stay when
    /// one did not write any oneself.
    private static func cased(_ new: String, like old: String, asked: String) -> String {
        guard asked == asked.lowercased(), new == new.lowercased(), let first = old.first(where: \.isLetter) else { return new }
        if old.count(where: \.isLetter) > 1, old == old.uppercased() { return new.uppercased() }
        return first.isUppercase ? new.prefix(1).uppercased() + new.dropFirst() : new
    }
}

extension Workspace {
    /// Everywhere in the document, by the paragraphs one can change.
    func occurrences(of words: String, wholeWords: Bool, in file: OpenedPDF, progress: (Int, Int) -> Void) throws -> [Occurrence] {
        var found: [Occurrence] = []
        for start in stride(from: 1, through: file.pageCount, by: 40) {
            guard let document = CGPDFDocument(file.url as CFURL) else { throw Failure(.damaged) }
            for number in start...min(start + 39, file.pageCount) {
                try autoreleasepool {
                    guard let page = document.page(at: number) else { throw Failure(.damaged) }
                    found += PageLayout(page).blocks.occurrences(of: words, wholeWords: wholeWords, page: number)
                }
            }
            progress(min(start + 39, file.pageCount), file.pageCount)
        }
        return found
    }
}
