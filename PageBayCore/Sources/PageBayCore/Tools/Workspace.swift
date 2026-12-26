import CoreGraphics
import Foundation

/// The private folder of one job. Everything is read from and written to it,
/// and it goes away with the job, whether it worked or not.
public struct Workspace: Sendable {
    public let folder: URL
    public let qpdf: QPDF

    public init(folder: URL, qpdf: QPDF) throws {
        self.folder = folder
        self.qpdf = qpdf
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch { throw Failure(.cannotWrite) }
    }

    public func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    public func remove() { try? FileManager.default.removeItem(at: folder) }

    /// A readable copy of a source: a link to the file itself, or a decrypted
    /// copy when it is protected. Links also spare qpdf odd file names.
    public func open(_ source: Source, as name: String) throws -> OpenedPDF {
        let original = URL(fileURLWithPath: source.path)
        guard FileManager.default.isReadableFile(atPath: source.path) else { throw Failure(.unreadable) }
        guard OpenedPDF.hasHeader(source.path) else { throw Failure(.notAPDF) }

        let local = url(name + ".pdf")
        try? FileManager.default.removeItem(at: local)
        var document = CGPDFDocument(original as CFURL)
        let isEncrypted = document?.isEncrypted ?? false
        if let locked = document, isEncrypted {
            let password = source.password ?? ""
            guard locked.isUnlocked || locked.unlockWithPassword(password) else {
                throw Failure(password.isEmpty ? .needsPassword : .wrongPassword)
            }
            let link = url(name + "-protected.pdf")
            try? FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
            try qpdf.run(["--password=" + password, "--decrypt", link.path, local.path], in: folder)
            document = CGPDFDocument(local as CFURL)
        } else {
            try FileManager.default.createSymbolicLink(at: local, withDestinationURL: original)
            if document == nil {
                // Core Graphics gave up: qpdf can often rebuild the file's table.
                let repaired = url(name + "-repaired.pdf")
                do { try qpdf.run([local.path, repaired.path], in: folder) } catch let failure as Failure {
                    throw failure.code == .toolFailed ? Failure(.damaged) : failure
                }
                try FileManager.default.removeItem(at: local)
                try FileManager.default.moveItem(at: repaired, to: local)
                document = CGPDFDocument(local as CFURL)
            }
        }
        guard let document, document.numberOfPages > 0 else { throw Failure(.damaged) }
        return OpenedPDF(url: local, pageCount: document.numberOfPages, protection: isEncrypted ? source : nil)
    }

    /// Puts the protection of the source back on a finished file.
    func protect(_ file: URL, like source: Source) throws {
        let plain = url("plain-\(UUID().uuidString).pdf"), original = url("protection-\(UUID().uuidString).pdf")
        try FileManager.default.moveItem(at: file, to: plain)
        try FileManager.default.createSymbolicLink(at: original, withDestinationURL: URL(fileURLWithPath: source.path))
        try qpdf.run([plain.path, "--copy-encryption=" + original.path,
                      "--encryption-file-password=" + (source.password ?? ""), file.path], in: folder)
    }

    /// The status qpdf returns is not enough to call a file finished.
    func check(_ file: URL, pages: Int) throws {
        guard let written = CGPDFDocument(file as CFURL) else { throw Failure(.toolFailed, "the result does not open") }
        if written.isEncrypted { return }
        guard written.numberOfPages == pages else {
            throw Failure(.toolFailed, "\(written.numberOfPages) pages instead of \(pages)")
        }
    }
}

public struct OpenedPDF: Sendable {
    public let url: URL
    public let pageCount: Int
    /// The source with its password, when the file is protected.
    public let protection: Source?

    /// The details go with the document, which they do not keep: it has to stay
    /// until the title is copied.
    var title: String {
        guard let document = CGPDFDocument(url as CFURL) else { return "" }
        return withExtendedLifetime(document) { document.info?.string("Title") ?? "" }
    }

    /// Whether it is a PDF at all. The header may follow up to 1024 bytes of
    /// something else.
    public static func hasHeader(_ path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        return ((try? handle.read(upToCount: 1024 + 5)) ?? Data()).range(of: Data("%PDF-".utf8)) != nil
    }
}

public struct Source: Codable, Equatable, Sendable {
    public var path: String
    public var password: String?

    public init(path: String, password: String? = nil) {
        self.path = path
        self.password = password
    }
}

func fileSize(_ url: URL) -> Int {
    ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0
}
