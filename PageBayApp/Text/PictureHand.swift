import AppKit
import PageBayCore

/// The pictures of a page that is being edited: chosen, moved, made larger and
/// turned where they stand.
@MainActor
final class PictureHand {
    private unowned let canvas: EditCanvas
    /// Points of the page.
    var size = CGSize(width: 595, height: 842)
    private(set) var all: [PictureBlock] = []
    private(set) var chosen: PictureBlock? { didSet { if chosen != oldValue { canvas.onPicture(chosen) } } }
    /// Where the chosen one is being taken, until the page shows it there.
    private(set) var held: PicturePlacement?
    /// Where to look for it afterwards: its number may be another one then.
    private var goal: PicturePlacement?
    private enum Grip { case whole(from: CGPoint), corner(Int), turn }
    private var grip: Grip?

    init(_ canvas: EditCanvas) { self.canvas = canvas }

    // MARK: - What is there

    func show(_ pictures: [PictureBlock]) {
        all = pictures
        let wanted = goal ?? chosen?.placement
        (held, goal, grip) = (nil, nil, nil)
        guard let wanted else { return chosen = nil }
        func way(_ other: PicturePlacement) -> Double { hypot(other.center.x - wanted.center.x, other.center.y - wanted.center.y) }
        // Of two in one place the upper one, which is where new ones go.
        chosen = pictures.filter { !$0.isLocked && way($0.placement) < 0.004 }.max { ($0.fillsPage ? 0 : 1, $0.id) < ($1.fillsPage ? 0 : 1, $1.id) }
    }

    /// Nothing came of it.
    func drop() { (held, goal, grip) = (nil, nil, nil) }

    func choose(_ picture: PictureBlock?) {
        guard picture != chosen else { return }
        held = nil
        chosen = picture
        canvas.pictureChanged()
    }

    /// Points of the page.
    private func point(_ share: CGPoint) -> CGPoint { CGPoint(x: share.x * size.width, y: share.y * size.height) }

    /// Seen from the middle of a picture that stands upright.
    private func inside(_ place: PicturePlacement, _ share: CGPoint) -> CGPoint {
        let point = point(share), middle = self.point(place.center)
        return CGPoint(x: point.x - middle.x, y: point.y - middle.y).applying(CGAffineTransform(rotationAngle: -place.angle * .pi / 180))
    }

    func holds(_ picture: PictureBlock, _ share: CGPoint) -> Bool {
        let point = inside(picture.placement, share), reach = 3 / canvas.scale
        return abs(point.x) <= picture.placement.size.width * size.width / 2 + reach && abs(point.y) <= picture.placement.size.height * size.height / 2 + reach
    }

    static func area(_ picture: PictureBlock) -> Double { picture.placement.size.width * picture.placement.size.height }

    /// The smallest one there; one that fills the page only when nothing else
    /// does.
    func picture(at share: CGPoint) -> PictureBlock? {
        all.filter { !$0.isLocked && holds($0, share) }.min { ($0.fillsPage ? 1 : 0, Self.area($0), -$0.id) < ($1.fillsPage ? 1 : 0, Self.area($1), -$1.id) }
    }

    // MARK: - Drawing

    private func screen(_ place: PicturePlacement) -> [NSPoint] {
        let paper = canvas.paper, scale = canvas.scale
        return place.corners(on: size).map { NSPoint(x: paper.minX + $0.x * scale, y: paper.minY + $0.y * scale) }
    }

    /// Its handle to turn it by, above the upper edge.
    private func knob(_ place: PicturePlacement) -> NSPoint {
        let corners = screen(place), top = NSPoint(x: (corners[2].x + corners[3].x) / 2, y: (corners[2].y + corners[3].y) / 2), angle = place.angle * .pi / 180
        return NSPoint(x: top.x - sin(angle) * 22, y: top.y + cos(angle) * 22)
    }

    private static func path(_ corners: [NSPoint]) -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: corners[0])
        corners.dropFirst().forEach(path.line)
        path.close()
        return path
    }

    /// What is under way: the old place pales, the picture is in the new one.
    func drawMove(_ image: CGImage, _ paper: NSRect, in context: CGContext) {
        guard let chosen, let held, held != chosen.placement else { return }
        NSColor.white.withAlphaComponent(0.7).setFill()
        Self.path(screen(chosen.placement)).fill()
        context.saveGState()
        Self.path(screen(held)).addClip()
        let toPage = CGAffineTransform(translationX: -paper.minX, y: -paper.minY).concatenating(CGAffineTransform(scaleX: 1 / canvas.scale, y: 1 / canvas.scale))
        let way = chosen.placement.transform(on: size).inverted().concatenating(held.transform(on: size))
        context.concatenate(toPage.concatenating(way).concatenating(toPage.inverted()))
        context.draw(image, in: paper)
        context.restoreGState()
    }

    func drawFrame(hovered: PictureBlock?) {
        FormCanvas.accent.setStroke()
        if let hovered, hovered != chosen {
            let edge = Self.path(screen(hovered.placement))
            edge.lineWidth = 1
            edge.stroke()
        }
        guard let chosen else { return }
        let place = held ?? chosen.placement, corners = screen(place), edge = Self.path(corners), knob = knob(place)
        edge.lineWidth = 2
        edge.stroke()
        let stem = NSBezierPath()
        stem.move(to: NSPoint(x: (corners[2].x + corners[3].x) / 2, y: (corners[2].y + corners[3].y) / 2))
        stem.line(to: knob)
        stem.lineWidth = 1.5
        stem.stroke()
        for corner in corners + [knob] {
            let dot = NSBezierPath(ovalIn: NSRect(x: corner.x - 4.5, y: corner.y - 4.5, width: 9, height: 9))
            NSColor.white.setFill()
            dot.fill()
            dot.lineWidth = 1.5
            dot.stroke()
        }
    }

    /// Where the pointer looks different.
    var cursors: [(NSRect, NSCursor)] {
        var cursors = all.filter { !$0.isLocked && !$0.fillsPage }.map { (Self.path(screen($0.placement)).bounds, NSCursor.openHand) }
        if let chosen { cursors += (screen(chosen.placement) + [knob(chosen.placement)]).map { (NSRect(x: $0.x - 7, y: $0.y - 7, width: 14, height: 14), .crosshair) } }
        return cursors
    }

    // MARK: - Mouse and keys

    /// Whether the press was on the handles of the chosen one, which lie over
    /// everything else.
    func takesHandle(_ point: NSPoint) -> Bool {
        guard let chosen else { return false }
        func isNear(_ other: NSPoint) -> Bool { hypot(point.x - other.x, point.y - other.y) < 9 }
        if isNear(knob(chosen.placement)) { grip = .turn } else if let corner = screen(chosen.placement).firstIndex(where: isNear) { grip = .corner(corner) } else { return false }
        return true
    }

    func press(_ picture: PictureBlock, at share: CGPoint) {
        // What lies under the whole page is not dragged along by accident.
        let isReady = !picture.fillsPage || picture == chosen
        choose(picture)
        grip = isReady ? .whole(from: share) : nil
    }

    /// Returns whether it was about a picture.
    func drag(to share: CGPoint, _ keys: NSEvent.ModifierFlags) -> Bool {
        guard let grip, let chosen else { return false }
        var new = chosen.placement
        switch grip {
        case .whole(let start):
            let way = CGVector(dx: share.x - start.x, dy: share.y - start.y)
            guard held != nil || hypot(way.dx * size.width, way.dy * size.height) * canvas.scale > 4 else { return true }
            new.center = CGPoint(x: new.center.x + way.dx, y: new.center.y + way.dy)
            if !keys.contains(.command) { new.center = settled(new.center) }
        case .corner(let corner):
            let old = CGSize(width: new.size.width * size.width, height: new.size.height * size.height), sign = CGPoint(x: corner == 1 || corner == 2 ? 1.0 : -1, y: corner > 1 ? 1.0 : -1)
            let point = inside(new, share), far = CGPoint(x: point.x * sign.x + old.width / 2, y: point.y * sign.y + old.height / 2)
            var width = max(6, far.x), height = max(6, far.y)
            if !keys.contains(.shift) {
                // The nearest place on its own diagonal.
                let factor = max(6 / min(old.width, old.height), (far.x * old.width + far.y * old.height) / (old.width * old.width + old.height * old.height))
                (width, height) = (old.width * factor, old.height * factor)
            }
            let step = CGPoint(x: (width - old.width) / 2 * sign.x, y: (height - old.height) / 2 * sign.y).applying(CGAffineTransform(rotationAngle: new.angle * .pi / 180))
            new.center = CGPoint(x: new.center.x + step.x / size.width, y: new.center.y + step.y / size.height)
            new.size = CGSize(width: width / size.width, height: height / size.height)
        case .turn:
            let point = point(share), middle = self.point(new.center)
            var angle = atan2(point.y - middle.y, point.x - middle.x) * 180 / .pi - 90
            // It stops at the straight ones, or at every 15 degrees.
            let step = keys.contains(.shift) ? 15.0 : 90, near = (angle / step).rounded() * step
            if keys.contains(.shift) || abs(angle - near) < 3 { angle = near }
            new.angle = angle
        }
        held = new
        canvas.pictureChanged()
        return true
    }

    /// In line with the middle of the page.
    private func settled(_ center: CGPoint) -> CGPoint {
        let reach = 5 / canvas.scale
        return CGPoint(x: abs(center.x - 0.5) * size.width < reach ? 0.5 : min(max(center.x, 0), 1), y: abs(center.y - 0.5) * size.height < reach ? 0.5 : min(max(center.y, 0), 1))
    }

    /// Returns whether it was about a picture.
    func release() -> Bool {
        defer { grip = nil }
        guard grip != nil else { return false }
        finish()
        return true
    }

    func nudge(_ step: CGVector) {
        guard let chosen else { return }
        var new = held ?? chosen.placement
        new.center = CGPoint(x: min(max(new.center.x + step.dx / canvas.paper.width, 0), 1), y: min(max(new.center.y + step.dy / canvas.paper.height, 0), 1))
        held = new
        canvas.pictureChanged()
    }

    func finish() {
        guard let held, held != chosen?.placement else { return self.held = nil }
        change { $0 = held }
    }

    // MARK: - Changes

    /// One change of the chosen picture, for the page.
    func change(file: String? = nil, order: PictureEdit.Order = .kept, _ change: (inout PicturePlacement) -> Void = { _ in }) {
        guard let chosen, canvas.isReady else { return }
        var new = chosen.placement
        change(&new)
        (held, goal) = (new, new)
        canvas.send([PictureEdit(page: 1, picture: chosen.id, before: chosen.placement, placement: new, file: file, order: order)])
    }

    func remove() {
        guard let chosen, canvas.isReady else { return }
        (goal, self.chosen) = (nil, nil)
        canvas.send([PictureEdit(page: 1, picture: chosen.id, before: chosen.placement, placement: nil)])
    }

    /// New ones, as large as they are meant to be where that leaves room.
    func add(_ files: [String], at center: CGPoint = CGPoint(x: 0.5, y: 0.5)) {
        guard canvas.isReady else { return }
        let edits = files.enumerated().compactMap { index, file in place(for: file, at: CGPoint(x: center.x + Double(index) * 0.03, y: center.y - Double(index) * 0.03)).map { PictureEdit(page: 1, picture: nil, placement: $0, file: file) } }
        guard let last = edits.last else { return }
        chosen = nil
        goal = last.placement
        canvas.send(edits)
    }

    private func place(for file: String, at center: CGPoint) -> PicturePlacement? {
        guard let own = Self.size(of: file) else { return nil }
        let factor = min(1, size.width * 0.6 / own.width, size.height * 0.6 / own.height), share = CGSize(width: own.width * factor / size.width, height: own.height * factor / size.height)
        return PicturePlacement(center: CGPoint(x: min(max(center.x, share.width / 2), 1 - share.width / 2), y: min(max(center.y, share.height / 2), 1 - share.height / 2)), size: share)
    }

    /// In points, 150 pixels to an inch.
    private static func size(of file: String) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: file) as CFURL, nil), let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Double, let height = facts[kCGImagePropertyPixelHeight] as? Double, width > 0, height > 0 else { return nil }
        let isLying = (facts[kCGImagePropertyOrientation] as? Int ?? 1) > 4
        return CGSize(width: (isLying ? height : width) * 72 / 150, height: (isLying ? width : height) * 72 / 150)
    }
}
