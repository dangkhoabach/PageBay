import SwiftUI
import UniformTypeIdentifiers

/// The sidebar and the page chosen in it.
struct ContentView: View {
    @Bindable private var navigation = Navigation.shared
    private let queue = WorkQueue.shared
    @FocusState private var sidebarIsFocused: Bool
    /// Room for the count beside the title: else the main button is the one
    /// that has to go.
    @State private var hasRoom = true

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { navigation.page }, set: { if let page = $0 { navigation.page = page } })) {
                Section { ForEach(AppPage.documents, content: row) } header: { Text("Documents").foregroundStyle(Theme.muted) }
                Section { ForEach(AppPage.changes, content: row) } header: { Text("Convert").foregroundStyle(Theme.muted) }
                Section { ForEach([AppPage.queue, .watched], content: row) } header: { Text("Work").foregroundStyle(Theme.muted) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                SidebarSettingsRow(isSelected: navigation.page == .settings) { navigation.page = .settings }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.sidebar)
            .navigationSplitViewColumnWidth(min: 196, ideal: 214, max: 260)
            .focused($sidebarIsFocused)
        } detail: {
            ZStack {
                switch navigation.page {
                case .read: ReadingView()
                case .pages: PagesView()
                case .compress: CompressView()
                case .text: ReadView()
                case .word: WordView()
                case .pictures: PicturesView()
                case .form: FormView()
                case .edit: EditView()
                case .marks: MarksView()
                case .blackOut: BlackOutView()
                case .sign: SignView()
                case .protect: ProtectView()
                case .queue: QueueView()
                case .watched: WatchedView()
                case .settings: SettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: Bool.self) { $0.size.width > 760 } action: { hasRoom = $0 }
            // The title bar is clear: without this, what scrolls under it
            // runs through the title.
            .overlay(alignment: .top) { Color.clear.frame(height: 0).background(Theme.window, ignoresSafeAreaEdges: .top) }
            .background(Theme.window)
            // Else macOS paints it in a colour of its own on a page that has
            // no scroll view of SwiftUI's.
            .toolbarBackground(.hidden, for: .windowToolbar)
            .toolbar {
                PlainToolbarItem(placement: .navigation) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(navigation.page.title).font(.system(size: 17, weight: .bold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
                        if hasRoom { PageSubtitle(page: navigation.page).font(.system(size: 12.5)).foregroundStyle(Theme.muted).monospacedDigit() }
                    }
                    .fixedSize()
                    .padding(.leading, 8)
                }
            }
        }
        .frame(minWidth: 860, minHeight: 560)
        .importsItemProviders([.pdf, .image], onImport: Scans.take)
        .background(WindowSetup())
        .onAppear { sidebarIsFocused = true }
    }

    private func row(_ page: AppPage) -> some View {
        let isSelected = page == navigation.page
        return Label {
            HStack {
                Text(page.title).fontWeight(isSelected ? .semibold : .regular).lineLimit(1)
                Spacer(minLength: 4)
                if page == .queue, !queue.open.isEmpty {
                    Text(queue.open.count, format: .number).font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(Theme.accentText)
                        .accessibilityLabel(Text("\(queue.open.count) at work"))
                }
            }
        } icon: {
            Image(systemName: page.systemImage).foregroundStyle(isSelected ? Theme.accentText : Theme.muted)
        }
        .foregroundStyle(Theme.text)
        .tag(page)
        .softSelection(isSelected)
    }
}

/// How much there is on a page, beside its title.
private struct PageSubtitle: View {
    let page: AppPage

    var body: some View {
        switch page {
        case .pages:
            let table = PageTable.shared
            if !table.pages.isEmpty { Text("\(table.pages.count) pages") + Text(verbatim: " ") + Text("from \(table.files.count) files") }
        case .pictures where !Navigation.shared.takesPicturesOut:
            if !PageTable.pictures.pages.isEmpty { Text("\(PageTable.pictures.pages.count) pictures") }
        case .read, .compress, .text, .word, .form, .edit, .marks, .blackOut, .sign, .protect, .pictures:
            if !FileShelf.shared.entries.isEmpty { Text("\(FileShelf.shared.entries.count) files") }
        case .watched:
            if !Watcher.shared.folders.isEmpty { Text("\(Watcher.shared.folders.count) folders") }
        case .queue, .settings: EmptyView()
        }
    }
}

/// Settings, pinned under the sidebar's list as in the author's other apps.
private struct SidebarSettingsRow: View {
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            Button(action: action) {
                HStack(spacing: 6) {
                    Image(systemName: "gearshape").font(.system(size: 16)).foregroundStyle(isSelected ? Theme.accentText : Theme.muted).frame(width: 22)
                    Text("Settings").lineLimit(1).fontWeight(isSelected ? .semibold : .regular)
                }
                .foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .frame(height: 32)
                .contentShape(Rectangle())
                .background(isSelected ? Theme.selection : isHovered ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .background(Theme.sidebar)
    }
}

extension View {
    /// The selection of a list row, in place of the one macOS draws: that one
    /// is as strong as the accent, and the row's colours are lost on it.
    fileprivate func softSelection(_ isSelected: Bool) -> some View {
        background(SystemSelectionRemover())
            .listRowBackground(isSelected ? RoundedRectangle(cornerRadius: 10).fill(Theme.selection).padding(.horizontal, 10) : nil)
    }
}

/// The list still selects, by mouse and by keyboard.
private struct SystemSelectionRemover: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        // Not in the list yet when it is made.
        DispatchQueue.main.async {
            var parent = view.superview
            while let current = parent, !(current is NSTableView) { parent = current.superview }
            (parent as? NSTableView)?.selectionHighlightStyle = .none
        }
    }
}
