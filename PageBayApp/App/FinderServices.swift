import AppKit
import PageBayCore

/// The entries under Services in Finder's shortcut menu. They only take
/// files, and results land where Settings says, as from the window.
@MainActor
final class FinderServices: NSObject {
    /// Two or more files are laid out on the table: their order matters.
    @objc func joinFiles(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = Self.files(on: pasteboard)
        WindowPresenter.show()
        Navigation.shared.page = .pages
        Task { await PageTable.shared.add(urls) }
    }

    @objc func compressFiles(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        queue(pasteboard, .compress, .compress(SettingsStore.shared.settings.level))
    }

    @objc func readFiles(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        queue(pasteboard, .read, SettingsStore.shared.settings.reading)
    }

    private func queue(_ pasteboard: NSPasteboard, _ kind: WorkQueue.Kind, _ step: Job.Action) {
        let files = Self.files(on: pasteboard).flatMap(FileShelf.documents)
        WindowPresenter.show()
        Navigation.shared.page = .queue
        WorkQueue.shared.add(files.map { .init(kind: kind, title: $0.lastPathComponent, sources: [Source(path: $0.path)], steps: [step]) })
    }

    static func files(on pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
}

extension PageBayCore.Settings {
    var reading: Job.Action { .recognise(languages: readingLanguages, fixTones: fixTones) }
    func export(_ format: ExportFormat) -> Job.Action {
        switch format {
        case .word: .word(languages: readingLanguages, fixTones: fixTones)
        case .excel: .excel(languages: readingLanguages, fixTones: fixTones)
        case .web: .web(languages: readingLanguages, fixTones: fixTones)
        case .markdown: .markdown(languages: readingLanguages, fixTones: fixTones)
        }
    }
}
