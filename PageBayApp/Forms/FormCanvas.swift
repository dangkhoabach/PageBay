import AppKit
import PageBayCore

/// The boxes of a form on their page, filled in where they are.
final class FormCanvas: PageCanvas, NSTextViewDelegate {
    private struct Box { let spot: FormSpot, field: FormField, place: FormField.Place }

    private var key: Date?
    private var page = 0
    /// Every box in the order of the pages, and those one can fill in.
    private var all: [Box] = []
    private var order: [Box] = []
    /// Those of the page in front.
    private var here: [Box] = []
    private var values: [String: [String]] = [:]
    private(set) var spot: FormSpot?
    private(set) var writer: Writer?
    /// Letters went into the box since it was opened.
    private var hasTyped = false

    var onChange: (FormField, FormSpot, [String], Bool) -> Void = { _, _, _, _ in }
    var onSpot: (FormSpot?) -> Void = { _ in }

    /// `key` tells one form from another.
    func show(_ form: Form, key: Date, page: Int, values: [String: [String]], spot: FormSpot?) {
        if key != self.key || page != self.page {
            if key != self.key {
                let boxes = form.fields.flatMap { field in field.places.indices.map { Box(spot: FormSpot(field: field.id, place: $0), field: field, place: field.places[$0]) } }
                all = boxes.enumerated().sorted { ($0.element.place.page, $0.offset) < ($1.element.place.page, $1.offset) }.map(\.element)
                order = all.filter { !$0.field.isLocked }
            }
            here = all.filter { $0.place.page == page }
            (self.key, self.page, self.values) = (key, page, values)
            close()
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        } else if values != self.values {
            for box in here where values[box.field.id] != self.values[box.field.id] { redraw(box) }
            self.values = values
            if let writer, let box = open, text(of: box) != writer.text.string, !writer.text.hasMarkedText() { writer.text.string = text(of: box) }
        }
        move(to: spot)
        // Not before one can see where.
        if image != nil, writer == nil, let box = open, case .text = box.field.kind { write(in: box) }
    }

    private var open: Box? { here.first { $0.spot == spot } }
    private func current(_ field: FormField) -> [String] { values[field.id] ?? field.values }
    private func text(of box: Box) -> String { box.field.text(for: current(box.field)) }
    private func redraw(_ box: Box) { setNeedsDisplay(place(box.place.box).insetBy(dx: -4, dy: -4)) }

    // MARK: - Drawing

    static let accent = NSColor(srgbRed: 0.43, green: 0.56, blue: 0.77, alpha: 1)

    override func drawOnPage(_ paper: NSRect, in context: CGContext) {
        for box in here {
            let frame = place(box.place.box), values = current(box.field)
            guard needsToDraw(frame.insetBy(dx: -4, dy: -4)) else { continue }
            context.saveGState()
            context.translateBy(x: paper.minX, y: paper.minY)
            context.concatenate(FieldPainter.transform(box.place, on: paper.size))
            FieldPainter.draw(box.field, box.place, writer != nil && box.spot == spot ? [] : values, in: context)
            context.restoreGState()
            guard !box.field.isLocked else { continue }
            context.saveGState()
            context.setBlendMode(.multiply)
            context.setFillColor(CGColor(srgbRed: 0.86, green: 0.91, blue: 0.98, alpha: 1))
            context.fill(frame)
            context.restoreGState()
            // Still to be filled in.
            if box.field.isRequired, values.allSatisfy(\.isEmpty) {
                context.setStrokeColor(CGColor(srgbRed: 0.78, green: 0.36, blue: 0.05, alpha: 1))
                context.stroke(frame.insetBy(dx: 0.5, dy: 0.5), width: 1)
            }
        }
    }

    override func drawTools(in context: CGContext) {
        guard let box = open else { return }
        Self.accent.setStroke()
        let edge = NSBezierPath(rect: place(box.place.box).insetBy(dx: -2, dy: -2))
        edge.lineWidth = 2
        edge.stroke()
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        if let writer, let box = open { lay(writer, over: box) }
    }

    override func resetCursorRects() {
        for box in here where !box.field.isLocked {
            let isText = if case .text = box.field.kind { true } else { false }
            addCursorRect(place(box.place.box).intersection(bounds), cursor: isText ? .iBeam : .pointingHand)
        }
    }

    // MARK: - Mouse and keys

    override func mouseDown(with event: NSEvent) {
        let place = convert(event.locationInWindow, from: nil), point = share(place)
        // The smaller one of two that lie on each other.
        let hit = image == nil ? nil : here.filter { !$0.field.isLocked && $0.place.box.contains(point) }.min { $0.place.box.width * $0.place.box.height < $1.place.box.width * $1.place.box.height }
        go(to: hit?.spot)
        guard let hit else { return }
        if let writer { writer.text.setSelectedRange(NSRange(location: writer.text.characterIndexForInsertion(at: writer.text.convert(place, from: self)), length: 0)) } else { act(on: hit) }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 48 where !order.isEmpty: step(event.modifierFlags.contains(.shift) ? -1 : 1)
        case 49, 36, 76: if let box = open { act(on: box) } else { super.keyDown(with: event) }
        case 53 where spot != nil: go(to: nil)
        default: super.keyDown(with: event)
        }
    }

    /// The box before or after, on another page if need be.
    private func step(_ by: Int) {
        let next: Int? = if let index = order.firstIndex(where: { $0.spot == spot }) { index + by } else {
            by > 0 ? order.firstIndex { $0.place.page >= page } : order.lastIndex { $0.place.page <= page }
        }
        go(to: next.flatMap { order.indices.contains($0) ? order[$0].spot : nil })
        writer?.text.selectAll(nil)
    }

    private func go(to new: FormSpot?) {
        move(to: new)
        if let box = open, case .text = box.field.kind, writer == nil { write(in: box) }
        if writer == nil { window?.makeFirstResponder(self) }
        onSpot(new)
    }

    private func move(to new: FormSpot?) {
        guard new != spot else { return }
        close()
        open.map(redraw)
        spot = new
        guard let box = open else { return }
        redraw(box)
        scrollToVisible(place(box.place.box).insetBy(dx: -30, dy: -30))
    }

    private func act(on box: Box) {
        switch box.field.kind {
        case .check, .radio:
            guard let own = box.place.value else { return }
            change(box, to: current(box.field).contains(own) ? [] : [own])
        case .choice, .list: menu(for: box).popUp(positioning: nil, at: NSPoint(x: place(box.place.box).minX, y: place(box.place.box).minY - 2), in: self)
        case .text: write(in: box)
        }
    }

    private func change(_ box: Box, to new: [String], goesOn: Bool = false) {
        values[box.field.id] = new
        for other in here where other.field.id == box.field.id { redraw(other) }
        onChange(box.field, box.spot, new, goesOn)
    }

    // MARK: - Choices

    private final class Choice: NSMenuItem {
        var work: () -> Void = {}
        convenience init(_ title: String, isOn: Bool = false, _ work: @escaping () -> Void) {
            self.init(title: title, action: #selector(choose), keyEquivalent: "")
            (self.work, state, target) = (work, isOn ? .on : .off, self)
        }
        @objc private func choose() { work() }
    }

    private func menu(for box: Box) -> NSMenu {
        let menu = NSMenu(), chosen = current(box.field)
        var takesSeveral = false, takesOther = false
        if case .list(true) = box.field.kind { takesSeveral = true }
        if case .choice(true) = box.field.kind { takesOther = true }
        for option in box.field.options {
            let isOn = chosen.contains(option.value)
            menu.addItem(Choice(option.title.isEmpty ? " " : option.title, isOn: isOn) { [weak self] in
                // In the order of the form.
                let new = Set(chosen).symmetricDifference([option.value])
                self?.change(box, to: takesSeveral ? box.field.options.map(\.value).filter(new.contains) : [option.value])
            })
        }
        menu.addItem(.separator())
        if takesOther { menu.addItem(Choice(String(localized: "Write Something Else…", bundle: AppLocale.bundle)) { [weak self] in self?.write(in: box) }) }
        let nothing = Choice(String(localized: "Leave Empty", bundle: AppLocale.bundle)) { [weak self] in self?.change(box, to: []) }
        menu.addItem(nothing)
        menu.autoenablesItems = false
        nothing.isEnabled = !chosen.isEmpty
        return menu
    }

    // MARK: - Writing

    /// A text view that scrolls when there is more in it than there is room.
    final class Writer: NSScrollView {
        let text = NSTextView(frame: .zero), steps = UndoManager()
    }

    private func write(in box: Box) {
        let writer = Writer(), text = writer.text
        var isMultiline = false
        if case .text(true, _, _) = box.field.kind { isMultiline = true }
        // The page is white in the dark look too.
        writer.appearance = NSAppearance(named: .aqua)
        writer.drawsBackground = false
        writer.verticalScrollElasticity = .none
        writer.horizontalScrollElasticity = .none
        writer.documentView = text
        text.drawsBackground = false
        text.isRichText = false
        text.allowsUndo = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isAutomaticLinkDetectionEnabled = false
        text.textContainer?.lineFragmentPadding = 0
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = !isMultiline
        text.textContainer?.widthTracksTextView = isMultiline
        text.maxSize = NSSize(width: 1e6, height: 1e6)
        if !isMultiline { text.textContainer?.size = NSSize(width: 1e6, height: 1e6) }
        text.string = self.text(of: box)
        text.setAccessibilityLabel(Self.label(of: box.field))
        self.writer = writer
        hasTyped = false
        lay(writer, over: box)
        addSubview(writer)
        text.delegate = self
        redraw(box)
        window?.makeFirstResponder(text)
    }

    private func lay(_ writer: Writer, over box: Box) {
        let frame = place(box.place.box), size = box.place.size, scale = frame.height / max(0.1, box.place.turn % 180 == 0 ? size.height : size.width)
        var isMultiline = false, cells: Int?
        if case .text(let many, _, let boxes) = box.field.kind { (isMultiline, cells) = (many, boxes) }
        let look = FieldPainter.lettering(box.place, isMultiline: isMultiline), text = writer.text
        // On a box that lies on its side, one still writes upright.
        let wide = NSSize(width: size.width * scale, height: size.height * scale)
        writer.frame = NSRect(x: frame.midX - wide.width / 2, y: frame.midY - wide.height / 2, width: wide.width, height: wide.height)
        let room = max(4, wide.width - 4 * scale)
        var points = look.size * scale
        let style = NSMutableParagraphStyle()
        style.alignment = look.alignment == 1 ? .center : look.alignment == 2 ? .right : .left
        var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor(cgColor: look.color) ?? .black]
        var font = NSFont(name: look.font, size: points) ?? .systemFont(ofSize: points)
        if let cells {
            // Letters all as wide as each other, one to a cell.
            let cell = wide.width / Double(cells)
            points = min(points, wide.height * 0.72, cell * 1.15)
            font = .monospacedSystemFont(ofSize: points, weight: .regular)
            let own = ("0" as NSString).size(withAttributes: [.font: font]).width
            attributes[.kern] = cell - own
            style.alignment = .left
            style.firstLineHeadIndent = (cell - own) / 2
        } else if !isMultiline {
            // As small as it will be written.
            let natural = (text.string as NSString).size(withAttributes: [.font: font]).width
            if natural > room, let smaller = NSFont(name: look.font, size: max(3 * scale, points * room / natural)) { font = smaller }
        }
        attributes[.font] = font
        attributes[.paragraphStyle] = style
        text.insertionPointColor = .black
        text.typingAttributes = attributes
        text.font = font
        if let storage = text.textStorage { storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length)) }
        let line = NSLayoutManager().defaultLineHeight(for: font)
        text.textContainerInset = cells != nil ? NSSize(width: 0, height: max(0, (wide.height - line) / 2))
            : isMultiline ? NSSize(width: 2 * scale, height: 2 * scale) : NSSize(width: 2 * scale, height: max(0, (wide.height - line) / 2))
        text.minSize = wide
        text.setFrameSize(wide)
        text.sizeToFit()
    }

    private func close() {
        guard let writer else { return }
        self.writer = nil
        writer.text.delegate = nil
        let hadKeys = window?.firstResponder === writer.text
        writer.removeFromSuperview()
        if hadKeys { window?.makeFirstResponder(self) }
        open.map(redraw)
    }

    func textDidChange(_ notification: Notification) {
        guard let writer, let box = open else { return }
        let new = writer.text.string
        change(box, to: new.isEmpty ? [] : [new], goesOn: hasTyped)
        hasTyped = true
        // Not under the hands of an input method that is still at a word.
        if !writer.text.hasMarkedText() { lay(writer, over: box) }
    }

    func textView(_ view: NSTextView, shouldChangeTextIn range: NSRange, replacementString new: String?) -> Bool {
        guard let new, let box = open else { return true }
        var isMultiline = false
        if case .text(true, _, _) = box.field.kind { isMultiline = true }
        let fitting = isMultiline ? new : new.split(whereSeparator: \.isNewline).joined(separator: " ")
        let rest = (view.string as NSString).replacingCharacters(in: range, with: "").count
        let short = box.field.maximum.map { String(fitting.prefix(max(0, $0 - rest))) } ?? fitting
        guard short != new else { return true }
        if !short.isEmpty { view.insertText(short, replacementRange: range) } else { NSSound.beep() }
        return false
    }

    func textView(_ view: NSTextView, doCommandBy command: Selector) -> Bool {
        var isMultiline = false
        if let box = open, case .text(true, _, _) = box.field.kind { isMultiline = true }
        switch command {
        case #selector(NSResponder.insertTab(_:)): step(1)
        case #selector(NSResponder.insertBacktab(_:)): step(-1)
        case #selector(NSResponder.insertNewline(_:)) where !isMultiline: step(1)
        case #selector(NSResponder.cancelOperation(_:)): go(to: nil)
        default: return false
        }
        return true
    }

    /// Its own steps: those of a box left behind would come back otherwise.
    func undoManager(for view: NSTextView) -> UndoManager? { writer?.steps }

    // MARK: - VoiceOver

    static func label(of field: FormField) -> String { field.hint ?? field.name.split(separator: ".").last.map(String.init) ?? "" }

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }

    override func accessibilityChildren() -> [Any]? {
        here.map { box -> Any in
            if let writer, box.spot == spot { return writer }
            let values = current(box.field), (role, value): (NSAccessibility.Role, Any) = switch box.field.kind {
            case .check: (.checkBox, box.place.value.map(values.contains) == true ? 1 : 0)
            case .radio: (.radioButton, box.place.value.map(values.contains) == true ? 1 : 0)
            case .choice, .list: (.popUpButton, box.field.text(for: values))
            case .text(_, let isPassword, _): (.textField, isPassword ? "" : box.field.text(for: values))
            }
            let element = PageElement(role, Self.label(of: box.field), value: value, at: place(box.place.box), on: self) { [weak self] in
                guard let self, !box.field.isLocked else { return }
                go(to: box.spot)
                if writer == nil { act(on: box) }
            }
            element.setAccessibilityEnabled(!box.field.isLocked)
            return element
        }
    }
}
