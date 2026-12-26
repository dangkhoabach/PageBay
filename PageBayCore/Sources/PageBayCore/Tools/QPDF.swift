import Foundation

/// Runs qpdf, which does every change to a PDF: it rewrites the file's own
/// objects, so outlines, links, forms and text come through untouched.
public struct QPDF: Sendable {
    public let program: URL

    public init(program: URL) {
        self.program = program
    }

    /// Arguments go through a file only the user can read: the command line
    /// of a process is visible to everyone, and passwords are among them.
    @discardableResult
    public func run(_ arguments: [String], in folder: URL) throws -> Data { try ask(arguments, in: folder).answer }

    /// Also tells whether qpdf found anything wrong with the file, and whether
    /// it had to look for the objects because the file's table is no good.
    func ask(_ arguments: [String], in folder: URL) throws -> (answer: Data, isDamaged: Bool, isRebuilt: Bool) {
        let list = folder.appendingPathComponent("arguments-\(UUID().uuidString)")
        let handle = try Self.newFile(list)
        defer { try? FileManager.default.removeItem(at: list) }
        do {
            try handle.write(contentsOf: Data(arguments.joined(separator: "\n").utf8))
            try handle.close()
        } catch { throw Failure(.cannotWrite) }

        // Complaints go to a file: with a second pipe, both would have to be
        // drained at once or a chatty file would block qpdf.
        let complaints = folder.appendingPathComponent("complaints-\(UUID().uuidString)")
        let errors = try Self.newFile(complaints)
        defer { try? FileManager.default.removeItem(at: complaints) }

        let process = Process(), output = Pipe()
        process.executableURL = program
        process.arguments = ["@" + list.path]
        process.currentDirectoryURL = folder
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        // Foundation's own way of waiting looks only every sixty milliseconds,
        // far longer than most of what is asked here takes.
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        do { try process.run() } catch { throw Failure(.toolFailed, "qpdf did not start") }
        let printed = output.fileHandleForReading.readDataToEndOfFile()
        ended.wait()

        // 3 is "done, with warnings": common with files from office scanners.
        guard process.terminationStatus == 0 || process.terminationStatus == 3 else {
            throw Self.failure(in: String(decoding: (try? Data(contentsOf: complaints)) ?? Data(), as: UTF8.self))
        }
        let isDamaged = process.terminationStatus == 3
        return (printed, isDamaged, isDamaged && ((try? Data(contentsOf: complaints)) ?? Data()).range(of: Data("reconstruct".utf8)) != nil)
    }

    /// Made in place, for this user only. Foundation would write it to the
    /// shared temporary folder first, which the sandbox refuses.
    static func newFile(_ url: URL) throws -> FileHandle {
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw Failure(.cannotWrite) }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    static func failure(in complaint: String) -> Failure {
        // It always says why, unless not even that could be written down.
        if complaint.isEmpty { return Failure(.cannotWrite, "qpdf said nothing") }
        if complaint.contains("invalid password") { return Failure(.wrongPassword) }
        if complaint.contains("No space left") || complaint.contains("Permission denied") || complaint.contains("Read-only") {
            return Failure(.cannotWrite)
        }
        if ["not a PDF file", "can't find", "unable to find", "damaged", "startxref", "trailer"].contains(where: complaint.contains) {
            return Failure(.damaged)
        }
        return Failure(.toolFailed, "qpdf refused the file")
    }
}
