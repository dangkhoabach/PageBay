import Observation
import PageBayCore
import SwiftUI

/// Which page of which file is in front on the pages that show one large.
@MainActor
@Observable
final class Stage {
    static let shared = Stage()

    static let zooms = 1.0...4.0
    /// 1: the whole page is in sight.
    var zoom = 1.0 { didSet { if !Self.zooms.contains(zoom) { zoom = min(max(zoom, Self.zooms.lowerBound), Self.zooms.upperBound) } } }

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

    func show(_ id: UUID, page: Int) { (chosen, number) = (id, page) }

    func turn(to page: Int) { number = max(1, min(page, max(1, count))) }
}

/// The page in front, with what a page of the window draws over it, and the
/// way to the other pages and files.
struct PageStage<Canvas: PageCanvas>: View {
    /// What the canvas is to VoiceOver.
    let label: LocalizedStringKey
    /// A file of one page to show in place of the one in front.
    var instead: Source?
    /// Without its notes and boxes: the canvas draws them itself.
    var isBare = false
    let make: () -> Canvas
    let update: (Canvas) -> Void
    private let shelf = FileShelf.shared
    @Bindable private var stage = Stage.shared
    @State private var picture: Picture?
    @State private var drawn: Source?
    @State private var room = CGSize.zero
    @Environment(\.displayScale) private var scale

    private struct Picture { let file: UUID, page: Int, image: CGImage }
    private struct Wanted: Equatable { let file: UUID?, page: Int, source: Source?, number: Int, size: Int }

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
                if stage.entry?.inspection != nil {
                    HStack(spacing: 4) {
                        Button("Smaller", systemImage: "minus.magnifyingglass") { stage.zoom /= 1.25 }.disabled(stage.zoom <= Stage.zooms.lowerBound).help("Smaller")
                        Button("Larger", systemImage: "plus.magnifyingglass") { stage.zoom *= 1.25 }.disabled(stage.zoom >= Stage.zooms.upperBound).help("Larger")
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                }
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
            CanvasHost(zoom: $stage.zoom, make: make) { canvas in
                let shown = picture.flatMap { $0.file == stage.entry?.id && $0.page == stage.page ? $0 : nil }
                canvas.image = shown?.image
                if let image = shown?.image { canvas.shape = Double(image.width) / Double(image.height) }
                update(canvas)
            }
            .accessibilityLabel(Text(label))
            .overlay { if picture == nil { ProgressView().controlSize(.small) } }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { room = $0 }
            .task(id: wanted) {
                guard let file = wanted.file, let source = wanted.source, wanted.size > 0 else { return }
                // A new size every few points would draw the page again and
                // again while the window is being resized.
                if picture?.file == file, picture?.page == wanted.page, drawn == source { try? await Task.sleep(for: .milliseconds(150)) }
                guard !Task.isCancelled, let image = await Thumbnails.shared.picture(of: source, page: wanted.number, size: wanted.size, isBare: isBare), !Task.isCancelled else { return }
                (picture, drawn) = (Picture(file: file, page: wanted.page, image: image), source)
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
        let longer = max(room.width, room.height) * scale * stage.zoom
        return Wanted(file: stage.entry?.id, page: stage.page, source: stage.entry?.inspection == nil ? nil : instead ?? stage.entry?.source, number: instead == nil ? stage.page : 1,
                      size: min(4000, Int((longer / 400).rounded(.up)) * 400))
    }
}

private struct CanvasHost<Canvas: PageCanvas>: NSViewRepresentable {
    @Binding var zoom: Double
    let make: () -> Canvas
    let update: (Canvas) -> Void

    func makeNSView(context: Context) -> CanvasScroll { CanvasScroll(make()) }

    func updateNSView(_ scroll: CanvasScroll, context: Context) {
        scroll.onPinch = { zoom = $0 }
        scroll.zoom = zoom
        if let canvas = scroll.documentView as? Canvas { update(canvas) }
    }
}

/// Room for a page that is larger than the window.
final class CanvasScroll: NSScrollView {
    var onPinch: (Double) -> Void = { _ in }
    var zoom = 1.0 {
        didSet {
            guard zoom != oldValue, let page = documentView else { return }
            // What is in the middle stays there.
            let middle = CGPoint(x: documentVisibleRect.midX / max(1, page.frame.width), y: documentVisibleRect.midY / max(1, page.frame.height))
            fit()
            let size = contentView.bounds.size
            contentView.scroll(to: contentView.constrainBoundsRect(NSRect(x: middle.x * page.frame.width - size.width / 2, y: middle.y * page.frame.height - size.height / 2, width: size.width, height: size.height)).origin)
            reflectScrolledClipView(contentView)
        }
    }

    init(_ page: PageCanvas) {
        super.init(frame: .zero)
        drawsBackground = false
        (hasVerticalScroller, hasHorizontalScroller, autohidesScrollers) = (true, true, true)
        scrollerStyle = .overlay
        documentView = page
    }

    required init?(coder: NSCoder) { nil }

    override func tile() {
        super.tile()
        fit()
    }

    private func fit() {
        let size = CGSize(width: (contentView.frame.width * zoom).rounded(.down), height: (contentView.frame.height * zoom).rounded(.down))
        if let page = documentView, page.frame.size != size { page.setFrameSize(size) }
    }

    override func magnify(with event: NSEvent) { onPinch(zoom * (1 + event.magnification)) }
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
