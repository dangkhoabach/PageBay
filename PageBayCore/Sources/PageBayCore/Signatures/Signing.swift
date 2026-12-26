import Foundation
import Security

/// Signs with a certificate. This is done by the app itself: the helper that
/// works on files never gets near a key.
public enum Signing {
    /// A certificate with its key.
    public struct Identity: Identifiable, @unchecked Sendable {
        public let id: String
        public let name: String
        public let organisation: String?
        public let issuer: String?
        public let expires: Date
        public let identity: SecIdentity
        /// Those that vouch for it, without itself.
        public let chain: [SecCertificate]
        public var isExpired: Bool { expires < Date() }

        init?(_ identity: SecIdentity, chain: [SecCertificate]? = nil) {
            var ref: SecCertificate?
            guard SecIdentityCopyCertificate(identity, &ref) == errSecSuccess, let ref, let certificate = Certificate(ref), certificate.isForSigning, let name = certificate.name else { return nil }
            (self.identity, self.name, organisation, issuer, expires) = (identity, name, certificate.organisation, certificate.issuerName, certificate.validTo)
            id = Digest.sha256.of(certificate.whole).map { String(format: "%02x", $0) }.joined()
            self.chain = (chain ?? certificate.chain).filter { SecCertificateCopyData($0) as Data != Data(certificate.whole) }
        }
    }

    /// Those in the Keychain that can sign and are still valid. Lists them
    /// only: macOS asks for permission when one is used.
    public static func identities() -> [Identity] {
        var found: CFTypeRef?
        let question: [CFString: Any] = [kSecClass: kSecClassIdentity, kSecMatchLimit: kSecMatchLimitAll, kSecReturnRef: true]
        guard SecItemCopyMatching(question as CFDictionary, &found) == errSecSuccess, let all = found as? [SecIdentity] else { return [] }
        var seen: Set<String> = []
        // macOS keeps some of its own there.
        return all.compactMap { Identity($0) }.filter { !$0.isExpired && !$0.name.hasPrefix("com.apple.") && seen.insert($0.id).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// From a .p12 or .pfx file. Nothing of it gets into the Keychain, which
    /// macOS can do only from version 15 on.
    public static func open(p12 file: URL, password: String) throws -> Identity {
        guard #available(macOS 15, *) else { throw Failure(.needsNewerSystem) }
        guard let data = try? Data(contentsOf: file) else { throw Failure(.unreadable) }
        var found: CFArray?, status = errSecAuthFailed
        let refusals = [errSecAuthFailed, errSecPkcs12VerifyFailure, errSecPassphraseRequired]
        // OpenSSL takes the bytes of an accented letter for letters.
        for password in [password, String(String.UnicodeScalarView(password.utf8.map { Unicode.Scalar($0) }))] where refusals.contains(status) {
            status = SecPKCS12Import(data as CFData, [kSecImportExportPassphrase: password, kSecImportToMemoryOnly: true] as CFDictionary, &found)
        }
        if refusals.contains(status) { throw Failure(.wrongPassword) }
        guard status == errSecSuccess else { throw Failure(.notACertificate, "\(status)") }
        for item in found as? [[CFString: Any]] ?? [] {
            guard let identity = item[kSecImportItemIdentity] else { continue }
            if let identity = Identity(identity as! SecIdentity, chain: item[kSecImportItemCertChain] as? [SecCertificate] ?? []) { return identity }
        }
        throw Failure(.notACertificate, "no key for signing")
    }

    /// Bytes for the signature with its certificates.
    static let room = 16384

    /// Signs a file that the job `prepareSignature` made, in place. May wait
    /// for the user, whom macOS asks about the key: not for the main thread.
    public static func seal(_ file: URL, with identity: SecIdentity, chain: [SecCertificate]) throws {
        var ref: SecCertificate?, key: SecKey?
        guard SecIdentityCopyCertificate(identity, &ref) == errSecSuccess, let ref, let signer = Certificate(ref), let open = SecCertificateCopyKey(ref) else { throw Failure(.notACertificate) }
        let status = SecIdentityCopyPrivateKey(identity, &key)
        guard status == errSecSuccess, let key else { throw Failure(.keyRefused, "\(status)") }
        guard let handle = try? FileHandle(forUpdating: file) else { throw Failure(.cannotWrite) }
        defer { try? handle.close() }
        let (covered, place) = try room(in: handle)

        let isLong = SecKeyGetBlockSize(open) == 48 || SecKeyGetBlockSize(open) == 66, digest: Digest = isLong ? .sha384 : .sha256
        guard let algorithm = digest.algorithm(for: open), SecKeyIsAlgorithmSupported(key, .sign, algorithm) else { throw Failure(.notACertificate, "a key of another kind") }
        let isRSA = algorithm == .rsaSignatureDigestPKCS1v15SHA256
        // What is signed: the sum of the document, and which certificate this is.
        let method = DER.sequence(DER.oid(digest.oid)), name = digest == .sha256 ? [] : method
        let facts = [("1.2.840.113549.1.9.3", DER.oid("1.2.840.113549.1.7.1")), ("1.2.840.113549.1.9.4", DER.piece(0x04, try digest.of(covered, in: handle))),
                     ("1.2.840.113549.1.9.16.2.47", DER.sequence(DER.sequence(DER.sequence(name, DER.piece(0x04, digest.of(signer.whole))))))]
            .map { DER.sequence(DER.oid($0.0), DER.piece(0x31, $0.1)) }.sorted { $0.lexicographicallyPrecedes($1) }.flatMap { $0 }
        let sum = Data(digest.of(DER.piece(0x31, facts))) as CFData
        var problem: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(key, algorithm, sum, &problem) as Data? else {
            throw Failure(.keyRefused, (problem?.takeRetainedValue()).map { "\(CFErrorGetDomain($0) as String) \(CFErrorGetCode($0))" } ?? "")
        }
        guard SecKeyVerifySignature(open, algorithm, sum, signature as CFData, nil) else { throw Failure(.toolFailed, "the key does not fit its certificate") }

        let kind = isRSA ? DER.sequence(DER.oid("1.2.840.113549.1.1.11"), DER.piece(0x05)) : DER.sequence(DER.oid(isLong ? "1.2.840.10045.4.3.3" : "1.2.840.10045.4.3.2"))
        let info = DER.sequence(DER.piece(0x02, [1]), DER.sequence(signer.issuer, DER.piece(0x02, signer.serial)), method, DER.piece(0xA0, facts), kind, DER.piece(0x04, Array(signature)))
        let others = chain.map { Array(SecCertificateCopyData($0) as Data) }.filter { $0 != signer.whole }
        let message = DER.sequence(DER.oid("1.2.840.113549.1.7.2"), DER.piece(0xA0, DER.sequence(
            DER.piece(0x02, [1]), DER.piece(0x31, method), DER.sequence(DER.oid("1.2.840.113549.1.7.1")), DER.piece(0xA0, signer.whole + others.joined()), DER.piece(0x31, info))))
        guard message.count * 2 <= place.count else { throw Failure(.toolFailed, "the signature is too long") }
        do {
            try handle.seek(toOffset: UInt64(place.lowerBound))
            try handle.write(contentsOf: Data(message.map { String(format: "%02x", $0) }.joined().utf8))
            try handle.synchronize()
        } catch { throw Failure(.cannotWrite) }
    }

    /// The room left for the signature at the end of a file, and the rest.
    private static func room(in file: FileHandle) throws -> (covered: [Range<Int>], room: Range<Int>) {
        let size = Int(try file.seekToEnd()), start = Data("/ByteRange [0 ".utf8)
        // What was added to the file is short; only a large picture is not.
        var length = 1 << 17
        while true {
            let from = max(0, size - length), end = Data(try file.bytes(from..<size))
            if let found = end.range(of: start, options: .backwards) {
                let numbers = String(decoding: end[found.upperBound...].prefix(32), as: UTF8.self).split(separator: " ").compactMap { Int($0) }
                guard numbers.count == 3, numbers[0] + 2 < numbers[1], numbers[1] + numbers[2] == size, numbers[0] >= from else { break }
                let place = numbers[0] + 1..<numbers[1] - 1
                guard end[(place.lowerBound - from)..<(place.upperBound - from)].allSatisfy({ $0 == 0x30 }) else { break }
                return ([0..<numbers[0], numbers[1]..<size], place)
            }
            if from == 0 { break }
            length *= 8
        }
        throw Failure(.cannotSign, "not prepared")
    }
}

extension Certificate {
    /// Those on this Mac that lead from it to one that needs nobody.
    var chain: [SecCertificate] {
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(ref, SecPolicyCreateBasicX509(), &trust) == errSecSuccess, let trust else { return [] }
        SecTrustSetNetworkFetchAllowed(trust, false)
        _ = SecTrustEvaluateWithError(trust, nil)
        return SecTrustCopyCertificateChain(trust) as? [SecCertificate] ?? []
    }
}
