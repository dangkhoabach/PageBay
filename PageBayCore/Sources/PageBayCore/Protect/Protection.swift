import CoreGraphics
import Foundation

public enum Protection {
    /// Preview refuses the right password when it has an accent, although
    /// other readers take it, so only plain characters may be set.
    public static func isUsable(_ password: String) -> Bool {
        !password.isEmpty && password.utf8.count <= 127 && password.unicodeScalars.allSatisfy { (0x20...0x7E).contains($0.value) }
    }
}

extension Workspace {
    /// AES-256, the only kind PageBay writes.
    func encrypt(_ file: OpenedPDF, password: String, to output: URL) throws {
        guard Protection.isUsable(password) else { throw Failure(.passwordCharacters) }
        // The owner password is random: whoever opens the file has all rights.
        try qpdf.run([file.url.path, "--encrypt", "--user-password=" + password, "--owner-password=" + UUID().uuidString, "--bits=256", "--",
                      "--object-streams=generate", output.path], in: folder)
        guard let written = CGPDFDocument(output as CFURL), written.isEncrypted, !written.isUnlocked, written.unlockWithPassword(password),
              written.numberOfPages == file.pageCount else { throw Failure(.toolFailed, "the result is not protected") }
    }

    func removeProtection(_ file: OpenedPDF, to output: URL) throws {
        try qpdf.run([file.url.path, "--object-streams=generate", output.path], in: folder)
        guard CGPDFDocument(output as CFURL)?.isEncrypted == false else { throw Failure(.toolFailed, "the result is still protected") }
        try check(output, pages: file.pageCount)
    }

    /// With notes, stamps and form boxes drawn into the pages. Links stay.
    func flattened(_ file: OpenedPDF) throws -> URL {
        let flat = url("flat.pdf")
        try qpdf.run([file.url.path, "--generate-appearances", "--flatten-annotations=all", flat.path], in: folder)
        return flat
    }

    func clean(_ file: OpenedPDF, information: Bool, flatten: Bool, to output: URL) throws {
        let objects = try PDFObjects(of: file.url, with: qpdf, in: folder), details = information ? objects.withoutDetails : [:]
        if flatten {
            let flat = url("flat.pdf")
            defer { try? FileManager.default.removeItem(at: flat) }
            try objects.write(details, to: flat, with: qpdf, in: folder, options: ["--generate-appearances", "--flatten-annotations=all"])
            // Boxes nobody filled in stay behind, with the names and the
            // entries of the others hanging on to them.
            let rest = try PDFObjects(of: flat, with: qpdf, in: folder)
            try rest.write(rest.withoutBoxes, to: output, with: qpdf, in: folder)
        } else { try objects.write(details, to: output, with: qpdf, in: folder) }
        try check(output, pages: file.pageCount)
        if let protection = file.protection { try protect(output, like: protection) }
    }
}
