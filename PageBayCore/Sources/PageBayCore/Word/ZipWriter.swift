import Compression
import Foundation

/// Writes a ZIP archive, which is what a Word file is.
final class ZipWriter {
    private let file: FileHandle
    private var entries: [(name: String, check: UInt32, packed: Int, size: Int, method: UInt16, offset: Int)] = []
    private var offset = 0

    init(_ url: URL) throws { file = try QPDF.newFile(url) }

    /// Pictures are packed already.
    func add(_ name: String, _ data: Data, isPacked: Bool = false) throws {
        let packed = isPacked ? nil : Self.deflated(data), body = packed ?? data, check = Self.check(of: data)
        entries.append((name, check, body.count, data.count, packed == nil ? 0 : 8, offset))
        try write(Self.bytes(0x0403_4B50 as UInt32) + Self.facts(of: entries.last!) + Data(name.utf8) + body)
    }

    func close() throws {
        let start = offset
        for entry in entries {
            try write(Self.bytes(0x0201_4B50 as UInt32) + Self.bytes(20 as UInt16) + Self.facts(of: entry) + Data(count: 10) + Self.bytes(UInt32(entry.offset)) + Data(entry.name.utf8))
        }
        let count = Self.bytes(UInt16(entries.count))
        try write(Self.bytes(0x0605_4B50 as UInt32) + Data(count: 4) + count + count + Self.bytes(UInt32(offset - start)) + Self.bytes(UInt32(start)) + Data(count: 2))
        try? file.close()
    }

    private func write(_ data: Data) throws {
        guard offset + data.count < Int(UInt32.max), (try? file.write(contentsOf: data)) != nil else { throw Failure(.cannotWrite) }
        offset += data.count
    }

    /// The part both headers share. Every file is of 1 January 1980: the time
    /// says nothing here.
    private static func facts(of entry: (name: String, check: UInt32, packed: Int, size: Int, method: UInt16, offset: Int)) -> Data {
        let (first, last): ([UInt16], [UInt16]) = ([20, 0x0800, entry.method, 0, 0x21], [UInt16(entry.name.utf8.count), 0])
        let sizes = [entry.check, UInt32(entry.packed), UInt32(entry.size)]
        return Data(first.map(bytes).joined()) + Data(sizes.map(bytes).joined()) + Data(last.map(bytes).joined())
    }

    private static func bytes<Number: FixedWidthInteger>(_ number: Number) -> Data { withUnsafeBytes(of: number.littleEndian) { Data($0) } }

    private static func deflated(_ data: Data) -> Data? {
        guard data.count > 64 else { return nil }
        var result = Data(count: data.count)
        let count = result.withUnsafeMutableBytes { target in
            data.withUnsafeBytes { source in
                compression_encode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, data.count, source.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        return count > 0 ? result.prefix(count) : nil
    }

    private static let table: [UInt32] = (0..<256).map { start in (0..<8).reduce(UInt32(start)) { value, _ in value & 1 == 1 ? 0xEDB8_8320 ^ value >> 1 : value >> 1 } }

    static func check(of data: Data) -> UInt32 {
        ~data.reduce(~0) { table[Int(($0 ^ UInt32($1)) & 255)] ^ $0 >> 8 }
    }
}
