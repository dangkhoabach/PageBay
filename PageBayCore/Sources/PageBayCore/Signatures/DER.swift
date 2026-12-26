import Foundation

/// One piece of ASN.1, the notation certificates and signatures are written
/// in. Also reads what BER allows beyond DER, which some signing programs
/// use: pieces that only say at their end that they end, and data in parts.
struct DER {
    let tag: UInt8
    let whole: ArraySlice<UInt8>
    let body: ArraySlice<UInt8>

    /// The first piece in `bytes`. What follows it is not looked at.
    init?(_ bytes: ArraySlice<UInt8>, depth: Int = 0) {
        let first = bytes.startIndex, start = first + 2
        guard depth < 32, bytes.count >= 2, bytes[first] & 0x1F != 0x1F else { return nil }
        tag = bytes[first]
        let length = Int(bytes[first + 1])
        if length == 0x80 {
            guard tag & 0x20 != 0 else { return nil }
            var rest = bytes[start...]
            while rest.count >= 2, rest[rest.startIndex] != 0 || rest[rest.startIndex + 1] != 0 {
                guard let part = DER(rest, depth: depth + 1) else { return nil }
                rest = rest[part.whole.endIndex...]
            }
            guard rest.count >= 2 else { return nil }
            (body, whole) = (bytes[start..<rest.startIndex], bytes[first..<rest.startIndex + 2])
            return
        }
        let more = length < 0x80 ? 0 : length & 0x7F
        guard more <= 4, bytes.count >= 2 + more else { return nil }
        let count = more == 0 ? length : bytes[start..<start + more].reduce(0) { $0 << 8 | Int($1) }
        guard count <= bytes.count - 2 - more else { return nil }
        (body, whole) = (bytes[start + more..<start + more + count], bytes[first..<start + more + count])
    }

    init?(_ data: Data) { self.init(Array(data)[...]) }

    var parts: [DER] {
        var parts: [DER] = [], rest = body
        while let part = DER(rest) {
            parts.append(part)
            rest = rest[part.whole.endIndex...]
        }
        return parts
    }

    /// Data that may have been written in parts.
    var octets: [UInt8] { octets(0) }

    private func octets(_ depth: Int) -> [UInt8] {
        if tag & 0x20 == 0 { return Array(body) }
        return depth < 32 ? parts.flatMap { $0.octets(depth + 1) } : []
    }

    var oid: String {
        var numbers: [Int] = [], open = 0
        for byte in body.prefix(64) {
            open = (open & 0xFFFF_FFFF) << 7 | Int(byte & 0x7F)
            if byte & 0x80 == 0 { (numbers, open) = (numbers + [open], 0) }
        }
        guard let first = numbers.first else { return "" }
        let top = min(first / 40, 2)
        return ([top, first - top * 40] + numbers.dropFirst()).map(String.init).joined(separator: ".")
    }

    var text: String? {
        switch tag {
        case 0x1E: String(bytes: body, encoding: .utf16BigEndian)
        case 0x0C, 0x13, 0x16: String(bytes: body, encoding: .utf8)
        case 0x14: String(bytes: body, encoding: .utf8) ?? String(bytes: body, encoding: .isoLatin1)
        default: nil
        }
    }

    var date: Date? {
        guard tag == 0x17 || tag == 0x18, let text = String(bytes: body, encoding: .ascii) else { return nil }
        // Two digits for the year mean 1950 to 2049.
        let year = tag == 0x18 ? "" : (Int(text.prefix(2)) ?? 0) < 50 ? "20" : "19"
        return Date(digits: year + text)
    }

    // MARK: - Writing

    static func piece(_ tag: UInt8, _ content: [UInt8]...) -> [UInt8] {
        let count = content.reduce(0) { $0 + $1.count }
        let digits = withUnsafeBytes(of: count.bigEndian) { Array($0.drop { $0 == 0 }) }
        return [tag] + (count < 0x80 ? [UInt8(count)] : [0x80 | UInt8(digits.count)] + digits) + content.joined()
    }

    static func sequence(_ content: [UInt8]...) -> [UInt8] { piece(0x30, content.flatMap { $0 }) }

    static func oid(_ text: String) -> [UInt8] {
        let numbers = text.split(separator: ".").compactMap { Int($0) }
        return piece(0x06, ([numbers[0] * 40 + numbers[1]] + numbers.dropFirst(2)).flatMap { number in
            var bytes = [UInt8(number & 0x7F)], rest = number >> 7
            while rest > 0 { (bytes, rest) = ([UInt8(rest & 0x7F) | 0x80] + bytes, rest >> 7) }
            return bytes
        })
    }
}

extension Date {
    /// "20261226093000+07'00'": how certificates and PDFs write a time, from
    /// the year on. What is left out is the first of its kind, and no zone is
    /// Greenwich.
    init?(digits text: String) {
        guard let found = text.prefixMatch(of: /(\d{4})(\d\d)?(\d\d)?(\d\d)?(\d\d)?(\d\d)?(?:\.\d+)?(?:([+-])(\d\d)'?(\d\d)?)?/) else { return nil }
        func number(_ part: Substring?, _ other: Int = 0) -> Int { part.flatMap { Int($0) } ?? other }
        let ahead = (number(found.8) * 60 + number(found.9)) * (found.7 == "-" ? -60 : 60)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard let date = calendar.date(from: DateComponents(year: number(found.1), month: number(found.2, 1), day: number(found.3, 1),
                                                            hour: number(found.4), minute: number(found.5), second: number(found.6))) else { return nil }
        self = date.addingTimeInterval(-Double(ahead))
    }

    /// As a PDF writes it, in the time of this Mac.
    var pdfText: String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: self), ahead = calendar.timeZone.secondsFromGMT(for: self) / 60
        return String(format: "D:%04d%02d%02d%02d%02d%02d%@%02d'%02d'", now.year ?? 0, now.month ?? 0, now.day ?? 0, now.hour ?? 0, now.minute ?? 0, now.second ?? 0,
                      ahead < 0 ? "-" : "+", abs(ahead) / 60, abs(ahead) % 60)
    }
}
