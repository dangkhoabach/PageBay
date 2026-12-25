import PageBayCore
import SwiftUI

/// Every change applies at once.
struct SettingsView: View {
    @Bindable private var store = SettingsStore.shared
    @State private var checksForUpdates = AppUpdater.checksByItself
    @State private var isAskingToReplace = false
    @State private var isShowingLicenses = false

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $store.settings.appearance) {
                    Text("System").tag(PageBayCore.Settings.Appearance.system)
                    Text("Light", comment: "The light look").tag(PageBayCore.Settings.Appearance.light)
                    Text("Dark").tag(PageBayCore.Settings.Appearance.dark)
                }
                .pickerStyle(.segmented)
                Picker("Language", selection: Binding(get: { AppLocale.selected }, set: { store.settings.language = $0.rawValue })) {
                    Text(verbatim: "VI").tag(AppLocale.vi)
                    Text(verbatim: "EN").tag(AppLocale.en)
                }
                .pickerStyle(.segmented)
            }

            Section("Results") {
                Picker("Put new files", selection: Binding(get: { store.settings.folder != nil }, set: { chooseFolder($0) })) {
                    Text("Next to the original").tag(false)
                    Text(store.settings.folder.map { "In “\(FileManager.default.displayName(atPath: $0))”" } ?? "In a folder…").tag(true)
                }
                if let folder = store.settings.folder {
                    HStack {
                        Text(verbatim: (folder as NSString).abbreviatingWithTildeInPath).note().lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Another Folder…") { chooseFolder(true) }
                    }
                }
                Toggle("Replace the original", isOn: Binding(get: { store.settings.replacesOriginals }, set: { isOn in
                    if isOn { isAskingToReplace = true } else { store.settings.replacesOriginals = false }
                }))
                Text("For compressing, reading, unlocking and cleaning. The original goes to the Trash once the new file is complete. A signed or marked-up original is worth keeping.").note()
            }

            Section("Reading text") {
                LabeledContent("Languages") { LanguageMenu() }
                Toggle("Correct Vietnamese tone marks", isOn: $store.settings.fixTones)
                Text("macOS often mistakes one tone mark for another. PageBay compares doubtful words with a list of word pairs and changes only the tone.").note()
            }

            if AppUpdater.isAvailable {
                Section("Updates") {
                    Toggle("Check for updates automatically", isOn: Binding(get: { checksForUpdates }, set: {
                        checksForUpdates = $0
                        AppUpdater.checksByItself = $0
                    }))
                    HStack {
                        Text("Asks updates.dangkhoabach.vn once a day. Nothing about you or your files is sent.").note()
                        Spacer()
                        Button("Check Now") { AppUpdater.checkForUpdates() }
                    }
                }
            }

            Section("Third-Party Software") {
                LabeledContent("qpdf", value: "Apache 2.0")
                LabeledContent("libjpeg-turbo", value: "IJG, BSD")
                LabeledContent("Sparkle", value: "MIT")
                HStack {
                    Spacer()
                    Button("Show Licenses…") { isShowingLicenses = true }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .onAppear { checksForUpdates = AppUpdater.checksByItself }
        .onChange(of: store.settings.appearance) { NSApp.appearance = store.settings.appearance.look }
        .confirmationDialog("Replace originals from now on?", isPresented: $isAskingToReplace) {
            Button("Replace the Originals") { store.settings.replacesOriginals = true }
        } message: {
            Text("Each original goes to the Trash once its new version is in place. You can bring it back from there until the Trash is emptied.")
        }
        .sheet(isPresented: $isShowingLicenses) { Licenses().environment(\.locale, AppLocale.selected.locale) }
    }

    private func chooseFolder(_ isWanted: Bool) {
        // A turn later: the menu is still closing.
        DispatchQueue.main.async {
            if !isWanted { store.settings.folder = nil } else if let url = Panels.chooseFolder() { store.settings.folder = url.path }
        }
    }
}

/// The notices the parts of PageBay ask for, as written, in English.
private struct Licenses: View {
    @Environment(\.dismiss) private var dismiss
    private static let text = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                Text(verbatim: Self.text).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 620, height: 480)
    }
}

extension Text {
    fileprivate func note() -> some View { font(.caption).foregroundStyle(Theme.muted) }
}
