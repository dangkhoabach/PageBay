import Foundation
import Security

/// A signature as programs exchange it (CMS, once PKCS #7): who signed, with
/// what, and what else they put their name to.
struct SignedMessage {
    let signer: Certificate
    let certificates: [Certificate]
    let contentType: String
    /// Only when what was signed is inside.
    let content: [UInt8]?
    let digest: Digest
    private let signature: [UInt8]
    private let isPSS: Bool
    /// By name; they are signed in place of the content.
    private let attributes: [String: DER]
    private let signedBytes: [UInt8]?
    /// The word of a third party for when this was signed.
    private let stamp: DER?

    init(_ bytes: [UInt8]) throws(SignatureReport.Obstacle) {
        guard let outer = DER(bytes[...])?.parts, outer.count > 1, outer[0].oid == "1.2.840.113549.1.7.2", let parts = outer[1].parts.first?.parts, parts.count >= 4,
              let info = parts.last?.parts.first?.parts, info.count >= 5 else { throw .contents }
        let inner = parts[2].parts
        contentType = inner.first?.oid ?? ""
        content = inner.count > 1 ? inner[1].parts.first?.octets : nil
        certificates = parts.first { $0.tag == 0xA0 }?.parts.compactMap(Certificate.init) ?? []

        let hasAttributes = info[3].tag == 0xA0, rest = info.dropFirst(hasAttributes ? 4 : 3)
        guard rest.count >= 2, let method = info[2].parts.first?.oid else { throw .contents }
        guard let digest = Digest(oid: method) else { throw .algorithm }
        self.digest = digest
        let kind = rest[rest.startIndex].parts
        isPSS = kind.first?.oid == "1.2.840.113549.1.1.10"
        if isPSS {
            // macOS checks these only when made the usual way.
            let facts = kind.dropFirst().first?.parts ?? [], inner = facts.first { $0.tag == 0xA0 }?.parts.first?.parts.first?.oid, salt = facts.first { $0.tag == 0xA2 }?.parts.first?.body.last ?? 20
            guard inner ?? Digest.sha1.oid == method, Int(salt) == digest.of([]).count else { throw .algorithm }
        }
        signature = rest[rest.startIndex + 1].octets
        attributes = hasAttributes ? Self.named(info[3]) : [:]
        // Signed as the set it is, though it is written as a part of the whole.
        signedBytes = hasAttributes ? DER.piece(0x31, Array(info[3].body)) : nil
        stamp = info.last.flatMap { $0.tag == 0xA1 ? Self.named($0)["1.2.840.113549.1.9.16.2.14"] : nil }

        let whose = info[1], found = certificates.first { certificate in
            if whose.tag & 0x1F == 0 { return certificate.keyID == whose.octets }
            guard let issuer = whose.parts.first, let serial = whose.parts.last else { return false }
            return certificate.serial == Array(serial.body) && certificate.issuer == Array(issuer.whole)
        }
        guard let found else { throw .certificate }
        signer = found
    }

    private static func named(_ attributes: DER) -> [String: DER] {
        attributes.parts.reduce(into: [:]) { found, item in
            if let name = item.parts.first, let value = item.parts.dropFirst().first?.parts.first { found[name.oid] = value }
        }
    }

    var date: Date? { attributes["1.2.840.113549.1.9.5"]?.date }

    /// Whether this was signed over content that adds up to `sum`.
    func holds(for sum: [UInt8]) throws(SignatureReport.Obstacle) -> Bool {
        guard let key = SecCertificateCopyKey(signer.ref), let algorithm = digest.algorithm(for: key, isPSS: isPSS) else { throw .algorithm }
        var signed = sum
        if let signedBytes {
            guard attributes["1.2.840.113549.1.9.4"]?.octets == sum, isBySigner else { return false }
            signed = digest.of(signedBytes)
        }
        return SecKeyVerifySignature(key, algorithm, Data(signed) as CFData, Data(signature) as CFData, nil)
    }

    /// Newer signatures say which certificate they belong to, so that nobody
    /// can hand in another one for the same key.
    private var isBySigner: Bool {
        func first(_ name: String) -> [DER]? { attributes[name]?.parts.first?.parts.first?.parts }
        if let named = first("1.2.840.113549.1.9.16.2.47") {
            let method = named.first?.tag == 0x30 ? named.first?.parts.first.flatMap { Digest(oid: $0.oid) } : .sha256
            return method.map { method in named.contains { $0.tag == 0x04 && $0.octets == method.of(signer.whole) } } ?? false
        }
        if let named = first("1.2.840.113549.1.9.16.2.12") { return named.first?.octets == Digest.sha1.of(signer.whole) }
        return true
    }

    // MARK: - Time

    /// When this message is itself the word of a third party on the time: the
    /// time, and the sum of what was there then.
    var time: (date: Date, method: Digest, sum: [UInt8])? {
        guard contentType == "1.2.840.113549.1.9.16.1.4", let content, let facts = DER(content[...])?.parts, facts.count >= 5, let date = facts[4].date,
              facts[2].parts.count > 1, let method = facts[2].parts[0].parts.first.flatMap({ Digest(oid: $0.oid) }) else { return nil }
        return (date, method, facts[2].parts[1].octets)
    }

    /// The date a third party gave this signature, if its word holds.
    var stamped: SignatureReport.Stamp? {
        guard let stamp, let token = try? SignedMessage(Array(stamp.whole)), let time = token.time, time.sum == time.method.of(signature), token.isOwnWord else { return nil }
        return token.asStamp(time.date)
    }

    /// Whether the content inside is what was signed.
    var isOwnWord: Bool { content.map { (try? holds(for: digest.of($0))) ?? false } ?? false }

    func asStamp(_ date: Date) -> SignatureReport.Stamp {
        .init(date: date, authority: signer.name, isTrusted: signer.trust(on: date, among: certificates, isForTime: true) == .trusted)
    }
}
