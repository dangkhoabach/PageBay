import AppKit
import PageBayCore
import SwiftUI

/// The pages of a table side by side. AppKit's own grid: it draws only what
/// is on screen, scrolls along while pages are dragged, and chooses with the
/// mouse and the keyboard as people know it.
struct PageGrid: NSViewRepresentable {
    static let widths: ClosedRange<Double> = 64...320, defaultWidth = 96.0

    let table: PageTable
    /// Of a page's paper, in points.
    let width: Double
    /// The file's name under each page, where every page is a file.
    var showsNames = false
    let menu: () -> NSMenu
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeCoordinator() -> Coordinator { Coordinator(table: table) }

    func makeNSView(context: Context) -> NSScrollView {
        let grid = Grid(), layout = NSCollectionViewFlowLayout(), scroll = NSScrollView()
        layout.minimumInteritemSpacing = 4
        layout.minimumLineSpacing = 6
        layout.sectionInset = NSEdgeInsets(top: 4, left: 14, bottom: 16, right: 14)
        grid.collectionViewLayout = layout
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.allowsEmptySelection = true
        grid.backgroundColors = [.clear]
        grid.registerForDraggedTypes([.page, .fileURL])
        grid.setDraggingSourceOperationMask(.move, forLocal: true)
        grid.setDraggingSourceOperationMask([], forLocal: false)
        context.coordinator.attach(grid)
        scroll.documentView = grid
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(pages: table.pages, files: table.files, selection: table.selection, width: width, showsNames: showsNames,
                                   animated: !reduceMotion)
        (scroll.documentView as? Grid)?.pageMenu = menu
    }

    // MARK: - Keeping the grid like the table

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDelegate {
        private let table: PageTable
        private weak var grid: Grid?
        private var source: NSCollectionViewDiffableDataSource<Int, UUID>?
        private var pages: [UUID: (page: PageTable.Page, place: Int)] = [:]
        private var files: [UUID: (file: PageTable.File, color: NSColor)] = [:]
        private var width = 0.0
        private var showsNames = false
        private var isUpdating = false

        init(table: PageTable) { self.table = table }

        fileprivate func attach(_ grid: Grid) {
            self.grid = grid
            grid.table = table
            grid.delegate = self
            grid.register(PageCell.self, forItemWithIdentifier: PageCell.identifier)
            grid.register(DropLine.self, forSupplementaryViewOfKind: NSCollectionView.elementKindInterItemGapIndicator, withIdentifier: DropLine.identifier)
            source = NSCollectionViewDiffableDataSource(collectionView: grid) { [weak self] grid, path, id in
                let cell = grid.makeItem(withIdentifier: PageCell.identifier, for: path)
                if let cell = cell as? PageCell { self?.fill(cell, id) }
                return cell
            }
            source?.supplementaryViewProvider = { grid, kind, path in
                grid.makeSupplementaryView(ofKind: kind, withIdentifier: DropLine.identifier, for: path) as? DropLine
            }
        }

        func update(pages: [PageTable.Page], files: [PageTable.File], selection: Set<UUID>, width: Double, showsNames: Bool, animated: Bool) {
            guard let grid, let source else { return }
            isUpdating = true
            defer { isUpdating = false }
            self.pages = Dictionary(uniqueKeysWithValues: pages.enumerated().map { ($1.id, ($1, $0)) })
            self.files = Dictionary(uniqueKeysWithValues: files.enumerated().map { ($1.id, ($1, Theme.files[$0 % Theme.files.count])) })
            self.showsNames = showsNames
            if self.width != width, let layout = grid.collectionViewLayout as? NSCollectionViewFlowLayout {
                self.width = width
                layout.itemSize = PageCell.size(width, showsNames: showsNames)
            }
            let ids = pages.map(\.id)
            if source.snapshot().itemIdentifiers != ids {
                var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
                snapshot.appendSections([0])
                snapshot.appendItems(ids)
                source.apply(snapshot, animatingDifferences: animated && grid.window != nil && ids.count < 400)
            }
            for case let cell as PageCell in grid.visibleItems() {
                if let id = cell.pageID { fill(cell, id) }
            }
            let paths = Set(selection.compactMap { self.pages[$0].map { IndexPath(item: $0.place, section: 0) } })
            if grid.selectionIndexPaths != paths { grid.selectionIndexPaths = paths }
        }

        private func fill(_ cell: PageCell, _ id: UUID) {
            guard let (page, place) = pages[id] else { return }
            if page.blank != nil { return cell.show(page, of: nil, at: place, color: .clear, width: width, showsName: showsNames) }
            guard let (file, color) = files[page.file] else { return }
            cell.show(page, of: file, at: place, color: color, width: width, showsName: showsNames)
        }

        private func id(at path: IndexPath) -> UUID? { source?.itemIdentifier(for: path) }

        // MARK: Choosing

        func collectionView(_ grid: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) { tell() }
        func collectionView(_ grid: NSCollectionView, didDeselectItemsAt paths: Set<IndexPath>) { tell() }

        private func tell() {
            guard !isUpdating, let grid else { return }
            table.select(Set(grid.selectionIndexPaths.compactMap(id)))
        }

        // MARK: Dragging

        func collectionView(_ grid: NSCollectionView, canDragItemsAt paths: Set<IndexPath>, with event: NSEvent) -> Bool { true }

        func collectionView(_ grid: NSCollectionView, pasteboardWriterForItemAt path: IndexPath) -> NSPasteboardWriting? {
            guard let id = id(at: path) else { return nil }
            let item = NSPasteboardItem()
            item.setString(id.uuidString, forType: .page)
            return item
        }

        func collectionView(_ grid: NSCollectionView, validateDrop info: any NSDraggingInfo, proposedIndexPath path: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                            dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
            // Always between two pages, never onto one.
            if dropOperation.pointee == .on {
                let place = path.pointee as IndexPath
                let isRightHalf = grid.layoutAttributesForItem(at: place).map { grid.convert(info.draggingLocation, from: nil).x > $0.frame.midX } ?? false
                path.pointee = NSIndexPath(forItem: place.item + (isRightHalf ? 1 : 0), inSection: 0)
                dropOperation.pointee = .before
            }
            return info.draggingSource as? NSCollectionView === grid ? .move : .copy
        }

        func collectionView(_ grid: NSCollectionView, acceptDrop info: any NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
            accept(info.draggingPasteboard, at: indexPath.item)
        }

        func accept(_ pasteboard: NSPasteboard, at place: Int) -> Bool {
            let target = table.pages.indices.contains(place) ? table.pages[place].id : nil
            let moved = Set((pasteboard.pasteboardItems ?? []).compactMap { $0.string(forType: .page).flatMap(UUID.init) }).intersection(table.pages.map(\.id))
            if !moved.isEmpty {
                table.move(moved, before: target)
                return true
            }
            let files = FinderServices.files(on: pasteboard)
            guard !files.isEmpty else { return false }
            Task { [table] in await table.add(files, before: target) }
            return true
        }
    }

    // MARK: - Keys and menu

    final class Grid: NSCollectionView {
        fileprivate weak var table: PageTable?
        fileprivate var pageMenu: (() -> NSMenu)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // So that the keys work without a click first.
            DispatchQueue.main.async { [weak self] in
                guard let self, let window, !(window.firstResponder is NSText) else { return }
                window.makeFirstResponder(self)
            }
        }

        override func keyDown(with event: NSEvent) {
            guard let table, !table.selection.isEmpty else { return super.keyDown(with: event) }
            switch event.specialKey {
            case .delete, .deleteForward, .backspace: table.remove(table.selection)
            default: super.keyDown(with: event)
            }
        }

        override func cancelOperation(_ sender: Any?) { table?.select([]) }

        override func menu(for event: NSEvent) -> NSMenu? {
            guard let table, let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)), table.pages.indices.contains(path.item) else { return nil }
            let id = table.pages[path.item].id
            if !table.selection.contains(id) { table.select([id]) }
            return pageMenu?()
        }
    }
}

extension NSPasteboard.PasteboardType {
    static let page = NSPasteboard.PasteboardType("com.dangkhoabach.pagebay.page")
}

/// Where dragged pages will go.
private final class DropLine: NSView, NSCollectionViewElement {
    static let identifier = NSUserInterfaceItemIdentifier("line")

    override func draw(_ rect: NSRect) {
        NSColor(Theme.accentText).setFill()
        NSBezierPath(roundedRect: NSRect(x: bounds.midX - 1.5, y: 8, width: 3, height: max(0, bounds.height - 16)), xRadius: 1.5, yRadius: 1.5).fill()
    }
}

/// One page: its paper, its number and the colour of the file it is from.
final class PageCell: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("page")
    private static let side = 12.0

    /// Paper as tall as A4 for the width, so that a turned page fits too.
    static func size(_ width: Double, showsNames: Bool) -> NSSize {
        NSSize(width: width + 2 * side, height: (width * 1.414).rounded() + side + (showsNames ? 44 : 32))
    }

    private(set) var pageID: UUID?
    private var shown: (source: Source, page: Int, pixels: Int)?
    /// The whole page; what is left of it is what one sees.
    private var whole: CGImage?
    private var crop: CGRect?
    private var blank: CGSize?
    private var drawing: Task<Void, Never>?
    private var turn = 0
    private var width = 96.0

    private let paper = CALayer(), dot = CALayer()
    private let number = NSTextField(labelWithString: ""), name = NSTextField(labelWithString: "")
    private var tile: Tile { view as! Tile }

    fileprivate final class Tile: NSView {
        var isChosen = false { didSet { if isChosen != oldValue { needsDisplay = true } } }
        var onLook: (() -> Void)?
        override var isFlipped: Bool { true }
        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() {
            layer?.cornerRadius = 12
            layer?.backgroundColor = isChosen ? NSColor(Theme.selection).cgColor : nil
            layer?.borderWidth = isChosen ? 1.5 : 0
            layer?.borderColor = NSColor(Theme.accentText).cgColor
            onLook?()
        }
    }

    override func loadView() {
        let tile = Tile()
        tile.wantsLayer = true
        tile.layerContentsRedrawPolicy = .onSetNeedsDisplay
        tile.onLook = { [weak self] in self?.colour() }
        view = tile
        paper.contentsGravity = .resizeAspect
        paper.backgroundColor = .white
        paper.cornerRadius = 3
        paper.shadowOpacity = 0.2
        paper.shadowRadius = 3
        paper.shadowOffset = CGSize(width: 0, height: 2)
        paper.borderWidth = 0.5
        dot.cornerRadius = 3.5
        tile.layer?.addSublayer(paper)
        tile.layer?.addSublayer(dot)
        for label in [number, name] {
            label.alignment = .center
            label.lineBreakMode = .byTruncatingMiddle
            label.setAccessibilityElement(false)
            tile.addSubview(label)
        }
        number.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        name.font = .systemFont(ofSize: 11)
        tile.setAccessibilityElement(true)
        tile.setAccessibilityRole(.image)
    }

    private var fileColor = NSColor.clear

    /// Layer colours do not follow the light or dark look by themselves.
    private func colour() {
        dot.backgroundColor = fileColor.cgColor
        paper.borderColor = NSColor.black.withAlphaComponent(0.18).cgColor
        number.textColor = NSColor(tile.isChosen ? Theme.text : Theme.muted)
        name.textColor = NSColor(Theme.muted)
    }

    override var isSelected: Bool { didSet { tile.isChosen = isSelected } }
    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet { tile.isChosen = highlightState == .forSelection || (isSelected && highlightState != .forDeselection) }
    }

    func show(_ page: PageTable.Page, of file: PageTable.File?, at place: Int, color: NSColor, width: Double, showsName: Bool) {
        let text = String(place + 1), isSame = pageID == page.id
        if number.stringValue != text { number.stringValue = text }
        name.isHidden = !showsName
        if showsName { name.stringValue = file?.name ?? "" }
        if fileColor != color {
            fileColor = color
            tile.effectiveAppearance.performAsCurrentDrawingAppearance { colour() }
        }
        if let file {
            view.toolTip = showsName ? file.name : String(localized: "\(file.name), page \(page.number)", bundle: AppLocale.bundle)
            view.setAccessibilityLabel(String(localized: "Page \(place + 1), from \(file.name)", bundle: AppLocale.bundle))
        } else {
            view.toolTip = String(localized: "An empty page", bundle: AppLocale.bundle)
            view.setAccessibilityLabel(String(localized: "Page \(place + 1), empty", bundle: AppLocale.bundle))
        }
        pageID = page.id
        if blank != page.blank || crop != page.crop {
            (blank, crop) = (page.blank, page.crop)
            set(whole)
        }

        let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let needed = width * 1.414 * scale, pixels = [180, 280, 420, 640, 960, 1360].first { Double($0) >= needed } ?? 1360
        if let file, shown?.source != file.source || shown?.page != page.number || shown?.pixels != pixels {
            // Another size of the same page: the old picture stays until then.
            if shown?.source != file.source || shown?.page != page.number { set(nil) }
            shown = (file.source, page.number, pixels)
            drawing?.cancel()
            drawing = Task { [weak self] in
                let image = await Thumbnails.shared.picture(of: file.source, page: page.number, size: pixels)
                guard !Task.isCancelled, let image else { return }
                self?.set(image)
            }
        }
        if turn != page.turn || self.width != width || !isSame {
            let isTurning = isSame && turn != page.turn && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            turn = page.turn
            self.width = width
            arrange(animated: isTurning)
        }
    }

    private func set(_ image: CGImage?) {
        whole = image
        var shown = image
        if let image, let crop {
            let (width, height) = (CGFloat(image.width), CGFloat(image.height))
            // From the top, as the rows of a picture are.
            let part = CGRect(x: crop.minX * width, y: (1 - crop.maxY) * height, width: crop.width * width, height: crop.height * height)
            shown = image.cropping(to: part.integral) ?? image
        }
        paper.contents = shown
        arrange(animated: false)
    }

    /// The paper has the shape of its page and fits the tile either way up.
    private func arrange(animated: Bool) {
        let image = paper.contents.map { $0 as! CGImage }
        let shape = image.map { CGSize(width: $0.width, height: $0.height) } ?? blank ?? CGSize(width: 1000, height: 1414)
        let isSideways = turn % 180 != 0, room = CGSize(width: width, height: (width * 1.414).rounded())
        let upright = isSideways ? CGSize(width: shape.height, height: shape.width) : shape
        let scale = min(room.width / upright.width, room.height / upright.height)
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.2)
        paper.transform = CATransform3DIdentity
        paper.bounds = CGRect(x: 0, y: 0, width: shape.width * scale, height: shape.height * scale)
        paper.position = CGPoint(x: Self.side + room.width / 2, y: Self.side + room.height / 2)
        paper.shadowPath = CGPath(rect: paper.bounds, transform: nil)
        paper.transform = CATransform3DMakeRotation(Double(turn) * .pi / 180, 0, 0, 1)
        let digits = Double(number.stringValue.count) * 7.4, line = Self.side + room.height + 6
        dot.frame = CGRect(x: Self.side + room.width / 2 - digits / 2 - 11, y: line + 5, width: 7, height: 7)
        CATransaction.commit()
        number.frame = NSRect(x: 4, y: line, width: room.width + 2 * Self.side - 8, height: 17)
        name.frame = NSRect(x: 4, y: line + 16, width: room.width + 2 * Self.side - 8, height: 15)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        arrange(animated: false)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        drawing?.cancel()
        pageID = nil
        (shown, crop, blank) = (nil, nil, nil)
        set(nil)
    }
}
