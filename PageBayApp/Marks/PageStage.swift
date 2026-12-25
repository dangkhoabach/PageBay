import Observation
import PageBayCore
import SwiftUI

/// Which page of which file is in front on the pages that show one large.
@MainActor
@Observable
final class Stage {
    static let shared = Stage()

    private var chosen: UUID?
    private var number = 1
    @ObservationIgnored private let shelf: FileShelf

    init(shelf: FileShelf = .shared) { self.shelf = shelf }

    var entry: FileShelf.Entry? { shelf.entries.first { $0.id == chosen } ?? shelf.entries.first }
    var count: Int { entry?.inspection?.pages.count ?? 0 }
    var page: Int { max(1, min(number, count)) }

    func show(_ id: UUID) {
        guard entry?.id != id else { return }
        (chosen, number) = (id, 1)
    }

    func turn(to page: Int) { number = max(1, min(page, max(1, count))) }
}

/// The page in front, with what a page of the window draws over it, and the
/// way to the other pages and files.
struct PageStage<Canvas: PageCanvas>: View {
    /// What the canvas is to VoiceOver.
    let label: LocalizedStringKey
    let make: () -> Canvas
    let update: (Canvas) -> Void
    private let shelf = FileShelf.shared
    @Bindable private var stage = Stage.shared
    @State private var picture: Picture?
    @State private var room = CGSize.zero
    @Environment(\.displayScale) private var scale

    private struct Picture { let source: Source, page: Int, image: CGImage }
    private struct Wanted: Equatable { let source: Source?, page: Int, size: Int }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if shelf.entries.count > 1 {
                    Picker("File", selection: Binding(get: { stage.entry?.id }, set: { $0.map(stage.show) })) {
                        ForEach(shelf.entries) { Text(verbatim: $0.name).tag(Optional($0.id)) }
                    }
                    .labelsHidden().pickerStyle(.menu).frame(maxWidth: 280, alignment: .leading)
                } else if let entry = stage.entry {
                    Text(verbatim: entry.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle).help(entry.url.path)
                }
                if let entry = stage.entry {
                    Button("Take off the list", systemImage: "xmark") { shelf.remove(entry.id) }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Theme.muted).help("Take off the list")
                }
                Spacer(minLength: 0)
                if stage.count > 1 {
                    HStack(spacing: 4) {
                        Button("Page Before", systemImage: "chevron.left") { stage.turn(to: stage.page - 1) }.disabled(stage.page == 1).help("Page Before")
                        Text("Page \(stage.page) of \(stage.count)").font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).monospacedDigit().fixedSize()
                        Button("Next Page", systemImage: "chevron.right") { stage.turn(to: stage.page + 1) }.disabled(stage.page == stage.count).help("Next Page")
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
            .frame(height: 30)
            .padding(.init(top: 4, leading: 22, bottom: 4, trailing: 18))
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var content: some View {
        switch stage.entry?.state {
        case .ready:
            // The page before stays until the next is drawn, but not one of
            // another file: a box would be drawn on the wrong page.
            CanvasHost(make: make) { canvas in
                let shown = picture.flatMap { $0.source == stage.entry?.source && $0.page == stage.page ? $0 : nil }
                canvas.image = shown?.image
                if let image = shown?.image { canvas.shape = Double(image.width) / Double(image.height) }
                update(canvas)
            }
            .accessibilityLabel(Text(label))
            .overlay { if picture == nil { ProgressView().controlSize(.small) } }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { room = $0 }
            .task(id: wanted) {
                guard let source = wanted.source, wanted.size > 0 else { return }
                // A new size every few points would draw the page again and
                // again while the window is being resized.
                if picture?.source == source, picture?.page == wanted.page { try? await Task.sleep(for: .milliseconds(150)) }
                guard !Task.isCancelled, let image = await Thumbnails.shared.picture(of: source, page: wanted.page, size: wanted.size), !Task.isCancelled else { return }
                picture = Picture(source: source, page: wanted.page, image: image)
            }
        case .locked(let isWrong):
            if let entry = stage.entry {
                VStack(spacing: 12) {
                    Text("Locked with a password").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                    PasswordRow(isWrong: isWrong) { shelf.unlock(entry.id, with: $0) }
                }
            }
        case .failed(let failure):
            Label { Text(failure.code.message) } icon: { Image(systemName: "exclamationmark.octagon") }
                .font(.system(size: 13)).foregroundStyle(Theme.danger).frame(maxWidth: 380).padding(22)
        case .reading, nil: ProgressView().controlSize(.small)
        }
    }

    private var wanted: Wanted {
        let longer = max(room.width, room.height) * scale
        return Wanted(source: stage.entry?.inspection == nil ? nil : stage.entry?.source, page: stage.page, size: min(3200, Int((longer / 400).rounded(.up)) * 400))
    }
}

private struct CanvasHost<Canvas: PageCanvas>: NSViewRepresentable {
    let make: () -> Canvas
    let update: (Canvas) -> Void

    func makeNSView(context: Context) -> Canvas { make() }
    func updateNSView(_ canvas: Canvas, context: Context) { update(canvas) }
}

/// The column beside a page shown large.
struct SideColumn<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView { VStack(alignment: .leading, spacing: 12) { content }.padding(16) }
            .frame(width: 292)
            .background(Theme.sidebar)
            .overlay(alignment: .leading) { Theme.line.frame(width: 1) }
    }
}

/// A page's undo and redo, for the menu.
@MainActor
protocol Steps {
    var canUndo: Bool { get }
    var canRedo: Bool { get }
    func undo()
    func redo()
}

extension PageTable: Steps {}
