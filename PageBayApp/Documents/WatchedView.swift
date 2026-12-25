import PageBayCore
import SwiftUI

/// Folders whose new PDFs are worked on by themselves.
struct WatchedView: View {
    @Bindable private var store = SettingsStore.shared
    @State private var opensAtLogin = false
    @State private var isKnown = false
    private let watcher = Watcher.shared

    var body: some View {
        Group {
            if watcher.folders.isEmpty {
                EmptyPage(title: "Let a folder do the work", words: "A PDF that is saved into a watched folder, by a scanner for example, is made searchable or smaller by itself. The original stays as it is.",
                          button: "Choose a Folder…", action: add)
                    .takesFiles(receive)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach($store.settings.watched) { folder in card(folder) }
                        if isKnown { Notice(text: "This folder is watched already.") }
                        login
                        Text("New files are put in a folder named PageBay inside the watched one, under the names they had. What was there before you switched it on is left alone, and so are the folders inside it. A file that needs no change gets no copy.")
                            .font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText)
                    }
                    .padding(.init(top: 8, leading: 22, bottom: 22, trailing: 22))
                }
                .takesFiles(receive)
            }
        }
        .onAppear { opensAtLogin = LoginItemManager.shared.isEnabled }
        .toolbar {
            ToolbarGap()
            ToolbarItem(placement: .primaryAction) {
                Button(action: add) { Label("Choose a Folder…", systemImage: "plus") }.help("Choose a Folder…")
            }
        }
    }

    private func add() {
        DispatchQueue.main.async { if let url = Panels.chooseFolder() { isKnown = !watcher.add(url) } }
    }

    private func receive(_ urls: [URL]) {
        let folders = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        // Files are not what this page is about.
        if folders.isEmpty { return Navigation.shared.receive(urls) }
        isKnown = folders.map(watcher.add).contains(false)
    }

    private func card(_ folder: Binding<WatchedFolder>) -> some View {
        let value = folder.wrappedValue, name = FileManager.default.displayName(atPath: value.path)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "folder").font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.accentText).frame(width: 38, height: 38)
                    .background(Theme.accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 11)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: name).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(verbatim: (value.path as NSString).abbreviatingWithTildeInPath).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if watcher.missing.contains(value.id) { Badge(text: "Not there", systemImage: "exclamationmark.triangle", color: Theme.warning) }
                Button("Show in Finder", systemImage: "arrow.up.forward.square") { NSWorkspace.shared.open(URL(fileURLWithPath: value.path)) }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Theme.accentText).help("Show in Finder")
                Button("Stop watching", systemImage: "xmark") { watcher.remove(value.id) }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Theme.muted).help("Stop watching")
                Toggle(isOn: Binding(get: { value.isOn }, set: { watcher.turn(value.id, on: $0) })) { Text(verbatim: name) }
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 20) { choices(folder) }
                VStack(alignment: .leading, spacing: 8) { choices(folder) }
            }
            .disabled(!value.isOn)
            if !value.reads, value.level == nil, !value.archives {
                Text("Nothing is chosen, so nothing happens to new files.").font(.system(size: 12.5)).foregroundStyle(Theme.warning)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .card()
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func choices(_ folder: Binding<WatchedFolder>) -> some View {
        Toggle("Make searchable", isOn: folder.reads).toggleStyle(.checkbox).fixedSize()
        Picker("Make smaller", selection: folder.level) {
            Text("No").tag(CompressionLevel?.none)
            ForEach(CompressionLevel.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
        }
        .pickerStyle(.menu).fixedSize()
        Toggle("Convert to PDF/A", isOn: folder.archives).toggleStyle(.checkbox).fixedSize()
    }

    private var login: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Open PageBay at login").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text)
                Text("Folders are watched while PageBay is open. With a folder on, closing the window leaves it running, with its icon in the Dock; Quit ends it.")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityHidden(true)
            Spacer(minLength: 0)
            Toggle("Open PageBay at login", isOn: Binding(get: { opensAtLogin }, set: {
                if $0 { _ = try? LoginItemManager.shared.enable() } else { try? LoginItemManager.shared.disable() }
                opensAtLogin = LoginItemManager.shared.isEnabled
            }))
            .labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        .padding(.horizontal, 16).padding(.vertical, 13).card()
    }
}
