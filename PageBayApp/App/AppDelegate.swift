import AppKit
import PageBayCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let finder = FinderServices()

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.appearance = SettingsStore.shared.settings.appearance.look
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Engine.clearFolders()
        // As the tests' host it leaves the user's Mac alone.
        guard !SettingsStore.isTestHost else { return }
        NSApp.servicesProvider = finder
        AppUpdater.start()
        WorkQueue.shared.onReplaced = { FileShelf.shared.reread($0) }
        WorkQueue.shared.onEmpty = { finished in
            // The Dock icon jumps once when the user is elsewhere.
            if !NSApp.isActive, finished.contains(where: { !$0.isByItself }) { NSApp.requestUserAttention(.informationalRequest) }
        }
        Watcher.shared.start()
        if Watcher.shared.isOn, LoginItemManager.wasOpenedAtLogin() { NSApp.hide(nil) }
        #if DEBUG
        Rehearsal.start()
        #endif
    }

    /// From "Open With", or dropped on the icon in the Dock.
    func application(_ application: NSApplication, open urls: [URL]) {
        WindowPresenter.show()
        Navigation.shared.receive(urls.filter(\.isFileURL))
    }

    /// A tool that is opened when needed does not stay behind its window,
    /// unless it was asked to watch a folder or is working for a shortcut.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !Watcher.shared.isOn && !ShortcutWork.isRunning }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        WindowPresenter.show()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let isWorking = !WorkQueue.shared.open.isEmpty, bundle = AppLocale.bundle
        let hasOrder = PageTable.shared.hasUnsavedOrder || PageTable.pictures.hasUnsavedOrder, hasWords = FormFilling.shared.isUnsaved || FormMaking.shared.isUnsaved || TextEditing.shared.isUnsaved || Reading.shared.isUnsaved
        guard isWorking || hasOrder || hasWords else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = isWorking ? String(localized: "PageBay is still working", bundle: bundle)
            : hasWords ? String(localized: "What you wrote is not saved", bundle: bundle) : String(localized: "The new order of the pages is not saved", bundle: bundle)
        alert.informativeText = isWorking ? String(localized: "Quitting stops the work. The originals stay as they are, and files already finished are kept.", bundle: bundle)
            : hasWords ? String(localized: "Quitting forgets it. The originals stay as they are.", bundle: bundle) : String(localized: "Quitting forgets the order. The originals stay as they are.", bundle: bundle)
        alert.addButton(withTitle: isWorking ? String(localized: "Keep Working", bundle: bundle) : String(localized: "Cancel", bundle: bundle))
        alert.addButton(withTitle: String(localized: "Quit", bundle: bundle))
        if alert.runModal() == .alertSecondButtonReturn { return .terminateNow }
        // Closing the window is what asked to quit: it comes back.
        WindowPresenter.show()
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        Engine.stopAll()
    }
}

extension PageBayCore.Settings.Appearance {
    var look: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}
