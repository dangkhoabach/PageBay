import CoreGraphics
import Foundation
import PDFKit
import Security
import Testing
@testable import PageBayCore

struct SignatureTests {
    private let samples = Samples()

    /// Opening a certificate without touching the Keychain needs macOS 15.
    private static let canOpen = if #available(macOS 15, *) { true } else { false }

    // MARK: - Helpers

    @discardableResult
    private func openssl(_ arguments: [String]) throws -> (status: Int32, answer: Data) {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        process.arguments = arguments
        process.currentDirectoryURL = samples.folder
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let answer = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, answer)
    }

    /// A certificate that vouches for itself, made for this test alone.
    func identity(_ key: String = "rsa", subject: String = "/O=Công ty Mẫu/CN=Nguyễn Văn Ký", password: String = "secret") throws -> Signing.Identity {
        if key == "rsa" { try openssl(["genrsa", "-out", "key.pem", "2048"]) } else { try openssl(["ecparam", "-name", key, "-genkey", "-noout", "-out", "key.pem"]) }
        try Data("[req]\ndistinguished_name=name\nx509_extensions=more\n[name]\n[more]\nsubjectKeyIdentifier=hash\nbasicConstraints=CA:true\nkeyUsage=digitalSignature,keyCertSign\n".utf8).write(to: samples.url("made.cnf"))
        try openssl(["req", "-config", "made.cnf", "-x509", "-new", "-key", "key.pem", "-utf8", "-subj", subject, "-days", "30", "-out", "cert.pem"])
        // From a file: accents in arguments are taken apart on the way.
        try Data(password.utf8).write(to: samples.url("password"))
        try openssl(["pkcs12", "-export", "-inkey", "key.pem", "-in", "cert.pem", "-passout", "file:password", "-out", "me.p12"])
        do { return try Signing.open(p12: samples.url("me.p12"), password: password) } catch let failure as Failure where failure.code == .notACertificate && key != "rsa" {
            // macOS finds nothing in one of some hundred files that its own
            // openssl makes for this kind of key.
            return try identity(key, subject: subject, password: password)
        }
    }

    private func request(_ look: SignatureLook? = nil) -> SignatureRequest {
        SignatureRequest(name: "Nguyễn Văn Ký", reason: "Đồng ý (bản cuối)", location: "Hà Nội", date: Date().addingTimeInterval(1), look: look)
    }

    private func prepare(_ file: URL, _ request: SignatureRequest) throws -> URL {
        URL(fileURLWithPath: try samples.runner().run(Job(sources: [Source(path: file.path)], action: .prepareSignature(request))).files[0])
    }

    func sign(_ file: URL, with identity: Signing.Identity, look: SignatureLook? = nil) throws -> URL {
        let signed = try prepare(file, request(look))
        try Signing.seal(signed, with: identity.identity, chain: identity.chain)
        return signed
    }

    func check(_ file: URL) throws -> [SignatureReport] {
        try #require(try samples.runner().run(Job(sources: [Source(path: file.path)], action: .signatures)).signatures)
    }

    /// The signed bytes and the room between them, of the last signature.
    private func parts(_ file: URL) throws -> (signed: Data, room: Range<Int>) {
        let data = try Data(contentsOf: file), text = String(decoding: data, as: Unicode.ASCII.self)
        let numbers = try #require(text.matches(of: /\/ByteRange \[0 (\d+) (\d+) (\d+)\]/).last)
        let (start, end) = (Int(numbers.1)!, Int(numbers.2)!)
        return (data[..<start] + data[end...], start + 1..<end - 1)
    }

    /// Puts what another program signed into the room.
    private func put(_ message: Data, into file: URL) throws {
        var data = try Data(contentsOf: file)
        let room = try parts(file).room, signs = message.map { String(format: "%02X", $0) }.joined()
        data.replaceSubrange(room, with: Data((signs + String(repeating: "0", count: room.count - signs.count)).utf8))
        try data.write(to: file)
    }

    private func expectSound(_ file: URL, pages: Int = 1) throws {
        #expect(String(decoding: try QPDF(program: Samples.qpdf!).run(["--check", file.path], in: samples.folder), as: UTF8.self).contains("No syntax or stream encoding errors"))
        #expect(CGPDFDocument(file as CFURL)?.numberOfPages == pages && PDFDocument(url: file)?.pageCount == pages)
    }

    /// Adds objects the way other programs do.
    private func add(_ objects: [(Int, String)], to file: URL) throws {
        var data = try Data(contentsOf: file), places: [(Int, Int)] = []
        let text = String(decoding: data, as: Unicode.ASCII.self), previous = text.matches(of: /startxref\s+(\d+)/).last!.1, size = text.matches(of: /\/Size (\d+)/).last!.1, root = text.matches(of: /\/Root (\d+)/).last!.1
        for (number, body) in objects {
            places.append((number, data.count))
            data += Data("\(number) 0 obj\n\(body)\nendobj\n".utf8)
        }
        let table = data.count
        data += Data("xref\n\(places.map { String(format: "%d 1\n%010d 00000 n \n", $0.0, $0.1) }.joined())trailer\n<</Root \(root) 0 R/Size \(size)/Prev \(previous)>>\nstartxref\n\(table)\n%%EOF\n".utf8)
        try data.write(to: file)
    }

    // MARK: - Signing

    @Test(.enabled(if: canOpen), arguments: ["rsa", "prime256v1", "secp384r1"], [false, true])
    func aSignedFileIsIntact(key: String, isPacked: Bool) throws {
        var file = samples.text("letter.pdf", pages: 2)
        if isPacked {
            file = samples.url("packed.pdf")
            try QPDF(program: Samples.qpdf!).run([samples.url("letter.pdf").path, "--object-streams=generate", file.path], in: samples.folder)
        }
        let before = try Data(contentsOf: file), box = CGRect(x: 0.5, y: 0.1, width: 0.4, height: 0.12)
        let identity = try identity(key), signed = try sign(file, with: identity, look: SignatureLook(page: 2, box: box, title: "Nguyễn Văn Ký", lines: ["Ngày ký: 26/12/2026"]))
        #expect(try Data(contentsOf: signed).starts(with: before))
        try expectSound(signed, pages: 2)

        let report = try #require(try check(signed).first)
        #expect(report.state == .intact && report.trust == .selfSigned && !report.isTimestamp)
        #expect(report.signer == "Nguyễn Văn Ký" && report.organisation == "Công ty Mẫu" && report.issuer == "Nguyễn Văn Ký")
        #expect(report.reason == "Đồng ý (bản cuối)" && report.location == "Hà Nội")
        #expect(abs(report.date?.timeIntervalSinceNow ?? 1000) < 120 && report.dateSource == .file)
        #expect(report.page == 2 && abs((report.box?.minX ?? 0) - 0.5) < 0.001 && abs((report.box?.height ?? 0) - 0.12) < 0.001)
        #expect(identity.name == "Nguyễn Văn Ký" && !identity.isExpired && identity.chain.isEmpty)
        #expect(pageText(signed.path, 1) == pageText(file.path, 1))
        #expect(Drawn(signed.path, 2).ink(box) > Drawn(file.path, 2).ink(box) + 0.01)

        // Another program agrees.
        let (covered, room) = try parts(signed), signs = String(decoding: try Data(contentsOf: signed)[room], as: UTF8.self)
        let message = try #require(DER(Data(stride(from: 0, to: signs.count, by: 2).map { offset in
            let start = signs.index(signs.startIndex, offsetBy: offset)
            return UInt8(signs[start..<signs.index(start, offsetBy: 2)], radix: 16)!
        })))
        try Data(message.whole).write(to: samples.url("message.der"))
        try covered.write(to: samples.url("covered"))
        #expect(try openssl(["cms", "-verify", "-inform", "DER", "-in", "message.der", "-content", "covered", "-binary", "-CAfile", "cert.pem", "-purpose", "any", "-out", "/dev/null"]).status == 0)
    }

    @Test(.enabled(if: canOpen)) func aSecondSignatureLeavesTheFirstGood() throws {
        let identity = try identity(), first = try sign(samples.text("contract.pdf", pages: 1), with: identity)
        let second = try sign(first, with: identity, look: SignatureLook(page: 1, box: CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.1), title: "Bên B"))
        try expectSound(second)
        let reports = try check(second)
        #expect(reports.map(\.state) == [.signedAgain, .intact] && reports.map(\.field) == ["Signature1", "Signature2"])
        #expect(reports.map(\.page) == [nil, 1])
    }

    /// The page is turned, and its lists are objects of their own.
    @Test(.enabled(if: canOpen), arguments: [0, 90, 180, 270])
    func formsAndTurnedPagesAreSigned(rotation: Int) throws {
        let file = samples.raw("form.pdf", [
            "<</Type/Catalog/Pages 2 0 R/AcroForm 4 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 400 600]>>",
            "<</Type/Page/Parent 2 0 R/Rotate \(rotation)/Annots 5 0 R>>", "<</Fields 5 0 R/DA(/F 0 Tf 0 g)>>", "[6 0 R]",
            "<</Type/Annot/Subtype/Widget/FT/Tx/T(Signature1)/V(\\(x\\) \\101)/P 3 0 R/Rect[50 500 350 520]>>",
        ])
        // Written by hand, without a table: that is for qpdf to add.
        let sound = samples.url("sound.pdf")
        try QPDF(program: Samples.qpdf!).run([file.path, "--object-streams=disable", sound.path], in: samples.folder)
        let picture = samples.photo("ink.png", type: .png, width: 300, height: 100), box = CGRect(x: 0.2, y: 0.3, width: 0.5, height: 0.2)
        let signed = try sign(sound, with: identity(), look: SignatureLook(page: 1, box: box, title: "", picture: picture.path))
        try expectSound(signed)
        let report = try #require(try check(signed).first)
        #expect(report.state == .intact && report.field == "Signature2")
        #expect(abs((report.box?.minX ?? 0) - 0.2) < 0.002 && abs((report.box?.minY ?? 0) - 0.3) < 0.002 && abs((report.box?.width ?? 0) - 0.5) < 0.002)
        // The red corner of the picture is up and to the left, as one reads it.
        let size = rotation % 180 == 0 ? CGSize(width: 400, height: 600) : CGSize(width: 600, height: 400), room = CGSize(width: size.width * 0.5, height: size.height * 0.2)
        let scale = min((room.width - 8) / 300, (room.height - 8) / 100), left = 0.45 - 150 * scale / size.width, top = 0.4 + 50 * scale / size.height
        // PDFKit cuts signatures off on turned pages, those of others too.
        let flat = samples.url("flat.pdf")
        try QPDF(program: Samples.qpdf!).run([signed.path, "--flatten-annotations=all", flat.path], in: samples.folder)
        let color = Drawn(flat.path).color(left + 20 * scale / size.width, top - 10 * scale / size.height)
        #expect(color[0] > 200 && color[1] < 90)
        let form = try #require(try samples.runner().run(Job(sources: [Source(path: signed.path)], action: .form)).form)
        #expect(form.fields.map(\.values) == [["(x) A"]])
    }

    @Test func filesThatCannotTakeASignatureAreRefused() throws {
        func refusal(_ file: URL, _ password: String? = nil) -> Failure.Code? {
            do { _ = try samples.runner().run(Job(sources: [Source(path: file.path, password: password)], action: .prepareSignature(request()))) } catch { return (error as? Failure)?.code }
            return nil
        }
        let file = samples.text("plain.pdf", pages: 1), locked = samples.url("locked.pdf"), broken = samples.url("broken.pdf")
        try QPDF(program: Samples.qpdf!).run([file.path, "--encrypt", "--user-password=a", "--owner-password=b", "--bits=256", "--", locked.path], in: samples.folder)
        #expect(refusal(locked, "a") == .cannotSign)
        var data = try Data(contentsOf: file)
        data.removeSubrange(200..<240)
        try data.write(to: broken)
        #expect(refusal(broken) == .cannotSign)
        #expect(refusal(file) == nil)
        #expect(throws: Failure(.cannotSign, "not prepared")) { try Self.sealed(file) }
    }

    private static func sealed(_ file: URL) throws {
        let samples = SignatureTests()
        guard canOpen else { throw Failure(.cannotSign, "not prepared") }
        try Signing.seal(file, with: samples.identity().identity, chain: [])
    }

    @Test(.enabled(if: canOpen)) func certificatesThatDoNotOpenSayWhy() throws {
        #expect(try identity(password: "mật khẩu").name == "Nguyễn Văn Ký")
        #expect(throws: Failure(.wrongPassword)) { _ = try Signing.open(p12: samples.url("me.p12"), password: "khác") }
        do { _ = try Signing.open(p12: samples.url("cert.pem"), password: "") } catch { #expect((error as? Failure)?.code == .notACertificate) }
    }

    // MARK: - Checking

    @Test(.enabled(if: canOpen)) func anyChangeBreaksIt() throws {
        let signed = try sign(samples.text("letter.pdf", pages: 1), with: identity()), data = try Data(contentsOf: signed), room = try parts(signed).room
        for place in [20, 1000, room.lowerBound - 30, room.upperBound + 40, data.count - 3] {
            var changed = data
            changed[place] ^= 1
            let file = samples.url("changed-\(place).pdf")
            try changed.write(to: file)
            // So much so that it may not be a PDF any more.
            for report in (try? check(file)) ?? [] { #expect(report.state == .broken, "\(place)") }
        }
        // Written anew, which moves everything. Who signed is still known.
        let locked = samples.url("locked.pdf")
        try QPDF(program: Samples.qpdf!).run([signed.path, "--encrypt", "--user-password=a", "--owner-password=b", "--bits=256", "--", locked.path], in: samples.folder)
        let report = try #require(try samples.runner().run(Job(sources: [Source(path: locked.path, password: "a")], action: .signatures)).signatures?.first)
        #expect(report.state == .broken && report.signer == "Nguyễn Văn Ký" && report.reason == nil)
        // Words put next to a signature that is good.
        let kind = try #require(data.range(of: Data("/Adobe.PPKLite".utf8))), start = try #require(data.range(of: Data(" 0 obj\n".utf8), options: .backwards, in: 0..<kind.lowerBound)), end = try #require(data.range(of: Data("\nendobj".utf8), in: kind.upperBound..<data.count))
        let number = Int(String(decoding: data[..<start.lowerBound].suffix(4), as: UTF8.self).split(separator: "\n").last!)!, file = samples.url("other-words.pdf")
        try data.write(to: file)
        try add([(number, String(decoding: data[start.upperBound..<end.lowerBound], as: UTF8.self).replacingOccurrences(of: "/Reason <", with: "/Reason (No)/Other <"))], to: file)
        let other = try #require(try check(file).first)
        #expect(other.state == .broken && other.reason == nil)
    }

    @Test(.enabled(if: canOpen)) func laterAdditionsAreToldApart() throws {
        // Its page asks for an object that is not there.
        let file = samples.url("trap.pdf")
        var data = Data("%PDF-1.7\n".utf8), places: [Int] = []
        for (index, body) in ["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 400 600]>>", "<</Type/Page/Parent 2 0 R/Resources 5 0 R/Contents 4 0 R>>", Samples.stream("", "/X Do"), "<</XObject<</X 9 0 R>>>>"].enumerated() {
            places.append(data.count)
            data += Data("\(index + 1) 0 obj\n\(body)\nendobj\n".utf8)
        }
        let table = data.count
        data += Data("xref\n0 6\n0000000000 65535 f \n\(places.map { String(format: "%010d 00000 n \n", $0) }.joined())trailer\n<</Root 1 0 R/Size 6>>\nstartxref\n\(table)\n%%EOF\n".utf8)
        try data.write(to: file)
        let signed = try sign(file, with: identity())
        #expect(try check(signed).map(\.state) == [.intact])
        func added(_ name: String, _ objects: [(Int, String)]) throws -> SignatureReport.State? {
            let copy = samples.url(name)
            try FileManager.default.copyItem(at: signed, to: copy)
            try add(objects, to: copy)
            return try check(copy).first?.state
        }
        #expect(try added("page.pdf", [(3, "<</Type/Page/Parent 2 0 R>>")]) == .addedTo)
        #expect(try added("drawing.pdf", [(4, Samples.stream("", "0 0 90 90 re f"))]) == .addedTo)
        #expect(try added("missing.pdf", [(9, Samples.stream("/Type/XObject/Subtype/Form/BBox[0 0 90 90]", "0 0 90 90 re f"))]) == .addedTo)
        #expect(try added("unused.pdf", [(90, "<</Some(thing)>>")]) == .signedAgain)
        let tail = samples.url("tail.pdf")
        try (Data(contentsOf: signed) + Data("\n% more words\n".utf8)).write(to: tail)
        #expect(try check(tail).map(\.state) == [.signedAgain])
        try (Data(contentsOf: signed) + Data("\r\n".utf8)).write(to: tail)
        #expect(try check(tail).map(\.state) == [.intact])
    }

    /// What other programs write into the same room.
    @Test(.enabled(if: canOpen), arguments: [["-md", "sha1"], ["-md", "sha512"], ["-md", "sha256", "-noattr"], ["-md", "sha384", "-keyopt", "rsa_padding_mode:pss", "-keyopt", "rsa_pss_saltlen:-1"], ["-md", "sha256", "-keyid"], ["-md", "sha256", "-nocerts"]])
    func otherWaysOfSigningAreRead(options: [String]) throws {
        _ = try identity()
        let file = try prepare(samples.text("letter.pdf", pages: 1), request())
        try parts(file).signed.write(to: samples.url("covered"))
        #expect(try openssl(["cms", "-sign", "-binary", "-in", "covered", "-signer", "cert.pem", "-inkey", "key.pem", "-outform", "DER", "-out", "message.der"] + options).status == 0)
        try put(Data(contentsOf: samples.url("message.der")), into: file)
        let report = try #require(try check(file).first)
        #expect(report.state == (options.contains("-nocerts") ? .unknown(.certificate) : .intact))
        if !options.contains("-noattr"), !options.contains("-nocerts") { #expect(report.dateSource == .signature && abs(report.date?.timeIntervalSinceNow ?? 1000) < 120) }
    }

    @Test(.enabled(if: canOpen)) func anOlderKindSignsTheSum() throws {
        _ = try identity()
        let file = try prepare(samples.text("letter.pdf", pages: 1), request())
        var data = try Data(contentsOf: file)
        data.replaceSubrange(try #require(data.range(of: Data("/ETSI.CAdES.detached".utf8))), with: Data("/adbe.pkcs7.sha1    ".utf8))
        try data.write(to: file)
        try Data(Digest.sha1.of(parts(file).signed)).write(to: samples.url("sum"))
        try openssl(["cms", "-sign", "-binary", "-nodetach", "-in", "sum", "-signer", "cert.pem", "-inkey", "key.pem", "-md", "sha1", "-outform", "DER", "-out", "message.der"])
        try put(Data(contentsOf: samples.url("message.der")), into: file)
        #expect(try check(file).map(\.state) == [.intact])
        data = try Data(contentsOf: file)
        data[30] ^= 1
        try data.write(to: file)
        #expect(try check(file).map(\.state) == [.broken])
    }

    @Test func aFileWithoutSignaturesHasNone() throws {
        #expect(try check(samples.text("letter.pdf", pages: 1)).isEmpty)
    }

    @Test func piecesThatSayTheirLengthAtTheEndAreRead() throws {
        // 30 80 (04 02 AB CD) (24 80 (04 01 01) (04 01 02) 00 00) 00 00, and zeros after it.
        let piece = try #require(DER(Data([0x30, 0x80, 0x04, 0x02, 0xAB, 0xCD, 0x24, 0x80, 0x04, 0x01, 0x01, 0x04, 0x01, 0x02, 0, 0, 0, 0, 0, 0, 0, 0])))
        #expect(piece.parts.map(\.octets) == [[0xAB, 0xCD], [1, 2]] && piece.whole.count == 18)
        #expect(DER(Data(DER.oid("1.2.840.113549.1.9.16.2.47")))?.oid == "1.2.840.113549.1.9.16.2.47" && DER(Data([0x06, 0x03, 0x55, 0x04, 0x03]))?.oid == "2.5.4.3")
        #expect(DER(Data(DER.piece(0x04, [UInt8](repeating: 7, count: 300))))?.body.count == 300)
        for broken: [UInt8] in [[], [0x30], [0x30, 0x80], [0x30, 0x85, 1, 1, 1, 1, 1], [0x30, 0x7F, 0], [0x1F, 0x01, 0x00], [UInt8](repeating: 0x30, count: 9) + [0x80]] { #expect(DER(Data(broken)) == nil) }
        #expect(DER(Data(Array(repeating: [0x30, 0x80], count: 5000).joined())) == nil)
    }

    @Test(.enabled(if: canOpen)) func damagedSignaturesDoNoHarm() throws {
        _ = try identity()
        try Data("words".utf8).write(to: samples.url("covered"))
        try openssl(["cms", "-sign", "-binary", "-in", "covered", "-signer", "cert.pem", "-inkey", "key.pem", "-outform", "DER", "-out", "message.der"])
        let whole = [UInt8](try Data(contentsOf: samples.url("message.der"))), sum = Digest.sha256.of(Array("words".utf8))
        #expect(try SignedMessage(whole).holds(for: sum))
        var seed: UInt32 = 7, held = 0
        for _ in 0..<1500 {
            var bytes = whole
            for _ in 0..<3 {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                bytes[Int(seed >> 8) % bytes.count] = UInt8(truncatingIfNeeded: seed >> 3)
            }
            if let message = try? SignedMessage(bytes), (try? message.holds(for: sum)) == true { held += 1 }
        }
        // Not every byte counts: what is not signed may change.
        #expect(held < 150)
    }

    @Test func timesAreReadWithTheirZone() {
        let date = Date(timeIntervalSince1970: 1_798_000_000)
        #expect(Date(digits: String(date.pdfText.dropFirst(2))) == date)
        #expect(Date(digits: "20261226093000+07'00'") == Date(digits: "20261226023000Z") && Date(digits: "2026") == Date(digits: "20260101000000Z") && Date(digits: "x") == nil)
    }
}
