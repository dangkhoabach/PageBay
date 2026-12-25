import Foundation
import Observation
import PageBayCore

/// The settings file, read once and written whenever something changes.
@MainActor
@Observable
final class SettingsStore {
    static let shared = SettingsStore(file: place)

    private static var place: URL {
        if isTestHost { return FileManager.default.temporaryDirectory.appendingPathComponent("PageBayTests-\(ProcessInfo.processInfo.processIdentifier)/settings.json") }
        #if DEBUG
        if let file = Rehearsal.value("settings") { return URL(fileURLWithPath: file) }
        #endif
        return URL.applicationSupportDirectory.appendingPathComponent("com.dangkhoabach.pagebay/settings.json")
    }

    /// Tests run inside the app and must not touch the user's settings.
    nonisolated static var isTestHost: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil }

    @ObservationIgnored private let file: URL
    var folder: URL { file.deletingLastPathComponent() }
    var settings: Settings {
        didSet { if settings != oldValue { try? settings.save(to: file) } }
    }

    init(file: URL) {
        self.file = file
        settings = Settings.load(from: file)
    }
}
