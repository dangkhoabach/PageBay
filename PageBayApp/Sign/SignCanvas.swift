import AppKit
import PageBayCore

/// Shows a signature as it will be on the page, and where others are.
final class SignCanvas: PageCanvas {
    var look: SignatureLook? { didSet { if look != oldValue { changed() } } }
    var picture: CGImage? { didSet { if picture !== oldValue { needsDisplay = true } } }
    /// Points of the page: how large the words are depends on them.
    var size = CGSize(width: 595, height: 842) { didSet { if size != oldValue { needsDisplay = true } } }
    /// A signature that is there already.
    var pointed: CGRect? { didSet { if pointed != oldValue { needsDisplay = true } } }
    var onMove: (CGRect) -> Void = { _ in }

    private enum Grip { case whole(from: CGPoint, box: CGRect), corner(fixed: CGPoint) }
    private var grip: Grip?
    private static let least = CGSize(width: 0.08, height: 0.025)

    private func changed() {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    private func corners(_ box: CGRect) -> [CGPoint] {
        [.init(x: box.minX, y: box.minY), .init(x: box.maxX, y: box.minY), .init(x: box.maxX, y: box.maxY), .init(x: box.minX, y: box.maxY)]
    }

    override func drawOnPage(_ paper: NSRect, in context: CGContext) {
        guard let look else { return }
        let frame = place(look.box), scale = paper.width / size.width
        context.translateBy(x: frame.minX, y: frame.minY)
        context.scaleBy(x: scale, y: scale)
        SignaturePainter.draw(look, picture: picture, size: CGSize(width: frame.width / scale, height: frame.height / scale), in: context)
    }

    override func drawTools(in context: CGContext) {
        // The page is white in the dark look too.
        let color = NSColor(srgbRed: 0.21, green: 0.33, blue: 0.54, alpha: 1)
        color.setStroke()
        if let pointed {
            let edge = NSBezierPath(roundedRect: place(pointed).insetBy(dx: -4, dy: -4), xRadius: 5, yRadius: 5)
            edge.lineWidth = 2.5
            edge.stroke()
        }
        guard let look else { return }
        let edge = NSBezierPath(rect: place(look.box))
        edge.setLineDash([4, 3], count: 2, phase: 0)
        edge.stroke()
        for corner in corners(place(look.box)) {
            let dot = NSBezierPath(ovalIn: NSRect(x: corner.x - 4.5, y: corner.y - 4.5, width: 9, height: 9))
            NSColor.white.setFill()
            dot.fill()
            dot.lineWidth = 1.5
            dot.stroke()
        }
    }

    override func resetCursorRects() {
        guard let look else { return }
        addCursorRect(place(look.box).intersection(bounds), cursor: .openHand)
        for corner in corners(place(look.box)) { addCursorRect(NSRect(x: corner.x - 7, y: corner.y - 7, width: 14, height: 14).intersection(bounds), cursor: .crosshair) }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard image != nil, let look else { return }
        let point = convert(event.locationInWindow, from: nil), corners = corners(place(look.box))
        if let index = corners.firstIndex(where: { hypot($0.x - point.x, $0.y - point.y) < 10 }) {
            grip = .corner(fixed: self.corners(look.box)[(index + 2) % 4])
        } else if place(look.box).contains(point) { grip = .whole(from: share(point), box: look.box) }
    }

    override func mouseDragged(with event: NSEvent) {
        let raw = share(convert(event.locationInWindow, from: nil)), point = CGPoint(x: min(max(raw.x, 0), 1), y: min(max(raw.y, 0), 1))
        switch grip {
        case .whole(let start, let box): move(to: box.offsetBy(dx: raw.x - start.x, dy: raw.y - start.y))
        case .corner(let fixed):
            let size = CGSize(width: max(abs(point.x - fixed.x), Self.least.width), height: max(abs(point.y - fixed.y), Self.least.height))
            move(to: CGRect(x: point.x < fixed.x ? fixed.x - size.width : fixed.x, y: point.y < fixed.y ? fixed.y - size.height : fixed.y, width: size.width, height: size.height))
        case nil: break
        }
    }

    override func mouseUp(with event: NSEvent) { grip = nil }

    override func keyDown(with event: NSEvent) {
        guard let look, let step = step(of: event) else { return super.keyDown(with: event) }
        move(to: look.box.offsetBy(dx: step.dx / paper.width, dy: step.dy / paper.height))
    }

    private func move(to box: CGRect) {
        // All of it stays on the page.
        let box = CGRect(x: min(max(box.minX, 0), 1 - box.width), y: min(max(box.minY, 0), 1 - box.height), width: box.width, height: box.height)
        look?.box = box
        onMove(box)
    }
}
