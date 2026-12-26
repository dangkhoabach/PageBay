import Foundation
import PageBayCore

/// Runs jobs one after another in a helper process, which starts with the
/// first one and goes when there has been nothing to do for a while.
///
/// A document that makes the helper crash costs only its own job.
@MainActor
final class Engine {
    /// The queue's work, and quick looks at files that must not wait for it.
    static let work = Engine(name: "work"), quick = Engine(name: "quick")

    private struct Request {
        let job: Job
        let progress: (Int, Int) -> Void
        let answer: CheckedContinuation<Outcome, any Error>
    }

    private let folder: URL
    private var helper: Helper?
    private var waiting: [Request] = []
    private var current: Request?
    private var idle: Task<Void, Never>?

    init(name: String) {
        folder = Self.root.appendingPathComponent("\(ProcessInfo.processInfo.processIdentifier)/\(name)")
    }

    func run(_ job: Job, progress: @escaping (Int, Int) -> Void = { _, _ in }) async throws -> Outcome {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { answer in
                // What a file is matters more than how small it could get.
                let place = job.action == .inspect ? waiting.firstIndex { $0.job.action != .inspect } : nil
                waiting.insert(Request(job: job, progress: progress, answer: answer), at: place ?? waiting.endIndex)
                next()
            }
        } onCancel: {
            Task { @MainActor in self.cancel(job.id) }
        }
    }

    private func cancel(_ id: UUID) {
        if let index = waiting.firstIndex(where: { $0.job.id == id }) {
            waiting.remove(at: index).answer.resume(throwing: CancellationError())
        } else if let current, current.job.id == id {
            self.current = nil
            current.answer.resume(throwing: CancellationError())
            helper?.stop()
            helper = nil
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(id.uuidString))
            next()
        }
    }

    private func next() {
        guard current == nil else { return }
        idle?.cancel()
        guard !waiting.isEmpty else {
            idle = Task { [weak self] in
                guard (try? await Task.sleep(for: .seconds(30))) != nil else { return }
                self?.helper?.finish()
                self?.helper = nil
            }
            return
        }
        let request = waiting.removeFirst()
        current = request
        do {
            if helper == nil { helper = try start() }
            helper?.send(request.job)
        } catch {
            answer(.failure(Failure(.toolFailed, "pdfwork did not start")))
        }
    }

    private func start() throws -> Helper {
        let helper = try Helper(folder: folder)
        Task { [weak self] in
            for await event in helper.events { self?.receive(event) }
            // Ended without being told to: its job took it down.
            guard let self, self.helper === helper else { return }
            self.helper = nil
            if self.current != nil { self.answer(.failure(Failure(.toolFailed, "pdfwork ended"))) }
        }
        return helper
    }

    private func receive(_ event: JobEvent) {
        guard let current, current.job.id == event.id else { return }
        switch event.kind {
        case .progress(let done, let total): current.progress(done, total)
        case .finished(let outcome): answer(.success(outcome))
        case .failed(let failure): answer(.failure(failure))
        }
    }

    private func answer(_ result: Result<Outcome, any Error>) {
        let request = current
        current = nil
        request?.answer.resume(with: result)
        next()
    }

    // MARK: - Folders

    /// Results and decrypted copies live here for the length of a job.
    private static var root: URL { FileManager.default.temporaryDirectory.appendingPathComponent("PageBay-work") }

    /// Pages being changed, until the app quits.
    static var drafts: URL { root.appendingPathComponent("\(ProcessInfo.processInfo.processIdentifier)/drafts") }

    /// Nothing of a document stays behind: at the end what this run made goes,
    /// and at the start what a run that crashed could not take away.
    static func clearFolders(ofThisRun: Bool = false) {
        let own = String(ProcessInfo.processInfo.processIdentifier)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] {
            guard let process = Int32(name), ofThisRun ? name == own : kill(process, 0) != 0 else { continue }
            try? FileManager.default.removeItem(at: root.appendingPathComponent(name))
        }
    }

    static func stopAll() {
        for engine in [work, quick] {
            engine.helper?.stop()
            engine.helper = nil
        }
        clearFolders(ofThisRun: true)
    }
}
