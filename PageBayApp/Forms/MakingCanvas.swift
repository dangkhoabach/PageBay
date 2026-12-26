import AppKit
import PageBayCore

/// The page with the boxes of a form that is being made: a drag puts one
/// there, moves one or makes it larger.
final class MakingCanvas: PageCanvas {
    var boxes: [FormBox] = [] { didSet { if boxes != oldValue { changed() } } }
    var chosen: String? { didSet { if chosen != oldValue { changed() } } }
    var tool: FormMaking.Sort? { didSet { if tool != oldValue { changed() } } }
    /// Points of the page.
    var size = CGSize(width: 595, height: 842) { didSet { if size != oldValue { needsDisplay = true } } }

    var onAdd: (FormMaking.Sort, CGRect, CGSize) -> Void = { _, _, _ in }
    /// The last part: more of the same drag.
    var onMove: (String, CGRect, Bool) -> Void = { _, _, _ in }
    var onChoose: (String?) -> Void = { _ in }
    var onRemove: () -> Void = {}

    private enum Grip { case new(from: CGPoint), whole(FormBox, from: CGPoint), corner(FormBox, fixed: CGPoint) }
    private var grip: Grip?
    private var hasMoved = false
    private var drawn: CGRect? { didSet { needsDisplay = true } }
    /// Edges of other boxes the one in hand is in line with.
    private var guides: [(isUpright: Bool, place: Double)] = []

    private static let page = CGRect(x: 0, y: 0, width: 1, height: 1)
    private static let color = NSColor(srgbRed: 0.21, green: 0.33, blue: 0.54, alpha: 1)

    private func changed() {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    // MARK: - Drawing

    override func drawOnPage(_ paper: NSRect, in context: CGContext) {
        let scale = paper.width / max(1, size.width)
        for box in boxes {
            let frame = place(box.frame)
            guard needsToDraw(frame.insetBy(dx: -6, dy: -6)) else { continue }
            context.saveGState()
            context.translateBy(x: frame.minX, y: frame.minY)
            context.scaleBy(x: scale, y: scale)
            FieldPainter.draw(box, on: size, in: context)
            context.restoreGState()
            context.saveGState()
            // The dots of the paper would run through its name.
            if box.values.allSatisfy(\.isEmpty) { context.setAlpha(0.88) } else { context.setBlendMode(.multiply) }
            context.setFillColor(CGColor(srgbRed: 0.86, green: 0.91, blue: 0.98, alpha: 1))
            context.fill(frame)
            context.restoreGState()
            context.setStrokeColor(FormCanvas.accent.cgColor)
            context.stroke(frame, width: box.id == chosen ? 0 : 1)
            name(of: box, in: frame)
        }
    }

    /// Which box is which, where there is room to say so.
    private func name(of box: FormBox, in frame: NSRect) {
        guard box.values.allSatisfy(\.isEmpty), frame.width > 40, frame.height > 9 else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let words = NSAttributedString(string: box.name.isEmpty ? String(localized: "Named after the words beside it", bundle: AppLocale.bundle) : box.name,
                                       attributes: [.font: NSFont.systemFont(ofSize: min(11, frame.height * 0.62)), .foregroundColor: Self.color.withAlphaComponent(0.75), .paragraphStyle: style])
        let height = words.size().height
        words.draw(in: NSRect(x: frame.minX + 5, y: box.kind == .paragraph ? frame.maxY - height - 3 : frame.midY - height / 2, width: frame.width - 10, height: height))
    }

    private func corners(_ frame: CGRect) -> [CGPoint] {
        [.init(x: frame.minX, y: frame.minY), .init(x: frame.maxX, y: frame.minY), .init(x: frame.maxX, y: frame.maxY), .init(x: frame.minX, y: frame.maxY)]
    }

    override func drawTools(in context: CGContext) {
        Self.color.setStroke()
        if let drawn {
            let edge = NSBezierPath(rect: place(drawn))
            edge.setLineDash([4, 3], count: 2, phase: 0)
            edge.stroke()
        }
        for guide in guides {
            let place = guide.isUpright ? paper.minX + guide.place * paper.width : paper.minY + guide.place * paper.height, line = NSBezierPath()
            line.move(to: guide.isUpright ? NSPoint(x: place, y: paper.minY) : NSPoint(x: paper.minX, y: place))
            line.line(to: guide.isUpright ? NSPoint(x: place, y: paper.maxY) : NSPoint(x: paper.maxX, y: place))
            line.lineWidth = 0.75
            line.stroke()
        }
        guard let box = boxes.first(where: { $0.id == chosen }) else { return }
        let frame = place(box.frame), edge = NSBezierPath(rect: frame)
        edge.lineWidth = 2
        edge.stroke()
        for corner in corners(frame) {
            let dot = NSBezierPath(ovalIn: NSRect(x: corner.x - 4, y: corner.y - 4, width: 8, height: 8))
            NSColor.white.setFill()
            dot.fill()
            dot.lineWidth = 1.5
            dot.stroke()
        }
    }

    override func resetCursorRects() {
        addCursorRect(paper.intersection(bounds), cursor: tool == nil ? .arrow : .crosshair)
        for box in boxes { addCursorRect(place(box.frame).intersection(bounds), cursor: .openHand) }
        guard let box = boxes.first(where: { $0.id == chosen }) else { return }
        for corner in corners(place(box.frame)) { addCursorRect(NSRect(x: corner.x - 6, y: corner.y - 6, width: 12, height: 12).intersection(bounds), cursor: .crosshair) }
    }

    // MARK: - The mouse and the keys

    /// The smallest one, where boxes lie over one another.
    private func box(at point: NSPoint) -> FormBox? {
        boxes.filter { place($0.frame).insetBy(dx: -2, dy: -2).contains(point) }.min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard image != nil else { return }
        let point = convert(event.locationInWindow, from: nil)
        hasMoved = false
        if let box = boxes.first(where: { $0.id == chosen }), let index = corners(place(box.frame)).firstIndex(where: { hypot($0.x - point.x, $0.y - point.y) < 8 }) {
            grip = .corner(box, fixed: corners(box.frame)[(index + 2) % 4])
        } else if let box = box(at: point) {
            onChoose(box.id)
            grip = .whole(box, from: share(point))
        } else {
            onChoose(nil)
            if tool != nil, Self.page.contains(share(point)) { grip = .new(from: share(point)) }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let raw = share(convert(event.locationInWindow, from: nil)), point = CGPoint(x: min(max(raw.x, 0), 1), y: min(max(raw.y, 0), 1))
        guides = []
        switch grip {
        case .new(let start): drawn = CGRect(x: min(start.x, point.x), y: min(start.y, point.y), width: abs(point.x - start.x), height: abs(point.y - start.y))
        case .whole(let box, let start):
            let step = CGVector(dx: raw.x - start.x, dy: raw.y - start.y)
            // A click with a shaking hand moves nothing.
            guard hasMoved || hypot(step.dx * paper.width, step.dy * paper.height) > 3 else { return }
            move(box.id, to: aligned(box.frame.offsetBy(dx: step.dx, dy: step.dy), box.id, isWhole: true, event))
        case .corner(let box, let fixed):
            let least = CGSize(width: 5 / max(1, size.width), height: 5 / max(1, size.height)), width = max(least.width, abs(point.x - fixed.x)), height = max(least.height, abs(point.y - fixed.y))
            move(box.id, to: aligned(CGRect(x: point.x < fixed.x ? fixed.x - width : fixed.x, y: point.y < fixed.y ? fixed.y - height : fixed.y, width: width, height: height), box.id, isWhole: false, event, fixed: fixed))
        case nil: break
        }
    }

    private func move(_ id: String, to frame: CGRect) {
        let goesOn = hasMoved
        hasMoved = true
        onMove(id, frame, goesOn)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { (grip, drawn, guides) = (nil, nil, []) }
        guard case .new(let start) = grip, let tool else { return }
        if let drawn, place(drawn).width > 6, place(drawn).height > 6 { return onAdd(tool, drawn, size) }
        let width = tool.size.width / size.width, height = tool.size.height / size.height
        onAdd(tool, CGRect(x: min(start.x, 1 - width), y: min(max(0, start.y - height / 2), 1 - height), width: width, height: height), size)
    }

    /// In line with others nearby, unless ⌘ is held.
    private func aligned(_ frame: CGRect, _ id: String, isWhole: Bool, _ event: NSEvent, fixed: CGPoint = .zero) -> CGRect {
        var frame = frame
        let others = boxes.filter { $0.id != id }.map(\.frame)
        if !event.modifierFlags.contains(.command) {
            func nearest(_ own: [CGFloat], _ all: [CGFloat], _ reach: Double) -> (step: Double, place: Double)? {
                own.flatMap { edge in all.map { (step: Double($0 - edge), place: Double($0)) } }.filter { abs($0.step) < reach }.min { abs($0.step) < abs($1.step) }
            }
            let reach = CGSize(width: 4 / max(1, paper.width), height: 4 / max(1, paper.height))
            let xs = isWhole ? [frame.minX, frame.maxX] : [fixed.x > frame.midX ? frame.minX : frame.maxX], ys = isWhole ? [frame.minY, frame.maxY] : [fixed.y > frame.midY ? frame.minY : frame.maxY]
            if let found = nearest(xs, others.flatMap { [$0.minX, $0.maxX] }, reach.width) {
                if isWhole { frame.origin.x += found.step } else if fixed.x > frame.midX { frame = CGRect(x: frame.minX + found.step, y: frame.minY, width: frame.width - found.step, height: frame.height) } else { frame.size.width += found.step }
                guides.append((true, found.place))
            }
            if let found = nearest(ys, others.flatMap { [$0.minY, $0.maxY] }, reach.height) {
                if isWhole { frame.origin.y += found.step } else if fixed.y > frame.midY { frame = CGRect(x: frame.minX, y: frame.minY + found.step, width: frame.width, height: frame.height - found.step) } else { frame.size.height += found.step }
                guides.append((false, found.place))
            }
        }
        return Self.kept(frame)
    }

    private static func kept(_ frame: CGRect) -> CGRect {
        CGRect(x: min(max(frame.minX, 0), 1 - frame.width), y: min(max(frame.minY, 0), 1 - frame.height), width: frame.width, height: frame.height)
    }

    override func keyDown(with event: NSEvent) {
        let box = boxes.first { $0.id == chosen }
        if let box, let step = step(of: event) {
            onMove(box.id, Self.kept(box.frame.offsetBy(dx: step.dx / paper.width, dy: step.dy / paper.height)), event.isARepeat)
        } else if box != nil, [.delete, .deleteForward, .backspace].contains(event.specialKey) {
            onRemove()
        } else if event.keyCode == 53, box != nil || tool != nil {
            onChoose(nil)
        } else if event.specialKey == .tab || event.specialKey == .backTab, !boxes.isEmpty {
            let order = boxes.sorted { abs($0.frame.midY - $1.frame.midY) < 0.006 ? $0.frame.minX < $1.frame.minX : $0.frame.midY > $1.frame.midY }
            let step = event.specialKey == .tab ? 1 : order.count - 1, now = order.firstIndex { $0.id == chosen } ?? (step == 1 ? order.count - 1 : 0)
            onChoose(order[(now + step) % order.count].id)
        } else { super.keyDown(with: event) }
    }

    // MARK: - VoiceOver

    override func accessibilityChildren() -> [Any]? {
        boxes.map { box in
            let kind = String(localized: String.LocalizationValue(FormMaking.Sort(box.kind).words.key), bundle: AppLocale.bundle)
            return PageElement(.button, box.name.isEmpty ? kind : box.name, value: kind, at: place(box.frame), on: self) { [weak self] in self?.onChoose(box.id) }
        }
    }
}
