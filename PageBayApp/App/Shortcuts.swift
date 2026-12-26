import AppIntents
import PageBayCore
import UniformTypeIdentifiers

/// PageBay's actions in Shortcuts and Spotlight. They hand back files, or
/// text, for the next action, and leave the originals and the queue alone.

struct CompressIntent: AppIntent {
    static let title: LocalizedStringResource = "Compress PDFs"
    static let description = IntentDescription("Makes PDF files smaller. One that cannot get smaller comes back as it is.")
    static var parameterSummary: some ParameterSummary { Summary("Compress \(\.$files), \(\.$level)") }

    @Parameter(title: "PDFs", supportedTypeIdentifiers: ["com.adobe.pdf"]) var files: [IntentFile]
    @Parameter(title: "Level", default: .medium) var level: LevelChoice

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> { .result(value: try await ShortcutWork.each(files, [.compress(level.level)])) }
}

struct ReadIntent: AppIntent {
    static let title: LocalizedStringResource = "Make PDFs Searchable"
    static let description = IntentDescription("Reads the pages that are only pictures, in the languages chosen in PageBay, and adds their words.")
    static var parameterSummary: some ParameterSummary { Summary("Make \(\.$files) searchable") }

    @Parameter(title: "PDFs", supportedTypeIdentifiers: ["com.adobe.pdf"]) var files: [IntentFile]

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> { .result(value: try await ShortcutWork.each(files, [SettingsStore.shared.settings.reading])) }
}

struct TextIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Text from PDF"
    static let description = IntentDescription("The words of all pages. Pages that are only pictures are read first.")
    static var parameterSummary: some ParameterSummary { Summary("Get the text of \(\.$file)") }

    @Parameter(title: "PDF", supportedTypeIdentifiers: ["com.adobe.pdf"]) var file: IntentFile

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let made = try await ShortcutWork.run([file], [SettingsStore.shared.settings.reading, .extractText])
        return .result(value: made.first.map { String(decoding: $0.data, as: UTF8.self) } ?? "")
    }
}

struct WordIntent: AppIntent {
    static let title: LocalizedStringResource = "Convert PDFs to Word, Excel or Web"
    static let description = IntentDescription("Word documents, spreadsheets of the tables, web pages or Markdown. Pages that are only pictures are read first.")
    static var parameterSummary: some ParameterSummary { Summary("Convert \(\.$files) to \(\.$format)") }

    @Parameter(title: "PDFs", supportedTypeIdentifiers: ["com.adobe.pdf"]) var files: [IntentFile]
    @Parameter(title: "Format", default: .word) var format: ExportFormat

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        // Not the PDF itself in place of another document.
        var made: [IntentFile] = []
        for file in files { made += try await ShortcutWork.run([file], [SettingsStore.shared.settings.export(format)]) }
        return .result(value: made)
    }
}

struct JoinIntent: AppIntent {
    static let title: LocalizedStringResource = "Put PDFs and Pictures Together"
    static let description = IntentDescription("One PDF with the pages of all files, in their order. A picture becomes a page.")
    static var parameterSummary: some ParameterSummary { Summary("Put \(\.$files) together") }

    @Parameter(title: "Files", supportedTypeIdentifiers: ["com.adobe.pdf", "public.image"]) var files: [IntentFile]

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> { .result(value: try await ShortcutWork.join(files)) }
}

struct SplitIntent: AppIntent {
    static let title: LocalizedStringResource = "Split PDF"
    static let description = IntentDescription("Takes a PDF apart into files of a few pages each.")
    static var parameterSummary: some ParameterSummary { Summary("Split \(\.$file) every \(\.$size) pages") }

    @Parameter(title: "PDF", supportedTypeIdentifiers: ["com.adobe.pdf"]) var file: IntentFile
    @Parameter(title: "Pages in a File", default: 1, inclusiveRange: (1, 10000)) var size: Int

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> { .result(value: try await ShortcutWork.split(file, every: size)) }
}

struct NumberIntent: AppIntent {
    static let title: LocalizedStringResource = "Number PDF Pages"
    static let description = IntentDescription("Writes a number on every page.")
    static var parameterSummary: some ParameterSummary {
        Summary("Number the pages of \(\.$files) at the \(\.$position)") {
            \.$first
            \.$skipped
        }
    }

    @Parameter(title: "PDFs", supportedTypeIdentifiers: ["com.adobe.pdf"]) var files: [IntentFile]
    @Parameter(title: "Position", default: .bottomCenter) var position: PositionChoice
    @Parameter(title: "First Number", default: 1, inclusiveRange: (0, 1_000_000)) var first: Int
    @Parameter(title: "Pages to Leave Out at the Start", default: 0, inclusiveRange: (0, 10000)) var skipped: Int

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        .result(value: try await ShortcutWork.each(files, [.mark([.numbers(.init(position: position.position, first: first, skipped: skipped))])]))
    }
}

struct WatermarkIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Watermark to PDFs"
    static let description = IntentDescription("Writes large pale words across every page.")
    static var parameterSummary: some ParameterSummary { Summary("Write \(\.$words) across \(\.$files)") }

    @Parameter(title: "Words") var words: String
    @Parameter(title: "PDFs", supportedTypeIdentifiers: ["com.adobe.pdf"]) var files: [IntentFile]

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> { .result(value: try await ShortcutWork.each(files, [.mark([.words(.init(text: words))])])) }
}

struct ArchiveIntent: AppIntent {
    static let title: LocalizedStringResource = "Convert to PDF/A"
    static let description = IntentDescription("Makes PDF/A-2b files, the kind made to be kept for years.")
    static var parameterSummary: some ParameterSummary { Summary("Convert \(\.$files) to PDF/A") }

    @Parameter(title: "PDFs", supportedTypeIdentifiers: ["com.adobe.pdf"]) var files: [IntentFile]

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> { .result(value: try await ShortcutWork.each(files, [.archive])) }
}

struct LockIntent: AppIntent {
    static let title: LocalizedStringResource = "Set PDF Password"
    static let description = IntentDescription("AES-256. Without the password nobody can open the files, and nobody can recover it.")
    static var parameterSummary: some ParameterSummary { Summary("Lock \(\.$files) with \(\.$password)") }

    @Parameter(title: "PDFs", supportedTypeIdentifiers: ["com.adobe.pdf"]) var files: [IntentFile]
    @Parameter(title: "Password") var password: String

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> { .result(value: try await ShortcutWork.each(files, [.lock(Lock(password: password))])) }
}

struct UnlockIntent: AppIntent {
    static let title: LocalizedStringResource = "Remove PDF Password"
    static let description = IntentDescription("Copies that open without a password. You need to know the one they have.")
    static var parameterSummary: some ParameterSummary { Summary("Unlock \(\.$files) with \(\.$password)") }

    @Parameter(title: "PDFs", supportedTypeIdentifiers: ["com.adobe.pdf"]) var files: [IntentFile]
    @Parameter(title: "Password") var password: String

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> { .result(value: try await ShortcutWork.each(files, [.removePassword], password: password)) }
}

// MARK: - Choices

extension ExportFormat: AppEnum {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Format"
    static let caseDisplayRepresentations: [ExportFormat: DisplayRepresentation] = [.word: "Word", .excel: "Excel", .web: "Web page", .markdown: "Markdown"]
}

enum LevelChoice: String, AppEnum {
    case light, medium, strong, blackAndWhite

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Level"
    static let caseDisplayRepresentations: [LevelChoice: DisplayRepresentation] = [.light: "Slight", .medium: "Medium", .strong: "Strong", .blackAndWhite: "Black and white"]

    var level: CompressionLevel { CompressionLevel(rawValue: rawValue)! }
}

enum PositionChoice: String, AppEnum {
    case topLeft, topCenter, topRight, bottomLeft, bottomCenter, bottomRight

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Position"
    static let caseDisplayRepresentations: [PositionChoice: DisplayRepresentation] = [
        .topLeft: "Top left", .topCenter: "Top centre", .topRight: "Top right", .bottomLeft: "Bottom left", .bottomCenter: "Bottom centre", .bottomRight: "Bottom right",
    ]

    var position: Mark.Numbers.Position { Mark.Numbers.Position(rawValue: rawValue)! }
}

struct PageBayShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CompressIntent(), phrases: ["Compress PDFs with \(.applicationName)"], shortTitle: "Compress PDFs", systemImageName: "arrow.down.right.and.arrow.up.left")
        AppShortcut(intent: ReadIntent(), phrases: ["Make PDFs searchable with \(.applicationName)"], shortTitle: "Make PDFs Searchable", systemImageName: "text.viewfinder")
        AppShortcut(intent: JoinIntent(), phrases: ["Put PDFs together with \(.applicationName)"], shortTitle: "Put PDFs and Pictures Together", systemImageName: "square.grid.2x2")
    }
}

// MARK: - The work

struct ShortcutFailure: Error, CustomLocalizedStringResourceConvertible {
    let localizedStringResource: LocalizedStringResource

    init(_ failure: Failure) { localizedStringResource = failure.code.words }
}

@MainActor
enum ShortcutWork {
    private static var running = 0
    static var isRunning: Bool { running > 0 }

    /// Every file for itself. One that needs no change comes back as it is.
    static func each(_ files: [IntentFile], _ steps: [Job.Action], password: String? = nil) async throws -> [IntentFile] {
        var made: [IntentFile] = []
        for file in files { made.append(try await run([file], steps, password: password).first ?? file) }
        return made
    }

    static func join(_ files: [IntentFile]) async throws -> IntentFile {
        try await withFolder { folder in
            let sources = try place(files, in: folder), picks = try await pages(of: sources)
            // As on the page Pages: each document has its part of the outline.
            let titles = zip(files, sources).map { JobRunner.isPicture($1.path) ? nil : ($0.filename as NSString).deletingPathExtension }
            guard let made = try await perform(sources, [.assemble(pages: picks, titles: titles.count { $0 != nil } > 1 ? titles : [])], named: files.first?.filename).first else { throw ShortcutFailure(Failure(.nothingSelected)) }
            return made
        }
    }

    static func split(_ file: IntentFile, every size: Int) async throws -> [IntentFile] {
        try await withFolder { folder in
            let sources = try place([file], in: folder), count = try await pages(of: sources).count
            return try await perform(sources, [.split(groups: PageRanges.every(size, pageCount: count))], named: file.filename)
        }
    }

    /// The steps one after the other. Empty when none of them had to change
    /// anything.
    static func run(_ files: [IntentFile], _ steps: [Job.Action], password: String? = nil) async throws -> [IntentFile] {
        try await withFolder { try await perform(place(files, in: $0, password: password), steps, named: files.first?.filename) }
    }

    private static func withFolder<Value>(_ work: (URL) async throws -> Value) async throws -> Value {
        running += 1
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PageBay-shortcut-\(UUID().uuidString)")
        defer {
            running -= 1
            try? FileManager.default.removeItem(at: folder)
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            return try await work(folder)
        } catch let failure as Failure { throw ShortcutFailure(failure) }
    }

    /// Copies: what an action before made may be in memory only.
    private static func place(_ files: [IntentFile], in folder: URL, password: String? = nil) throws -> [Source] {
        guard !files.isEmpty else { throw Failure(.nothingSelected) }
        return try files.enumerated().map { index, file in
            var ending = (file.filename as NSString).pathExtension
            if ending.isEmpty { ending = file.type?.preferredFilenameExtension ?? "pdf" }
            let url = folder.appendingPathComponent("\(index).\(ending)")
            do { try file.data.write(to: url) } catch { throw Failure(.unreadable) }
            return Source(path: url.path, password: password)
        }
    }

    private static func pages(of sources: [Source]) async throws -> [PagePick] {
        var picks: [PagePick] = []
        for (index, source) in sources.enumerated() { picks += try await (1...Thumbnails.shared.open(source).pageCount).map { PagePick(source: index, page: $0) } }
        return picks
    }

    private static func perform(_ sources: [Source], _ steps: [Job.Action], named name: String?) async throws -> [IntentFile] {
        var sources = sources, files: [String] = [], folders: [URL] = []
        defer { folders.forEach { try? FileManager.default.removeItem(at: $0) } }
        for step in steps {
            let outcome = try await Engine.work.run(Job(sources: sources, action: step))
            guard let first = outcome.files.first else {
                // Nothing to read: not the document in place of its text.
                if step == .extractText { return [] }
                continue
            }
            files = outcome.files
            folders.append(URL(fileURLWithPath: first).deletingLastPathComponent())
            sources = [Source(path: first, password: sources[0].password)]
        }
        let base = name.map { ($0 as NSString).deletingPathExtension } ?? "PageBay"
        return try files.enumerated().map { index, path in
            let ending = (path as NSString).pathExtension
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { throw Failure(.toolFailed) }
            return IntentFile(data: data, filename: base + (files.count > 1 ? " (\(index + 1))" : "") + "." + ending, type: UTType(filenameExtension: ending))
        }
    }
}
