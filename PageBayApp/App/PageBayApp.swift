import SwiftUI

struct PageBayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @AppStorage("tileWidth") private var tileWidth = PageGrid.defaultWidth
    private let navigation = Navigation.shared, table = PageTable.shared, pictures = PageTable.pictures

    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        let _ = WindowPresenter.openWindow = openWindow
        Window(Text(verbatim: "PageBay"), id: WindowPresenter.mainWindowID) {
            ContentView()
                .environment(\.locale, AppLocale.selected.locale)
        }
        .defaultSize(width: 1180, height: 760)
        .windowResizability(.contentMinSize)
        // The page's own title is there; setting it on the window is undone
        // by SwiftUI whenever the toolbar changes.
        .windowToolbarStyle(.unified(showsTitle: false))
        // The menu is outside the window's `\.locale`: its titles come from
        // the table of the app's own language.
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(title("About PageBay")) { AboutWindow.show() }
            }
            if AppUpdater.isAvailable {
                CommandGroup(after: .appInfo) {
                    Button(title("Check for Updates…")) { AppUpdater.checkForUpdates() }
                }
            }
            // A page of the window, not a separate scene. A turn later:
            // changing the page while the menu is still open left the sidebar
            // without its clicks in a sibling app.
            CommandGroup(replacing: .appSettings) {
                Button(title("Settings…")) {
                    DispatchQueue.main.async {
                        WindowPresenter.show()
                        navigation.page = .settings
                    }
                }
                .keyboardShortcut(",")
            }
            CommandGroup(replacing: .newItem) {
                Button(title("Add Files…")) { Panels.addFiles() }.keyboardShortcut("o")
            }
            CommandGroup(replacing: .saveItem) {
                Button(title("Save as One PDF…")) { Panels.save(table.pages) }
                    .keyboardShortcut("s")
                    .disabled(navigation.page != .pages || table.pages.isEmpty)
                Button(title("Split…")) { navigation.isSplitting = true }.disabled(navigation.page != .pages || table.pages.count < 2)
            }
            CommandGroup(replacing: .undoRedo) {
                Button(title("Undo")) { undo(true) }.keyboardShortcut("z").disabled(!(steps?.canUndo ?? true))
                Button(title("Redo")) { undo(false) }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!(steps?.canRedo ?? true))
            }
            CommandMenu(title("Page")) {
                Button(title("Turn Right")) { turn(90) }.keyboardShortcut("r").disabled(hasNoChoice)
                Button(title("Turn Left")) { turn(-90) }.keyboardShortcut("l").disabled(hasNoChoice)
                Divider()
                Button(title("Move Towards the Start")) { nudge(false) }.keyboardShortcut(.leftArrow, modifiers: [.command, .option]).disabled(hasNoChoice)
                Button(title("Move Towards the End")) { nudge(true) }.keyboardShortcut(.rightArrow, modifiers: [.command, .option]).disabled(hasNoChoice)
                Divider()
                Button(title("Take Out")) { if let arranged { arranged.remove(arranged.selection) } }.disabled(hasNoChoice)
            }
            CommandGroup(before: .toolbar) {
                Button(title("Larger Pages")) { if arranged != nil { tileWidth = min(tileWidth * 1.25, PageGrid.widths.upperBound) } else { Stage.shared.zoom *= 1.25 } }
                    .keyboardShortcut("+").disabled(arranged == nil && !showsOnePage)
                Button(title("Smaller Pages")) { if arranged != nil { tileWidth = max(tileWidth / 1.25, PageGrid.widths.lowerBound) } else { Stage.shared.zoom /= 1.25 } }
                    .keyboardShortcut("-").disabled(arranged == nil && !showsOnePage)
                Divider()
            }
        }
    }

    /// The table of the page in front, if it has one.
    private var arranged: PageTable? {
        switch navigation.page {
        case .pages: table
        case .pictures where !navigation.takesPicturesOut: pictures
        default: nil
        }
    }

    private var showsOnePage: Bool { [.marks, .blackOut, .form, .edit].contains(navigation.page) }

    private var steps: (any Steps)? {
        switch navigation.page {
        case .blackOut: BlackOut.shared
        case .form: FormFilling.shared
        case .edit: TextEditing.shared
        default: arranged
        }
    }

    private var hasNoChoice: Bool { arranged?.selection.isEmpty ?? true }

    private func turn(_ angle: Int) { arranged.map { $0.turn($0.selection, by: angle) } }
    private func nudge(_ forward: Bool) { arranged.map { $0.nudge($0.selection, forward: forward) } }

    private func undo(_ isBack: Bool) {
        // A field being typed in has its own steps.
        if let field = NSApp.keyWindow?.firstResponder as? NSText, !PageCanvas.isWriting(field) || (isBack ? field.undoManager?.canUndo : field.undoManager?.canRedo) == true {
            isBack ? field.undoManager?.undo() : field.undoManager?.redo()
        } else {
            isBack ? steps?.undo() : steps?.redo()
        }
    }

    private func title(_ key: String.LocalizationValue) -> String { String(localized: key, bundle: AppLocale.bundle) }
}
