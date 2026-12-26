import AppKit
import PageBayCore

/// One upright page, as large as there is room for. What lies on it is given
/// in shares of the page, from its lower left corner.
class PageCanvas: NSView {
    var image: CGImage? { didSet { if image !== oldValue { needsDisplay = true } } }
    /// Width over height of the page.
    var shape = 1 / 2.0.squareRoot() { didSet { if shape != oldValue { needsDisplay = true } } }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// Whether the field is one that lies on a page.
    static func isWriting(_ field: NSText) -> Bool { field.superview is PageCanvas || field.enclosingScrollView?.superview is PageCanvas }

    var paper: NSRect {
        let room = bounds.insetBy(dx: 14, dy: 14)
        guard room.width > 0, room.height > 0 else { return .zero }
        let width = min(room.width, room.height * shape), height = width / shape
        return NSRect(x: (bounds.midX - width / 2).rounded(), y: (bounds.midY - height / 2).rounded(), width: width.rounded(), height: height.rounded())
    }

    func share(_ point: NSPoint) -> CGPoint {
        let paper = paper
        return CGPoint(x: (point.x - paper.minX) / max(1, paper.width), y: (point.y - paper.minY) / max(1, paper.height))
    }

    func place(_ share: CGRect) -> NSRect {
        let paper = paper
        return NSRect(x: paper.minX + share.minX * paper.width, y: paper.minY + share.minY * paper.height, width: share.width * paper.width, height: share.height * paper.height)
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let paper = paper
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -3), blur: 10, color: NSColor.black.withAlphaComponent(0.25).cgColor)
        context.setFillColor(.white)
        context.fill(paper)
        context.restoreGState()
        context.saveGState()
        context.clip(to: paper)
        if let image {
            context.interpolationQuality = .high
            context.draw(image, in: paper)
        }
        drawOnPage(paper, in: context)
        context.restoreGState()
        drawTools(in: context)
    }

    func drawOnPage(_ paper: NSRect, in context: CGContext) {}
    func drawTools(in context: CGContext) {}

    /// The arrow keys as a step, in points on the screen.
    func step(of event: NSEvent) -> CGVector? {
        let length = event.modifierFlags.contains(.shift) ? 10.0 : 1.0
        return switch event.specialKey {
        case .leftArrow: CGVector(dx: -length, dy: 0)
        case .rightArrow: CGVector(dx: length, dy: 0)
        case .upArrow: CGVector(dx: 0, dy: length)
        case .downArrow: CGVector(dx: 0, dy: -length)
        default: nil
        }
    }
}

/// Something on a page that VoiceOver can read and press.
final class PageElement: NSAccessibilityElement {
    private var press: () -> Void = {}

    convenience init(_ role: NSAccessibility.Role, _ label: String, value: Any?, at frame: NSRect, on canvas: PageCanvas, press: @escaping () -> Void) {
        self.init()
        self.press = press
        setAccessibilityRole(role)
        setAccessibilityLabel(label)
        setAccessibilityValue(value)
        setAccessibilityParent(canvas)
        setAccessibilityFrameInParentSpace(frame)
    }

    override func accessibilityPerformPress() -> Bool {
        press()
        return true
    }
}

/// Shows the marks as they will be, and lets the signature be put in place.
final class MarkCanvas: PageCanvas {
    var painter = MarkPainter([(mark: Mark, image: CGImage?)]()) { didSet { needsDisplay = true } }
    var page = 1
    var count = 1
    /// Points of the page: the marks depend on them.
    var size = CGSize(width: 595, height: 842)
    /// The signature, when it is on this page, and its height over its width.
    var signature: Mark.Picture? { didSet { if signature != oldValue { changed() } } }
    var signatureShape = CGSize(width: 1, height: 1) { didSet { if signatureShape != oldValue { changed() } } }
    var onMove: (Mark.Picture) -> Void = { _ in }

    static let widths = 0.05...0.9
    private enum Grip { case whole(CGVector), corner(fixed: NSPoint) }
    private var grip: Grip?

    private func changed() {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    var frameOfSignature: NSRect? {
        guard let signature else { return nil }
        let paper = paper
        return MarkPainter.frame(of: signature, shape: signatureShape, on: paper.size).offsetBy(dx: paper.minX, dy: paper.minY)
    }

    private func corners(_ frame: NSRect) -> [NSPoint] {
        [.init(x: frame.minX, y: frame.minY), .init(x: frame.maxX, y: frame.minY), .init(x: frame.maxX, y: frame.maxY), .init(x: frame.minX, y: frame.maxY)]
    }

    override func drawOnPage(_ paper: NSRect, in context: CGContext) {
        context.translateBy(x: paper.minX, y: paper.minY)
        context.scaleBy(x: paper.width / size.width, y: paper.height / size.height)
        painter.draw(on: page, of: count, size: size, in: context)
    }

    override func drawTools(in context: CGContext) {
        guard let frame = frameOfSignature else { return }
        // The page is white in the dark look too.
        let color = NSColor(srgbRed: 0.21, green: 0.33, blue: 0.54, alpha: 1)
        color.setStroke()
        let edge = NSBezierPath(rect: frame)
        edge.lineWidth = 1
        edge.setLineDash([4, 3], count: 2, phase: 0)
        edge.stroke()
        for corner in corners(frame) {
            let dot = NSBezierPath(ovalIn: NSRect(x: corner.x - 4.5, y: corner.y - 4.5, width: 9, height: 9))
            NSColor.white.setFill()
            dot.fill()
            dot.lineWidth = 1.5
            dot.stroke()
        }
    }

    override func resetCursorRects() {
        guard let frame = frameOfSignature else { return }
        addCursorRect(frame.insetBy(dx: -4, dy: -4).intersection(bounds), cursor: .openHand)
        for corner in corners(frame) { addCursorRect(NSRect(x: corner.x - 7, y: corner.y - 7, width: 14, height: 14).intersection(bounds), cursor: .crosshair) }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard image != nil, let frame = frameOfSignature else { return }
        let point = convert(event.locationInWindow, from: nil), corners = corners(frame)
        if let index = corners.firstIndex(where: { hypot($0.x - point.x, $0.y - point.y) < 10 }) {
            grip = .corner(fixed: corners[(index + 2) % 4])
        } else if frame.insetBy(dx: -4, dy: -4).contains(point) {
            grip = .whole(CGVector(dx: frame.midX - point.x, dy: frame.midY - point.y))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let grip, var signature else { return }
        let point = convert(event.locationInWindow, from: nil), paper = paper
        switch grip {
        case .whole(let offset): signature.center = share(NSPoint(x: point.x + offset.dx, y: point.y + offset.dy))
        case .corner(let fixed):
            let slope = signatureShape.height / max(1, signatureShape.width)
            // Whichever way the pointer went further.
            let width = min(max(abs(point.x - fixed.x), abs(point.y - fixed.y) / max(slope, 0.001)), paper.width * Self.widths.upperBound)
            signature.width = max(width / paper.width, Self.widths.lowerBound)
            let real = signature.width * paper.width
            signature.center = share(NSPoint(x: fixed.x + (point.x < fixed.x ? -real : real) / 2, y: fixed.y + (point.y < fixed.y ? -real : real) * slope / 2))
        }
        move(to: signature)
    }

    override func mouseUp(with event: NSEvent) { grip = nil }

    override func keyDown(with event: NSEvent) {
        guard var signature, let step = step(of: event) else { return super.keyDown(with: event) }
        signature.center.x += step.dx / paper.width
        signature.center.y += step.dy / paper.height
        move(to: signature)
    }

    private func move(to new: Mark.Picture) {
        var new = new
        // Its middle stays on the page, so it can always be taken hold of.
        new.center = CGPoint(x: min(max(new.center.x, 0), 1), y: min(max(new.center.y, 0), 1))
        signature = new
        onMove(new)
    }
}

/// Boxes drawn over what is to go.
final class BoxCanvas: PageCanvas {
    var boxes: [CGRect] = [] {
        didSet {
            guard boxes != oldValue else { return }
            if let chosen, !boxes.indices.contains(chosen) { self.chosen = nil }
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }
    var onChange: ([CGRect]) -> Void = { _ in }
    private(set) var chosen: Int? { didSet { needsDisplay = true } }
    private enum Grip { case new(from: CGPoint), move(Int, from: CGPoint, box: CGRect) }
    private var grip: Grip?
    private var drawn: CGRect?

    private static let page = CGRect(x: 0, y: 0, width: 1, height: 1)

    override func drawOnPage(_ paper: NSRect, in context: CGContext) {
        // Seen through a little, so one can check what is under them.
        context.setFillColor(NSColor.black.withAlphaComponent(0.72).cgColor)
        for (index, box) in (boxes + (drawn.map { [$0] } ?? [])).enumerated() where !(index == chosen && isMoving) { context.fill(place(box)) }
    }

    private var isMoving: Bool { if case .move = grip, drawn != nil { true } else { false } }

    override func drawTools(in context: CGContext) {
        guard let chosen, boxes.indices.contains(chosen), !isMoving else { return }
        NSColor(srgbRed: 0.43, green: 0.56, blue: 0.77, alpha: 1).setStroke()
        let edge = NSBezierPath(rect: place(boxes[chosen]).insetBy(dx: -2, dy: -2))
        edge.lineWidth = 2
        edge.stroke()
    }

    override func resetCursorRects() {
        addCursorRect(paper.intersection(bounds), cursor: .crosshair)
        for box in boxes { addCursorRect(place(box).intersection(bounds), cursor: .openHand) }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        // Not on a page that cannot be seen yet.
        guard image != nil else { return }
        let point = share(convert(event.locationInWindow, from: nil))
        chosen = boxes.lastIndex { $0.contains(point) }
        if let chosen { grip = .move(chosen, from: point, box: boxes[chosen]) } else if Self.page.contains(point) { grip = .new(from: point) }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = share(convert(event.locationInWindow, from: nil))
        switch grip {
        case .new(let start):
            drawn = CGRect(x: min(start.x, point.x), y: min(start.y, point.y), width: abs(point.x - start.x), height: abs(point.y - start.y)).intersection(Self.page)
        case .move(_, let start, let box): drawn = Self.kept(box.offsetBy(dx: point.x - start.x, dy: point.y - start.y))
        case nil: return
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            (grip, drawn) = (nil, nil)
            needsDisplay = true
        }
        guard let drawn, !drawn.isNull else { return }
        var new = boxes
        switch grip {
        case .new:
            let size = place(drawn).size
            // A click with a shaking hand is not a box.
            guard size.width >= 4, size.height >= 4 else { return }
            new.append(drawn)
            chosen = new.count - 1
        case .move(let index, _, _):
            guard new.indices.contains(index) else { return }
            new[index] = drawn
        case nil: return
        }
        change(to: new)
    }

    override func keyDown(with event: NSEvent) {
        if let chosen, let step = step(of: event) {
            var new = boxes
            new[chosen] = Self.kept(new[chosen].offsetBy(dx: step.dx / paper.width, dy: step.dy / paper.height))
            change(to: new)
        } else if let chosen, event.specialKey == .delete || event.specialKey == .deleteForward || event.specialKey == .backspace {
            var new = boxes
            new.remove(at: chosen)
            self.chosen = nil
            change(to: new)
        } else if event.keyCode == 53, chosen != nil {
            chosen = nil
        } else {
            super.keyDown(with: event)
        }
    }

    private static func kept(_ box: CGRect) -> CGRect {
        CGRect(x: min(max(box.minX, 0), 1 - box.width), y: min(max(box.minY, 0), 1 - box.height), width: box.width, height: box.height)
    }

    private func change(to new: [CGRect]) {
        boxes = new
        onChange(new)
    }
}
