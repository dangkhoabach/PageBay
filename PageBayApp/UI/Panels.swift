import AppKit
import PageBayCore
import UniformTypeIdentifiers

/// The system's panels for opening and saving.
@MainActor
enum Panels {
    static func addFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.pdf, .image, .folder]
        panel.prompt = String(localized: "Add", bundle: AppLocale.bundle)
        guard panel.runModal() == .OK else { return }
        WindowPresenter.show()
        Navigation.shared.receive(panel.urls)
    }

    static func choosePicture() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.prompt = String(localized: "Choose", bundle: AppLocale.bundle)
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func chooseCertificate() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pkcs12]
        panel.prompt = String(localized: "Choose", bundle: AppLocale.bundle)
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Choose", bundle: AppLocale.bundle)
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Turns down a name that belongs to a file whose pages are on the table.
    private final class Guard: NSObject, NSOpenSavePanelDelegate {
        func panel(_ sender: Any, validate url: URL) throws {
            guard PageTable.shared.holds(url) else { return }
            throw NSError(domain: "PageBay", code: 1, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "“\(url.lastPathComponent)” is open in PageBay", bundle: AppLocale.bundle),
                NSLocalizedRecoverySuggestionErrorKey: String(localized: "Its pages are read from it, so it stays as it is. Choose another name.", bundle: AppLocale.bundle),
            ])
        }
    }

    static func saveFile(named name: String, beside file: URL) -> URL? {
        let panel = NSSavePanel(), keeper = Guard()
        panel.delegate = keeper
        defer { withExtendedLifetime(keeper) {} }
        panel.allowedContentTypes = [.pdf]
        panel.directoryURL = SettingsStore.shared.settings.folder.map { URL(fileURLWithPath: $0) } ?? file.deletingLastPathComponent()
        panel.nameFieldStringValue = name + ".pdf"
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Asks for a name and puts the pages of the table together.
    static func save(_ pages: [PageTable.Page]) {
        let table = PageTable.shared, (sources, action) = table.job(for: pages)
        guard let first = sources.first else { return }
        let original = URL(fileURLWithPath: first.path), base = original.deletingPathExtension().lastPathComponent, bundle = AppLocale.bundle
        let note = sources.count > 1 ? WorkQueue.Kind.join.note
            : pages.count < table.pages.count && !pages.contains { $0.blank != nil } ? PageRanges.text(pages.map(\.number))
            : String(localized: "arranged", bundle: bundle, comment: "File name: Contract (arranged).pdf")
        guard let target = saveFile(named: "\(base) (\(note))", beside: original) else { return }
        WorkQueue.shared.add([.init(kind: .join, title: target.lastPathComponent, sources: sources, steps: [action], destination: .file(target), pageCount: pages.count)])
        if pages == table.pages { table.markSaved() }
    }
}
