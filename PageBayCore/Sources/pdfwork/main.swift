import Foundation
import PageBayCore

// Reads one job per line from standard input and prints events, one per line.
//   pdfwork --folder <results> --qpdf <program> [--tones <table>]
// The app runs it inside a sandbox without network access that may write only
// to <results> and to the system's cache for this program.

// Parts of macOS print remarks of their own to standard output, in the middle
// of a line if it comes to that. The answers go where only we write.
let answers = FileHandle(fileDescriptor: dup(STDOUT_FILENO))
dup2(STDERR_FILENO, STDOUT_FILENO)

func argument(_ name: String) -> URL? {
    let all = CommandLine.arguments
    guard let index = all.firstIndex(of: name), all.indices.contains(index + 1) else { return nil }
    return URL(fileURLWithPath: all[index + 1])
}

guard let folder = argument("--folder"), let qpdf = argument("--qpdf") else {
    FileHandle.standardError.write(Data("usage: pdfwork --folder <results> --qpdf <program> [--tones <table>]\n".utf8))
    exit(64)
}

let encoder = JSONEncoder(), decoder = JSONDecoder()
func send(_ event: JobEvent) {
    guard let line = try? encoder.encode(event) else {
        // A page without a size has shares that are no numbers. The app waits
        // for an answer all the same.
        if case .finished = event.kind { send(JobEvent(id: event.id, kind: .failed(Failure(.damaged)))) }
        return
    }
    answers.write(line + Data("\n".utf8))
}

// Gone when the app went away without a word, such as after a crash of its own.
signal(SIGPIPE, SIG_DFL)

let runner = JobRunner(root: folder, qpdf: qpdf, toneTable: argument("--tones"))
while let line = readLine() {
    guard let job = try? decoder.decode(Job.self, from: Data(line.utf8)) else {
        FileHandle.standardError.write(Data("pdfwork: a line is not a job\n".utf8))
        exit(65)
    }
    autoreleasepool {
        do {
            send(JobEvent(id: job.id, kind: .finished(try runner.run(job) { send(JobEvent(id: job.id, kind: .progress(done: $0, total: $1))) })))
        } catch {
            send(JobEvent(id: job.id, kind: .failed(error as? Failure ?? Failure(.toolFailed))))
        }
    }
}
// The first recognition makes the system compile a model, half a minute's
// work it stores a few seconds later. Leaving sooner would throw it away.
if let last = runner.lastRecognition { Thread.sleep(forTimeInterval: max(0, 15 + last.timeIntervalSinceNow)) }
