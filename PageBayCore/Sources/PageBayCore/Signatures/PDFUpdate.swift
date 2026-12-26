import CoreGraphics
import Foundation

/// Adds objects to the end of a file. Nothing that is there changes, which is
/// the only way a signature in it stays good.
struct PDFUpdate {
    private let objects: PDFObjects
    private let header: Int
    private let previous: Int
    /// Files list where their objects are in one of two ways, and an addition
    /// has to do it the same way.
    private let isTable: Bool
    private var next: Int
    private var items: [(reference: String, body: Data)] = []

    init(to file: FileHandle, _ objects: PDFObjects) throws {
        self.objects = objects
        header = try file.headerStart()
        let size = Int(try file.seekToEnd()), end = String(decoding: try file.bytes(max(0, size - 2048)..<size), as: UTF8.self)
        guard let found = end.matches(of: /startxref\s+(\d+)/).last.flatMap({ Int($0.1) }), found > 0, header + found + 20 < size else { throw Failure(.cannotSign, "no table") }
        previous = found
        isTable = try file.bytes(header + found..<header + found + 4) == Array("xref".utf8)
        // Something missing may still be asked for, and must stay missing.
        var highest = max(objects.highestNumber, (objects.value(objects.trailer["/Size"]) as? Int ?? 1) - 1)
        PDFObjects.references(in: objects.objects) { if let number = Int($0.prefix { $0 != " " }), number < 8_388_607 { highest = max(highest, number) } }
        next = highest + 1
    }

    /// A number no other object has.
    mutating func newReference() -> String {
        next += 1
        return "\(next - 1) 0 R"
    }

    /// Takes over the drawing on the only page of `other`, and what it needs.
    mutating func add(_ other: PDFObjects, _ transform: CGAffineTransform, _ size: CGSize) throws -> String {
        let (changes, references) = try objects.drawings(of: other, [(transform, size)])
        var names: [String: String] = [:], open = references
        func renamed(_ item: Any) -> Any {
            switch item {
            case let text as String: names[text] ?? text
            case let items as [Any]: items.map(renamed)
            case let items as [String: Any]: items.mapValues(renamed)
            default: item
            }
        }
        var needed: [(String, PDFObjects.Change)] = []
        while let reference = open.popLast() {
            guard names[reference] == nil, let change = changes[reference] else { continue }
            names[reference] = newReference()
            needed.append((reference, change))
            switch change {
            case .value(let value): PDFObjects.references(in: value) { open.append($0) }
            case .stream(let dictionary, _), .dictionary(let dictionary): PDFObjects.references(in: dictionary) { open.append($0) }
            }
        }
        for (reference, change) in needed {
            switch change {
            case .value(let value), .dictionary(let value as Any): set(names[reference] ?? reference, renamed(value))
            case .stream(let dictionary, let data): try set(names[reference] ?? reference, renamed(dictionary) as? [String: Any] ?? [:], data: data)
            }
        }
        return names[references[0]] ?? references[0]
    }

    mutating func set(_ reference: String, _ value: Any) { items.append((reference, Data(Self.syntax(value).utf8))) }

    private mutating func set(_ reference: String, _ dictionary: [String: Any], data file: URL) throws {
        guard var data = try? Data(contentsOf: file) else { throw Failure(.toolFailed, "a drawing is gone") }
        var dictionary = dictionary
        if dictionary["/Filter"] == nil, let packed = data.zlibbed { (data, dictionary["/Filter"]) = (packed, "/FlateDecode") }
        dictionary["/Length"] = data.count
        items.append((reference, Data((Self.syntax(dictionary) + "stream\n").utf8) + data + Data("\nendstream".utf8)))
    }

    /// With room for the signature itself, and for what it covers.
    mutating func setSignature(_ reference: String, _ dictionary: [String: Any], room: Int) {
        items.append((reference, Data((Self.syntax(dictionary).dropLast(2) + "/ByteRange [0 0000000000 0000000000 0000000000]/Contents <" + String(repeating: "0", count: room * 2) + ">>>").utf8)))
    }

    /// What is to follow the `size` bytes of the file.
    func written(after size: Int, signature: String) throws -> Data {
        var data = Data("\n".utf8), places: [(number: Int, generation: Int, place: Int)] = [], room = 0..<0
        for (reference, body) in items {
            let words = reference.split(separator: " ")
            guard words.count == 3, let number = Int(words[0]), let generation = Int(words[1]) else { throw Failure(.toolFailed, "an object without a number") }
            places.append((number, generation, size + data.count - header))
            data += Data("\(number) \(generation) obj\n".utf8)
            if reference == signature, let end = body.range(of: Data("/Contents <".utf8), options: .backwards)?.upperBound { room = data.count + end - 1..<data.count + body.count - 2 }
            data += body + Data("\nendobj\n".utf8)
        }
        places.sort { $0.number < $1.number }

        var trailer = objects.trailer.filter { ["/Root", "/Info", "/ID"].contains($0.key) }
        if var id = objects.value(trailer["/ID"]) as? [Any], id.count == 2 {
            // The second half stands for this state of the file.
            id[1] = "b:" + (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
            trailer["/ID"] = id
        }
        trailer["/Prev"] = previous
        let table = size + data.count - header
        if isTable {
            trailer["/Size"] = next
            data += Data("xref\n".utf8)
            for (number, generation, place) in places { data += Data(String(format: "%d 1\n%010d %05d n \n", number, place, generation).utf8) }
            data += Data("trailer\n\(Self.syntax(trailer))\n".utf8)
        } else {
            places.append((next, 0, table))
            let rows: [UInt8] = places.flatMap { row -> [UInt8] in
                let place = (0..<5).reversed().map { UInt8(truncatingIfNeeded: row.place >> ($0 * 8)) }
                return [1] + place + [UInt8(row.generation >> 8 & 0xFF), UInt8(row.generation & 0xFF)]
            }
            trailer.merge(["/Type": "/XRef", "/Size": next + 1, "/W": [1, 5, 2], "/Index": places.flatMap { [$0.number, 1] }, "/Length": rows.count]) { $1 }
            data += Data("\(next) 0 obj\n\(Self.syntax(trailer))stream\n".utf8) + Data(rows) + Data("\nendstream\nendobj\n".utf8)
        }
        data += Data("startxref\n\(table)\n%%EOF\n".utf8)

        guard !room.isEmpty, size + data.count < 10_000_000_000, let numbers = data.range(of: Data("[0 0000000000 0000000000 0000000000]".utf8), options: .backwards, in: 0..<room.lowerBound) else { throw Failure(.toolFailed, "no room for the signature") }
        data.replaceSubrange(numbers, with: Data(String(format: "[0 %010d %010d %010d]", size + room.lowerBound, size + room.upperBound, data.count - room.upperBound).utf8))
        return data
    }

    // MARK: - Notation

    /// A value of qpdf's JSON as it is written in a PDF.
    static func syntax(_ item: Any) -> String {
        switch item {
        case let text as String:
            if text.hasPrefix("u:") { return string(String(text.dropFirst(2))) }
            if text.hasPrefix("b:") { return "<" + text.dropFirst(2) + ">" }
            if text.hasPrefix("n:") { return String(text.dropFirst(2)) }
            return text.hasPrefix("/") ? "/" + text.utf8.dropFirst().map(sign).joined() : text
        case let items as [Any]: return "[" + items.map(syntax).joined(separator: " ") + "]"
        case let items as [String: Any]: return "<<" + items.sorted { $0.key < $1.key }.map { syntax($0.key) + " " + syntax($0.value) }.joined() + ">>"
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
            let text = number.stringValue
            return text.contains("e") ? String(format: "%.8f", number.doubleValue) : text
        default: return "null"
        }
    }

    private static func string(_ text: String) -> String {
        guard text.utf8.allSatisfy({ (0x20...0x7E).contains($0) }) else { return "<FEFF" + text.utf16.map { String(format: "%04X", $0) }.joined() + ">" }
        return "(" + text.map { "()\\".contains($0) ? "\\\($0)" : String($0) }.joined() + ")"
    }

    private static func sign(_ byte: UInt8) -> String {
        (0x21...0x7E).contains(byte) && !"#()<>[]{}/%".utf8.contains(byte) ? String(UnicodeScalar(byte)) : String(format: "#%02X", byte)
    }
}

extension PDFObjects {
    /// Everything a value asks for by its number.
    static func references(in item: Any?, _ use: (String) -> Void) {
        switch item {
        case let text as String: if text.hasSuffix(" R"), !text.hasPrefix("u:"), !text.hasPrefix("/") { use(text) }
        case let items as [Any]: items.forEach { references(in: $0, use) }
        case let items as [String: Any]: items.values.forEach { references(in: $0, use) }
        default: break
        }
    }
}

private extension Data {
    /// Packed the way PDFs want it: macOS leaves out what goes around.
    var zlibbed: Data? {
        guard let packed = try? (self as NSData).compressed(using: .zlib) else { return nil }
        var (low, high): (UInt32, UInt32) = (1, 0)
        for byte in self { (low, high) = ((low + UInt32(byte)) % 65521, (high + (low + UInt32(byte)) % 65521) % 65521) }
        return Data([0x78, 0x9C]) + (packed as Data) + Swift.withUnsafeBytes(of: (high << 16 | low).bigEndian) { Data($0) }
    }
}
