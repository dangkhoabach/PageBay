import PageBayCore
import SwiftUI
import UniformTypeIdentifiers

/// Papers and photos taken with an iPhone or iPad nearby. They are kept as
/// files of their own, where results go, so that nothing is lost when the
/// table is cleared.
@MainActor
enum Scans {
    static func take(_ providers: [NSItemProvider]) -> Bool {
        let folder = SettingsStore.shared.settings.folder.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? .downloadsDirectory
        let name = String(localized: "Scan", bundle: AppLocale.bundle, comment: "File name: Scan.pdf")
        Task {
            var files: [URL] = []
            for provider in providers { if let file = await keep(provider, as: name, in: folder) { files.append(file) } }
            guard !files.isEmpty else { return }
            Navigation.shared.page = .pages
            await PageTable.shared.add(files)
        }
        return true
    }

    static func keep(_ provider: NSItemProvider, as name: String, in folder: URL) async -> URL? {
        guard let type = [UTType.pdf, .image].first(where: { provider.hasItemConformingToTypeIdentifier($0.identifier) }) else { return nil }
        return await withCheckedContinuation { answer in
            // The file is gone as soon as this has returned.
            _ = provider.loadFileRepresentation(for: type) { file, _, _ in
                guard let file else { return answer.resume(returning: nil) }
                let target = Delivery.freeName(for: name, note: nil, ending: file.pathExtension, in: folder)
                answer.resume(returning: (try? FileManager.default.copyItem(at: file, to: target)) == nil ? nil : target)
            }
        }
    }
}
