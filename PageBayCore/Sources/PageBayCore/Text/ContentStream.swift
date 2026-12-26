import CoreGraphics
import Foundation

/// The commands that draw a page, with where each of them stands, so that
/// some can be changed and the rest stays byte for byte.
struct ContentStream {
    indirect enum Operand {
        case number(Double)
        case string([UInt8])
        case name(String)
        case array([Operand])
        case dictionary([String: Operand])
        case other

        var number: Double? { if case .number(let value) = self { value } else { nil } }
        var name: String? { if case .name(let value) = self { value } else { nil } }
        /// A string of nothing, or a list without any other.
        var isEmpty: Bool { if case .string(let bytes) = self { bytes.isEmpty } else if case .array(let items) = self { items.allSatisfy(\.isEmpty) } else { true } }
    }

    struct Command {
        let name: String
        let operands: [Operand]
        let range: Range<Int>

        /// The last `count` operands, if they are numbers.
        func numbers(_ count: Int) -> [Double]? {
            let numbers = operands.suffix(count).compactMap(\.number)
            return numbers.count == count ? numbers : nil
        }
    }

    let bytes: [UInt8]
    private(set) var commands: [Command] = []

    init(_ data: Data) {
        bytes = [UInt8](data)
        var reader = Reader(bytes: bytes), operands: [Operand] = [], start = 0
        while let token = reader.next() {
            if operands.isEmpty { start = reader.tokenStart }
            switch token {
            case .operand(let operand): operands.append(operand)
            case .word("BI"):
                // Its entries stand for the operands.
                let facts = reader.skipPicture()
                commands.append(Command(name: "BI", operands: [.dictionary(facts)], range: reader.tokenStart..<reader.place))
                operands = []
            case .word(let name):
                commands.append(Command(name: name, operands: operands, range: start..<reader.place))
                operands = []
            }
        }
    }

    /// The stream with some of its commands written anew.
    func replacing(_ changes: [Int: Data]) -> Data {
        var result = Data(capacity: bytes.count), place = 0
        for index in changes.keys.sorted() {
            let range = commands[index].range
            result.append(contentsOf: bytes[place..<range.lowerBound])
            result.append(changes[index]!)
            place = range.upperBound
        }
        result.append(contentsOf: bytes[place...])
        return result
    }

    func words(of command: Int) -> Data { Data(bytes[commands[command].range]) }

    // MARK: - Reading

    private enum Token { case operand(Operand), word(String) }

    private struct Reader {
        let bytes: [UInt8]
        var place = 0
        private(set) var tokenStart = 0

        init(bytes: [UInt8]) { self.bytes = bytes }

        // Asked for every byte: a table, not a search.
        private static let spaces = (0...255).map { [0, 9, 10, 12, 13, 32].contains($0) }
        private static let delimiters = (0...255).map { "()<>[]{}/%".utf8.contains(UInt8($0)) }
        static func isSpace(_ byte: UInt8) -> Bool { spaces[Int(byte)] }
        static func isDelimiter(_ byte: UInt8) -> Bool { delimiters[Int(byte)] }

        private mutating func skipSpace() {
            while place < bytes.count {
                if bytes[place] == UInt8(ascii: "%") {
                    while place < bytes.count, bytes[place] != 10, bytes[place] != 13 { place += 1 }
                } else if Self.isSpace(bytes[place]) { place += 1 } else { return }
            }
        }

        mutating func next(_ depth: Int = 0) -> Token? {
            skipSpace()
            guard place < bytes.count else { return nil }
            let start = place
            if depth == 0 { tokenStart = start }
            switch bytes[place] {
            case UInt8(ascii: "/"): return .operand(.name(name()))
            case UInt8(ascii: "("): return .operand(.string(string()))
            case UInt8(ascii: "["):
                place += 1
                var items: [Operand] = []
                while true {
                    skipSpace()
                    guard place < bytes.count else { break }
                    if bytes[place] == UInt8(ascii: "]") {
                        place += 1
                        break
                    }
                    guard depth < 32, let token = next(depth + 1) else { break }
                    if case .operand(let item) = token { items.append(item) }
                }
                return .operand(.array(items))
            case UInt8(ascii: "<"):
                if place + 1 < bytes.count, bytes[place + 1] == UInt8(ascii: "<") {
                    place += 2
                    var items: [String: Operand] = [:], key: String?
                    while true {
                        skipSpace()
                        guard place < bytes.count else { break }
                        if bytes[place] == UInt8(ascii: ">") {
                            place = min(bytes.count, place + 2)
                            break
                        }
                        guard depth < 32, let token = next(depth + 1) else { break }
                        guard case .operand(let item) = token else { continue }
                        if let known = key { (items[known], key) = (item, nil) } else { key = item.name }
                    }
                    return .operand(.dictionary(items))
                }
                return .operand(.string(hexadecimal()))
            case UInt8(ascii: ">"), UInt8(ascii: "]"), UInt8(ascii: "{"), UInt8(ascii: "}"), UInt8(ascii: ")"):
                place += 1
                return .operand(.other)
            default:
                while place < bytes.count, !Self.isSpace(bytes[place]), !Self.isDelimiter(bytes[place]) { place += 1 }
                if let number = Self.number(bytes[start..<place]) { return .operand(.number(number)) }
                let word = String(decoding: bytes[start..<place], as: UTF8.self)
                return ["true", "false", "null"].contains(word) ? .operand(.other) : .word(word)
            }
        }

        private static func number(_ text: ArraySlice<UInt8>) -> Double? {
            var value = 0.0, scale = 0.0, isNegative = false, hasDigit = false
            for (index, byte) in text.enumerated() {
                switch byte {
                case UInt8(ascii: "0")...UInt8(ascii: "9"):
                    hasDigit = true
                    if scale == 0 { value = value * 10 + Double(byte - 48) } else {
                        value += Double(byte - 48) * scale
                        scale /= 10
                    }
                case UInt8(ascii: "."):
                    guard scale == 0 else { return hasDigit ? (isNegative ? -value : value) : nil }
                    scale = 0.1
                case UInt8(ascii: "-"):
                    // "--5" and "12-34" are found in old files.
                    if index == 0 || !hasDigit { isNegative = true } else { return isNegative ? -value : value }
                case UInt8(ascii: "+") where index == 0: break
                default: return nil
                }
            }
            return hasDigit || scale > 0 ? (isNegative ? -value : value) : nil
        }

        private mutating func name() -> String {
            place += 1
            var letters: [UInt8] = []
            while place < bytes.count, !Self.isSpace(bytes[place]), !Self.isDelimiter(bytes[place]) {
                if bytes[place] == UInt8(ascii: "#"), place + 2 < bytes.count, let high = Self.digit(bytes[place + 1]), let low = Self.digit(bytes[place + 2]) {
                    letters.append(high << 4 | low)
                    place += 3
                } else {
                    letters.append(bytes[place])
                    place += 1
                }
            }
            return String(decoding: letters, as: UTF8.self)
        }

        private static func digit(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 48...57: byte - 48
            case 65...70: byte - 55
            case 97...102: byte - 87
            default: nil
            }
        }

        private mutating func hexadecimal() -> [UInt8] {
            place += 1
            var digits: [UInt8] = []
            while place < bytes.count, bytes[place] != UInt8(ascii: ">") {
                if let digit = Self.digit(bytes[place]) { digits.append(digit) }
                place += 1
            }
            place = min(bytes.count, place + 1)
            if digits.count % 2 == 1 { digits.append(0) }
            return stride(from: 0, to: digits.count, by: 2).map { digits[$0] << 4 | digits[$0 + 1] }
        }

        private mutating func string() -> [UInt8] {
            place += 1
            var letters: [UInt8] = [], depth = 1
            while place < bytes.count {
                let byte = bytes[place]
                place += 1
                switch byte {
                case UInt8(ascii: "("): depth += 1
                case UInt8(ascii: ")"):
                    depth -= 1
                    if depth == 0 { return letters }
                case UInt8(ascii: "\\"):
                    guard place < bytes.count else { return letters }
                    let next = bytes[place]
                    place += 1
                    switch next {
                    case UInt8(ascii: "n"): letters.append(10)
                    case UInt8(ascii: "r"): letters.append(13)
                    case UInt8(ascii: "t"): letters.append(9)
                    case UInt8(ascii: "b"): letters.append(8)
                    case UInt8(ascii: "f"): letters.append(12)
                    case 48...55:
                        var value = Int(next - 48), count = 1
                        while count < 3, place < bytes.count, (48...55).contains(bytes[place]) {
                            value = value * 8 + Int(bytes[place] - 48)
                            place += 1
                            count += 1
                        }
                        letters.append(UInt8(value & 255))
                    case 13: if place < bytes.count, bytes[place] == 10 { place += 1 }
                    case 10: break
                    default: letters.append(next)
                    }
                    continue
                default: break
                }
                letters.append(byte)
            }
            return letters
        }

        /// Past a picture written into the stream itself, to after its "EI".
        mutating func skipPicture() -> [String: Operand] {
            var facts: [String: Operand] = [:], key: String?
            while case .operand(let item)? = next(1) { if let known = key { (facts[known], key) = (item, nil) } else { key = item.name } }
            // Now behind "ID" and the one space after it.
            place += 1
            while place + 1 < bytes.count {
                if bytes[place] == UInt8(ascii: "E"), bytes[place + 1] == UInt8(ascii: "I"), place > 0, Self.isSpace(bytes[place - 1]),
                   place + 2 >= bytes.count || Self.isSpace(bytes[place + 2]), isText(after: place + 2) {
                    place += 2
                    return facts
                }
                place += 1
            }
            place = bytes.count
            return facts
        }

        /// The data of a picture may hold an "EI" of its own.
        private func isText(after place: Int) -> Bool {
            bytes[min(place, bytes.count)..<min(place + 12, bytes.count)].allSatisfy { Self.isSpace($0) || (32..<127).contains($0) }
        }
    }
}
