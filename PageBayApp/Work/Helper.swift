import Foundation
import PageBayCore
import os

/// One running `pdfwork`, inside a sandbox that has no network and may write
/// only to its own folder and to the system's cache for the program.
final class Helper: @unchecked Sendable {
    private static let log = Logger(subsystem: "com.dangkhoabach.pagebay", category: "work")
    private static let sandbox = "/usr/bin/sandbox-exec"
    private static let profile = """
        (version 1)
        (allow default)
        (deny network*)
        (deny file-write*)
        (allow file-write* (subpath (param "FOLDER")) (subpath (param "CACHE")) (literal "/dev/null") (literal "/dev/dtracehelper"))
        """

    private let process = Process()
    private let input = Pipe(), output = Pipe()
    /// Everything it says, until it ends.
    let events: AsyncStream<JobEvent>

    init(folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // The sandbox compares real paths, and the temporary folder is a link.
        let folder = folder.resolvingSymlinksInPath().path.replacingOccurrences(of: #"^/(var|tmp)/"#, with: "/private/$1/", options: .regularExpression)
        let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers")
        let program = helpers.appendingPathComponent("pdfwork").path
        var arguments = ["--folder", folder, "--qpdf", helpers.appendingPathComponent("qpdf").path]
        if let tones = Bundle.main.path(forResource: "tones-vi", ofType: "txt") { arguments += ["--tones", tones] }
        if FileManager.default.isExecutableFile(atPath: Self.sandbox) {
            let cache = NSHomeDirectory() + "/Library/Caches/pdfwork"
            process.executableURL = URL(fileURLWithPath: Self.sandbox)
            process.arguments = ["-D", "FOLDER=" + folder, "-D", "CACHE=" + cache, "-p", Self.profile, program] + arguments
        } else {
            // A later macOS without it: the work still gets done, unconfined.
            Self.log.error("sandbox-exec is missing; pdfwork runs without its sandbox")
            process.executableURL = URL(fileURLWithPath: program)
            process.arguments = arguments
        }
        var environment = ProcessInfo.processInfo.environment
        environment["TMPDIR"] = folder
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        let (events, continuation) = AsyncStream.makeStream(of: JobEvent.self)
        self.events = events
        let reader = output.fileHandleForReading
        try process.run()
        // Its own thread: a long job may say nothing for a minute, and a
        // waiting read must not hold up anything else.
        Thread.detachNewThread {
            var rest = Data()
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                rest += chunk
                while let end = rest.firstIndex(of: UInt8(ascii: "\n")) {
                    if let event = try? JSONDecoder().decode(JobEvent.self, from: rest[rest.startIndex..<end]) { continuation.yield(event) }
                    rest = Data(rest[(end + 1)...])
                }
            }
            continuation.finish()
        }
    }

    func send(_ job: Job) {
        guard var line = try? JSONEncoder().encode(job) else { return }
        line.append(UInt8(ascii: "\n"))
        // Fails when the program has just died; the end of `events` tells.
        try? input.fileHandleForWriting.write(contentsOf: line)
    }

    /// Lets it end by itself once it has nothing left to do.
    func finish() { try? input.fileHandleForWriting.close() }

    func stop() {
        guard process.isRunning else { return }
        process.terminate()
    }
}
