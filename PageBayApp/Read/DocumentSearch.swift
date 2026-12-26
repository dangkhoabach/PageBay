import Observation
import PageBayCore
import PDFKit

/// Finds words in the document in front, page after page.
@MainActor
@Observable
final class DocumentSearch {
    static let shared = DocumentSearch()

    struct Match: Identifiable, Equatable, Sendable {
        let id: Int
        let page: Int
        let range: NSRange
        let before: String, words: String, after: String
    }

    var words = ""
    var wholeWords = false
    private(set) var matches: [Match] = []
    private(set) var at: Int?
    /// Pages looked at so far, while there are more.
    private(set) var progress: (done: Int, total: Int)?
    /// More than anyone would go through.
    static let limit = 2000
    private let index = Index()
    @ObservationIgnored private var task: Task<Void, Never>?

    var current: Match? { at.flatMap { matches.indices.contains($0) ? matches[$0] : nil } }

    /// Starts over; the first match from this page on comes to the front.
    func search(_ entry: FileShelf.Entry?, from page: Int) {
        task?.cancel()
        (matches, at, progress) = ([], nil, nil)
        let words = words, wholeWords = wholeWords
        guard let entry, let count = entry.inspection?.pages.count, words.contains(where: { !$0.isWhitespace }) else { return }
        progress = (0, count)
        task = Task {
            // Not for every letter that is typed.
            guard (try? await Task.sleep(for: .milliseconds(180))) != nil else { return }
            for start in stride(from: 1, through: count, by: 20) {
                let found = await index.find(words, wholeWords, in: entry.source, added: entry.added, pages: start...min(start + 19, count))
                guard !Task.isCancelled else { return }
                matches += found.enumerated().map { Match(id: matches.count + $0, page: $1.page, range: $1.range, before: $1.before, words: $1.words, after: $1.after) }
                progress = (min(start + 19, count), count)
                if at == nil, let first = matches.firstIndex(where: { $0.page >= page }) { at = first }
                if matches.count >= Self.limit { break }
            }
            if at == nil, !matches.isEmpty { at = 0 }
            progress = nil
        }
    }

    func step(forward: Bool) {
        guard !matches.isEmpty else { return }
        at = ((at ?? (forward ? -1 : 0)) + (forward ? 1 : -1) + matches.count) % matches.count
    }

    func show(_ match: Match) { at = matches.firstIndex(of: match) }

    func clear() {
        words = ""
        search(nil, from: 1)
    }

    private actor Index {
        private var key: Date?
        private var document: PDFDocument?
        private var texts: [Int: SearchText] = [:]

        func find(_ words: String, _ wholeWords: Bool, in source: Source, added: Date, pages: ClosedRange<Int>) -> [Match] {
            if key != added {
                (key, texts, document) = (added, [:], nil)
            }
            var found: [Match] = []
            for number in pages {
                if Task.isCancelled { return found }
                let text = texts[number] ?? read(number, of: source)
                texts[number] = text
                for range in text.ranges(of: words, wholeWords: wholeWords) {
                    let around = text.surroundings(of: range)
                    found.append(Match(id: 0, page: number, range: range, before: around.before, words: around.match, after: around.after))
                }
            }
            return found
        }

        private func read(_ number: Int, of source: Source) -> SearchText {
            autoreleasepool {
                // A document keeps the text of every page it was asked for.
                if document == nil || texts.count % 100 == 99 {
                    document = PDFDocument(url: URL(fileURLWithPath: source.path))
                    if let password = source.password { document?.unlock(withPassword: password) }
                }
                return SearchText(document?.page(at: number - 1)?.string ?? "")
            }
        }
    }
}
