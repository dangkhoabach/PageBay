import Foundation
import Sparkle

/// Sparkle, which reads `SUFeedURL` and `SUPublicEDKey` from Info.plist.
///
/// Whether it checks on its own is the user's answer: Info.plist does not say,
/// so Sparkle asks on the second launch and keeps the reply, which Settings
/// shows and changes.
@MainActor
enum AppUpdater {
    /// A build without a key has nothing to check updates against.
    static let isAvailable = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") != nil && !SettingsStore.isTestHost

    private static let controller = SPUStandardUpdaterController(startingUpdater: isAvailable, updaterDelegate: nil, userDriverDelegate: nil)

    static func start() {
        #if DEBUG
        // Its question would lie over what the rehearsal shows.
        if Rehearsal.value("settings") != nil { return }
        #endif
        if isAvailable { _ = controller }
    }

    static var checksByItself: Bool {
        get { isAvailable && controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    static func checkForUpdates() { controller.checkForUpdates(nil) }
}
