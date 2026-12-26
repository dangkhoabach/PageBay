import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Does jobs one after another in its own folder.
public final class JobRunner {
    private let root: URL
    private let qpdf: QPDF
    private let toneTable: URL?
    private lazy var fixer: ToneFixer? = toneTable.flatMap { try? ToneFixer(table: $0) }
    /// When text was last recognised, which leaves the system a model to store.
    public private(set) var lastRecognition: Date?

    public init(root: URL, qpdf: URL, toneTable: URL?) {
        self.root = root
        self.qpdf = QPDF(program: qpdf)
        self.toneTable = toneTable
    }

    public func run(_ job: Job, progress: @escaping (Int, Int) -> Void = { _, _ in }) throws -> Outcome {
        let workspace = try Workspace(folder: root.appendingPathComponent(job.id.uuidString), qpdf: qpdf)
        do {
            let outcome = try perform(job, in: workspace, progress: progress)
            // Only results stay: links, decrypted copies and layers go now.
            let kept = Set(outcome.files.map { URL(fileURLWithPath: $0).lastPathComponent })
            for item in (try? FileManager.default.contentsOfDirectory(atPath: workspace.folder.path)) ?? [] where !kept.contains(item) {
                try? FileManager.default.removeItem(at: workspace.url(item))
            }
            if kept.isEmpty { workspace.remove() }
            return outcome
        } catch {
            workspace.remove()
            throw error as? Failure ?? Failure(.toolFailed, "\((error as NSError).domain) \((error as NSError).code)")
        }
    }

    private func perform(_ job: Job, in workspace: Workspace, progress: @escaping (Int, Int) -> Void) throws -> Outcome {
        var outcome = Outcome()
        let output = workspace.url("result.pdf")

        // Empty pages come from nowhere.
        if case .assemble(let pages, let titles) = job.action {
            var files = try job.sources.enumerated().map { index, source in
                try Self.isPicture(source.path) ? openPicture(source, index, in: workspace) : workspace.open(source, as: "source-\(index)")
            }
            let picks = try workspace.withBlanks(pages, &files)
            try workspace.assemble(picks, from: files, signposts: files.map(workspace.signposts), titles: titles, to: output)
            outcome.files = [output.path]
            return outcome
        }
        guard let first = job.sources.first else { throw Failure(.nothingSelected) }

        switch job.action {
        case .assemble: break

        case .inspect:
            outcome.inspection = try workspace.inspect(workspace.open(first, as: "source"))

        case .split(let groups):
            guard !groups.isEmpty else { throw Failure(.nothingSelected) }
            let file = try workspace.open(first, as: "source")
            if let size = groups.first?.count, size > 0, groups == (try PageRanges.every(size, pageCount: file.pageCount)) {
                outcome.files = try workspace.cut(file, every: size).map(\.path)
                break
            }
            let signposts = try workspace.signposts(of: file)
            for (index, group) in groups.enumerated() {
                let part = workspace.url("part-\(index + 1).pdf")
                try workspace.assemble(group.map { PagePick(source: 0, page: $0) }, from: [file], signposts: [signposts], to: part)
                outcome.files.append(part.path)
                progress(index + 1, groups.count)
            }

        case .compress(let level):
            let before = fileSize(URL(fileURLWithPath: first.path))
            let compressor = try Compressor(workspace.open(first, as: "source"), originalSize: before, in: workspace)
            let isSmaller = try compressor.write(level, to: output, progress: progress)
            outcome.compression = CompressionResult(before: before, after: isSmaller ? fileSize(output) : before, level: isSmaller ? level : nil)
            outcome.files = isSmaller ? [output.path] : []

        case .compressToFit(let limit):
            let before = fileSize(URL(fileURLWithPath: first.path))
            var best = CompressionResult(before: before, after: before, level: nil)
            if before > limit {
                let compressor = try Compressor(workspace.open(first, as: "source"), originalSize: before, in: workspace)
                for level in [CompressionLevel.light, .medium, .strong] {
                    // Clearly too large by the estimate: not worth the wait, but
                    // the last one is always tried.
                    if level != .strong, Double(compressor.estimate([level])[0].bytes) > Double(limit) * 1.2 { continue }
                    let attempt = workspace.url("attempt-\(level.rawValue).pdf")
                    guard try compressor.write(level, to: attempt, progress: progress), fileSize(attempt) < best.after else { continue }
                    best = CompressionResult(before: before, after: fileSize(attempt), level: level)
                    outcome.files = [attempt.path]
                    if best.after <= limit { break }
                }
            }
            outcome.compression = best

        case .estimate(let levels):
            let before = fileSize(URL(fileURLWithPath: first.path))
            let compressor = try Compressor(workspace.open(first, as: "source"), originalSize: before, in: workspace)
            outcome.estimates = compressor.estimate(levels)

        case .recognise(let languages, let fixTones):
            let usesTones = fixTones && languages.contains { $0.hasPrefix("vi") }
            let file = try workspace.open(first, as: "source")
            let result = try workspace.recognise(file, languages: languages, fixer: usesTones ? fixer : nil,
                                                 to: output, progress: progress)
            if result.alreadyText < file.pageCount { lastRecognition = Date() }
            outcome.recognition = result
            outcome.files = result.recognised > 0 ? [output.path] : []

        case .picturesToPDF(let paper, let margin):
            let pages = try Pictures.write(job.sources.map { URL(fileURLWithPath: $0.path) }, paper: paper, margin: margin, to: output, progress: progress)
            try workspace.check(output, pages: pages)
            outcome.files = [output.path]

        case .pagesToPictures(let options):
            let ending = options.format == .png ? "png" : "jpg"
            outcome.files = try Pictures.export(workspace.open(first, as: "source").url, options,
                                                name: { workspace.url("page-\($0 + 1).\(ending)") }, progress: progress).map(\.path)

        case .removePassword:
            let file = try workspace.open(first, as: "source")
            if file.protection != nil {
                try workspace.removeProtection(file, to: output)
                outcome.files = [output.path]
            }

        case .lock(let lock):
            try workspace.lock(workspace.open(first, as: "source"), lock, to: output)
            outcome.files = [output.path]

        case .describe(let about):
            try workspace.describe(workspace.open(first, as: "source"), as: about, to: output)
            outcome.files = [output.path]

        case .clean(let information, let flatten):
            try workspace.clean(workspace.open(first, as: "source"), information: information, flatten: flatten, to: output)
            outcome.files = [output.path]

        case .mark(let marks):
            try workspace.mark(workspace.open(first, as: "source"), with: marks, to: output, progress: progress)
            outcome.files = [output.path]

        case .redact(let redactions, let languages, let fixTones):
            if !languages.isEmpty { lastRecognition = Date() }
            outcome.keptSharp = try workspace.redact(workspace.open(first, as: "source"), redactions, languages: languages,
                                 fixer: fixTones && languages.contains { $0.hasPrefix("vi") } ? fixer : nil, to: output, progress: progress)
            outcome.files = [output.path]

        case .find(let words):
            outcome.found = try workspace.places(of: words, in: workspace.open(first, as: "source"))

        case .extractText:
            let text = workspace.url("result.txt")
            outcome.files = try workspace.writeText(of: workspace.open(first, as: "source"), to: text, progress: progress) ? [text.path] : []

        case .form:
            outcome.form = try workspace.form(of: workspace.open(first, as: "source"))

        case .fill(let values):
            try workspace.fill(workspace.open(first, as: "source"), values, to: output)
            outcome.files = [output.path]

        case .boxes:
            outcome.boxes = try workspace.boxes(of: workspace.open(first, as: "source"))

        case .setBoxes(let boxes, let removed):
            try workspace.setBoxes(workspace.open(first, as: "source"), boxes, removed: removed, to: output)
            outcome.files = [output.path]

        case .suggestBoxes(let pages):
            outcome.boxes = try workspace.suggestBoxes(workspace.open(first, as: "source"), pages: pages, progress: progress)

        case .paragraphs(let number):
            guard let page = CGPDFDocument(try workspace.open(first, as: "source").url as CFURL)?.page(at: number) else { throw Failure(.badRange) }
            outcome.paragraphs = PageLayout(page).blocks

        case .occurrences(let words, let wholeWords):
            outcome.occurrences = try workspace.occurrences(of: words, wholeWords: wholeWords, in: workspace.open(first, as: "source"), progress: progress)

        case .edit(let edits):
            outcome.notes = try workspace.edit(workspace.open(first, as: "source"), edits, to: output)
            outcome.files = [output.path]

        case .pictures(let number):
            guard let page = CGPDFDocument(try workspace.open(first, as: "source").url as CFURL)?.page(at: number) else { throw Failure(.badRange) }
            outcome.pictures = PageGlyphs(page).shownPictures.map(\.block)

        case .editPictures(let edits):
            try workspace.edit(workspace.open(first, as: "source"), edits, to: output)
            outcome.files = [output.path]

        case .word(let languages, let fixTones), .excel(let languages, let fixTones), .web(let languages, let fixTones), .markdown(let languages, let fixTones):
            var file = try workspace.open(first, as: "source")
            if !languages.isEmpty {
                let read = workspace.url("read.pdf")
                let result = try workspace.recognise(file, languages: languages, fixer: fixTones && languages.contains { $0.hasPrefix("vi") } ? fixer : nil, to: read, progress: progress)
                if result.recognised > 0 {
                    lastRecognition = Date()
                    file = OpenedPDF(url: read, pageCount: file.pageCount, protection: nil)
                    outcome.recognition = result
                }
            }
            let (kind, write) = switch job.action {
            case .excel: ("xlsx", workspace.writeExcel)
            case .web: ("html", workspace.writeWeb)
            case .markdown: ("md", workspace.writeMarkdown)
            default: ("docx", workspace.writeWord)
            }
            let made = workspace.url("result." + kind)
            outcome.files = try write(file, made, progress) ? [made.path] : []

        case .archive:
            try workspace.archive(workspace.open(first, as: "source"), to: output, progress: progress)
            outcome.files = [output.path]

        case .signatures:
            outcome.signatures = try workspace.signatures(of: workspace.open(first, as: "source"), first)

        case .prepareSignature(let request):
            try workspace.prepareSignature(request, in: workspace.open(first, as: "source"), first, to: output)
            outcome.files = [output.path]

        case .annotations:
            outcome.annotations = try workspace.annotations(of: workspace.open(first, as: "source"))

        case .annotate(let annotations):
            try workspace.annotate(workspace.open(first, as: "source"), with: annotations, to: output)
            outcome.files = [output.path]

        case .headings:
            outcome.annotations = try Annotations(outline: workspace.headings(of: workspace.open(first, as: "source"), progress: progress))
        }
        return outcome
    }

    public static func isPicture(_ path: String) -> Bool {
        UTType(filenameExtension: (path as NSString).pathExtension)?.conforms(to: .image) ?? false
    }

    /// How many pages the picture makes, or nil when it does not open.
    public static func pagesOfPicture(_ path: String) -> Int? {
        CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil).map(Pictures.count).flatMap { $0 > 0 ? $0 : nil }
    }

    private func openPicture(_ source: Source, _ index: Int, in workspace: Workspace) throws -> OpenedPDF {
        let page = workspace.url("picture-\(index).pdf")
        let count = try Pictures.write([URL(fileURLWithPath: source.path)], paper: .picture, margin: 0, to: page)
        return OpenedPDF(url: page, pageCount: count, protection: nil)
    }
}
