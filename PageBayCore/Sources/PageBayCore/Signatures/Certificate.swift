import CryptoKit
import Foundation
import Security

/// The ways of adding up data that signatures use.
enum Digest: CaseIterable {
    case sha1, sha256, sha384, sha512

    init?(oid: String) {
        guard let found = Self.allCases.first(where: { $0.oid == oid }) else { return nil }
        self = found
    }

    var oid: String {
        switch self {
        case .sha1: "1.3.14.3.2.26"
        case .sha256: "2.16.840.1.101.3.4.2.1"
        case .sha384: "2.16.840.1.101.3.4.2.2"
        case .sha512: "2.16.840.1.101.3.4.2.3"
        }
    }

    private var adder: any HashFunction {
        switch self {
        case .sha1: Insecure.SHA1()
        case .sha256: SHA256()
        case .sha384: SHA384()
        case .sha512: SHA512()
        }
    }

    private static func sum(_ adder: some HashFunction) -> [UInt8] { Array(adder.finalize()) }

    func of(_ bytes: some Collection<UInt8>) -> [UInt8] {
        var adder = adder
        adder.update(data: Data(bytes))
        return Self.sum(adder)
    }

    /// Of parts of a file, which may be larger than fits in memory.
    func of(_ parts: [Range<Int>], in file: FileHandle) throws -> [UInt8] {
        var adder = adder
        for part in parts {
            try file.pass(part) { adder.update(data: $0) }
        }
        return Self.sum(adder)
    }

    /// How a key of this kind signs a sum; nil when macOS has no such keys.
    func algorithm(for key: SecKey, isPSS: Bool = false) -> SecKeyAlgorithm? {
        let kind = (SecKeyCopyAttributes(key) as? [CFString: Any])?[kSecAttrKeyType] as? String
        if kind == kSecAttrKeyTypeRSA as String {
            return switch self {
            case .sha1: isPSS ? .rsaSignatureDigestPSSSHA1 : .rsaSignatureDigestPKCS1v15SHA1
            case .sha256: isPSS ? .rsaSignatureDigestPSSSHA256 : .rsaSignatureDigestPKCS1v15SHA256
            case .sha384: isPSS ? .rsaSignatureDigestPSSSHA384 : .rsaSignatureDigestPKCS1v15SHA384
            case .sha512: isPSS ? .rsaSignatureDigestPSSSHA512 : .rsaSignatureDigestPKCS1v15SHA512
            }
        }
        guard kind == kSecAttrKeyTypeECSECPrimeRandom as String else { return nil }
        return switch self {
        case .sha1: .ecdsaSignatureDigestX962SHA1
        case .sha256: .ecdsaSignatureDigestX962SHA256
        case .sha384: .ecdsaSignatureDigestX962SHA384
        case .sha512: .ecdsaSignatureDigestX962SHA512
        }
    }
}

extension FileHandle {
    /// A part of the file, a piece at a time.
    func pass(_ part: Range<Int>, _ use: (Data) throws -> Void) throws {
        try seek(toOffset: UInt64(part.lowerBound))
        var left = part.count
        while left > 0 {
            try autoreleasepool {
                guard let piece = try read(upToCount: min(left, 1 << 20)), !piece.isEmpty else { throw Failure(.damaged, "the file is too short") }
                try use(piece)
                left -= piece.count
            }
        }
    }

    func bytes(_ part: Range<Int>) throws -> [UInt8] {
        var bytes: [UInt8] = []
        try pass(part) { bytes += $0 }
        return bytes
    }
}

/// What a certificate says, and whether this Mac believes it.
struct Certificate {
    let whole: [UInt8]
    let serial: [UInt8]
    /// As they are in the file, to compare them.
    let issuer: [UInt8], subject: [UInt8]
    let validFrom: Date, validTo: Date
    let ref: SecCertificate
    private let extensions: [String: [UInt8]]

    init?(_ piece: DER) {
        guard piece.tag == 0x30, let facts = piece.parts.first, let ref = SecCertificateCreateWithData(nil, Data(piece.whole) as CFData) else { return nil }
        // Only the version may be missing.
        let parts = facts.parts.first?.tag == 0xA0 ? Array(facts.parts.dropFirst()) : facts.parts
        guard parts.count >= 6, let from = parts[3].parts.first?.date, let to = parts[3].parts.last?.date else { return nil }
        self.ref = ref
        whole = Array(piece.whole)
        (serial, issuer, subject) = (Array(parts[0].body), Array(parts[2].whole), Array(parts[4].whole))
        (validFrom, validTo) = (from, to)
        extensions = (parts.first { $0.tag == 0xA3 }?.parts.first?.parts ?? []).reduce(into: [:]) { found, item in
            if let name = item.parts.first, let value = item.parts.last { found[name.oid] = value.octets }
        }
    }

    init?(_ ref: SecCertificate) {
        guard let piece = DER(SecCertificateCopyData(ref) as Data) else { return nil }
        self.init(piece)
    }

    enum Part: String { case person = "2.5.4.3", organisation = "2.5.4.10", unit = "2.5.4.11" }

    private static func text(_ part: Part, of name: [UInt8]) -> String? {
        let found = (DER(name[...])?.parts ?? []).flatMap(\.parts).last { $0.parts.first?.oid == part.rawValue }?.parts.last?.text
        return found?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
    }

    var name: String? { Self.text(.person, of: subject) ?? Self.text(.unit, of: subject) ?? organisation }
    var organisation: String? { Self.text(.organisation, of: subject) }
    var issuerName: String? { Self.text(.person, of: issuer) ?? Self.text(.unit, of: issuer) ?? Self.text(.organisation, of: issuer) }
    var serialText: String { serial.drop { $0 == 0 }.map { String(format: "%02X", $0) }.joined() }
    var keyID: [UInt8]? { extensions["2.5.29.14"].flatMap { DER($0[...])?.octets } }

    /// Whether it is meant for signing documents. One that says nothing is
    /// good for everything.
    var isForSigning: Bool {
        guard let uses = extensions["2.5.29.15"].flatMap({ DER($0[...]) }), uses.body.count > 1 else { return true }
        return uses.body[uses.body.startIndex + 1] & 0b1100_0000 != 0
    }

    /// Goes by what is on this Mac alone: asking the issuer would tell it who
    /// reads which document.
    func trust(on date: Date, among others: [Certificate], isForTime: Bool = false) -> SignatureReport.Trust {
        var trust: SecTrust?
        let policy = isForTime ? SecPolicyCreateWithProperties(kSecPolicyAppleTimeStamping, nil) : SecPolicyCreateBasicX509()
        guard SecTrustCreateWithCertificates([ref] + others.map(\.ref) as CFArray, policy, &trust) == errSecSuccess, let trust else { return .unknownIssuer }
        SecTrustSetNetworkFetchAllowed(trust, false)
        SecTrustSetVerifyDate(trust, date as CFDate)
        if SecTrustEvaluateWithError(trust, nil) { return .trusted }
        if date < validFrom || date > validTo { return .expired }
        return issuer == subject ? .selfSigned : .unknownIssuer
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
