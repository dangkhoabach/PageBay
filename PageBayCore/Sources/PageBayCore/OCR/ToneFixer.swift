import Foundation

/// Puts back the Vietnamese tones the recogniser drops. It reads the letters
/// right and then loses a mark ("sô điêu" for "số điều"). A syllable may only
/// become one with the same letters that the recogniser itself considered, or
/// get back a tone on ă, â, ê, ô, ơ or ư, and only when the syllables around it
/// speak clearly for the change. Anything looser reads everyday text as if it
/// were a law: the table was counted over official documents.
public final class ToneFixer: Sendable {
    private struct Pair: Hashable { let first: Int32, second: Int32 }

    private let words: [String]
    private let index: [String: Int32]
    private let counts: [Double]
    private let pairs: [Pair: Double]
    /// Per syllable: how often anything follows it, and how many different ones.
    private let following: [(total: Double, kinds: Double)]
    private let sameLetters: [String: [Int32]]
    private let total: Double

    /// Reads "syllable<TAB>count" lines, an empty line, then
    /// "first<TAB>second<TAB>count" lines whose numbers point into the first part.
    public init(table: URL) throws {
        let text = try String(contentsOf: table, encoding: .utf8)
        var words: [String] = [], counts: [Double] = [], pairs: [Pair: Double] = [:], inPairs = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) where !line.hasPrefix("#") {
            if line.isEmpty { inPairs = true; continue }
            let fields = line.split(separator: "\t")
            if !inPairs, fields.count == 2, let count = Double(fields[1]) {
                words.append(String(fields[0]))
                counts.append(count)
            } else if inPairs, fields.count == 3, let first = Int32(fields[0]), let second = Int32(fields[1]), let count = Double(fields[2]) {
                pairs[Pair(first: first, second: second)] = count
            }
        }
        var following = [(total: Double, kinds: Double)](repeating: (0, 0), count: words.count)
        for (pair, count) in pairs where words.indices.contains(Int(pair.first)) {
            following[Int(pair.first)].total += count
            following[Int(pair.first)].kinds += 1
        }
        var sameLetters: [String: [Int32]] = [:]
        for (number, word) in words.enumerated() where word.count > 1 {
            sameLetters[Self.letters(word), default: []].append(Int32(number))
        }
        self.words = words
        self.counts = counts
        self.pairs = pairs
        self.following = following
        self.sameLetters = sameLetters
        index = Dictionary(words.enumerated().map { ($1, Int32($0)) }, uniquingKeysWith: { first, _ in first })
        total = counts.reduce(0, +)
    }

    /// Lines are read as one text, so the end of a line helps the start of the
    /// next. `alternatives` holds, per line, other readings of it.
    public func fix(_ lines: [String], alternatives: [[String]] = []) -> [String] {
        var result = lines.map { $0.precomposedStringWithCanonicalMapping }
        var run: [Syllable] = [], changes: [Int: [(Range<String.Index>, String)]] = [:]
        func finish() {
            for (item, better) in zip(run, best(for: run)) where better != item.read {
                changes[item.line, default: []].append((item.range, Self.match(better, to: String(result[item.line][item.range]))))
            }
            run.removeAll(keepingCapacity: true)
        }
        for number in result.indices {
            let line = result[number]
            let considered = alternatives.indices.contains(number) ? Self.syllables(in: alternatives[number]) : [:]
            var position = line.startIndex
            while position < line.endIndex {
                if line[position].isLetter {
                    let end = line[position...].firstIndex { !$0.isLetter } ?? line.endIndex
                    let read = line[position..<end].lowercased()
                    run.append(Syllable(line: number, range: position..<end, read: read, considered: considered[Self.letters(read)] ?? []))
                    position = end
                } else {
                    // A sentence, a number or a bracket ends what can be judged together.
                    if ".;:!?()\"“”/".contains(line[position]) || line[position].isNumber { finish() }
                    position = line.index(after: position)
                }
            }
        }
        finish()
        for (number, edits) in changes {
            for (range, word) in edits.reversed() { result[number].replaceSubrange(range, with: word) }
        }
        return result
    }

    private struct Syllable { let line: Int, range: Range<String.Index>, read: String, considered: Set<String> }
    private struct Path { var cost: Double; var last: Int32; var words: [String] }

    /// The words of all readings, by their letters without marks.
    private static func syllables(in readings: [String]) -> [String: Set<String>] {
        var found: [String: Set<String>] = [:]
        for reading in readings {
            for word in reading.precomposedStringWithCanonicalMapping.lowercased().split(whereSeparator: { !$0.isLetter }) {
                found[letters(String(word)), default: []].insert(String(word))
            }
        }
        return found
    }

    /// The likeliest reading of a run of syllables, minus the changes whose
    /// neighbours do not support them.
    private func best(for run: [Syllable]) -> [String] {
        guard !run.isEmpty else { return [] }
        var paths = [Path(cost: 0, last: -1, words: [])]
        for item in run {
            var candidates: [(String, Int32, Double)] = [(item.read, index[item.read] ?? -1, 0)]
            if item.read.count > 1 {
                for number in sameLetters[Self.letters(item.read)] ?? [] where words[Int(number)] != item.read {
                    let word = words[Int(number)], plain = Self.withoutTone(word), hasMark = item.read.contains(where: Self.isMarked)
                    // The recogniser loses tones and does not invent them:
                    // "Nguyễn" must never become "Nguyên".
                    guard plain != word, plain == Self.withoutTone(item.read), plain == item.read || hasMark else { continue }
                    if item.considered.contains(word) {
                        candidates.append((word, number, 3))
                    } else if plain == item.read, hasMark {
                        candidates.append((word, number, 10))
                    }
                }
            }
            paths = candidates.map { word, number, change in
                let (path, cost) = paths.map { ($0, $0.cost - log(probability(of: number, after: $0.last))) }.min { $0.1 < $1.1 }!
                return Path(cost: cost + change, last: number, words: path.words + [word])
            }
        }
        let chosen = paths.min { $0.cost < $1.cost }!.words
        return chosen.indices.map { place in
            let word = chosen[place], read = run[place].read
            guard word != read else { return word }
            func support(_ candidate: String) -> Double {
                guard let number = index[candidate] else { return 0 }
                let before = place > 0 ? index[chosen[place - 1]] : nil, after = place + 1 < chosen.count ? index[chosen[place + 1]] : nil
                return (before.flatMap { pairs[Pair(first: $0, second: number)] } ?? 0) + (after.flatMap { pairs[Pair(first: number, second: $0)] } ?? 0)
            }
            return support(word) >= 5 * (support(read) + 0.15) ? word : read
        }
    }

    private func probability(of word: Int32, after previous: Int32) -> Double {
        let alone = ((word >= 0 ? counts[Int(word)] : 0) + 0.05) / (total + 0.05 * Double(words.count) + 1)
        guard previous >= 0, following[Int(previous)].total > 0 else { return alone }
        let (seen, kinds) = following[Int(previous)]
        let trust = seen / (seen + kinds)
        return trust * (pairs[Pair(first: previous, second: word)] ?? 0) / seen + (1 - trust) * alone
    }

    private static let tones: Set<Unicode.Scalar> = ["\u{300}", "\u{301}", "\u{303}", "\u{309}", "\u{323}"]

    static func withoutTone(_ word: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: word.decomposedStringWithCanonicalMapping.unicodeScalars.filter { !tones.contains($0) })
        return String(scalars).precomposedStringWithCanonicalMapping
    }

    /// Whether a letter carries a mark of its own, with or without a tone.
    private static func isMarked(_ letter: Character) -> Bool {
        String(letter).decomposedStringWithCanonicalMapping.unicodeScalars.contains { [0x302, 0x306, 0x31B].contains($0.value) }
    }

    static func letters(_ word: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in word.decomposedStringWithCanonicalMapping.unicodeScalars where !(0x300...0x36F).contains(scalar.value) {
            scalars.append(scalar == "đ" ? "d" : scalar)
        }
        return String(scalars)
    }

    private static func match(_ word: String, to read: String) -> String {
        if read.count > 1, read == read.uppercased() { return word.uppercased() }
        guard let first = read.first, first.isUppercase else { return word }
        return word.prefix(1).uppercased() + word.dropFirst()
    }
}
