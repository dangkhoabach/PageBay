import AppKit
import PageBayCore

/// The paragraphs of a page, changed where they stand.
final class EditCanvas: PageCanvas, NSTextViewDelegate {
    private var key: AnyHashable?
    private var version: TextEditing.Version?
    private var isBusy = false
    private var writesAnywhere = false
    private(set) var writer: Writer?
    /// What is on its way to the page, with what was seen when it left. It
    /// stays in sight until the page shows it.
    private var sent: (version: UUID, image: CGImage?)?
    private enum Wish { case point(CGPoint), block(Int) }
    /// Where to go on once the page is ready.
    private var wish: Wish?
    private var grip: (block: TextBlock, start: NSPoint)?
    /// A paragraph on its way to another place, and how far it is.
    private var moved: (block: TextBlock, by: CGVector)?
    private var hovered: Int? { didSet { if hovered != oldValue { needsDisplay = true } } }

    var onEdit: (TextEdit) -> Void = { _ in }
    var onDraft: (Bool) -> Void = { _ in }
    /// How the chosen words look; nil when nothing is being written.
    var onStyle: (TextStyle?, TextBlock.Alignment) -> Void = { _, _ in }

    /// `key` tells one page from another.
    func show(_ version: TextEditing.Version?, key: AnyHashable, isBusy: Bool, writesAnywhere: Bool) {
        if key != self.key {
            commit()
            (writer, sent, wish, grip, moved, hovered) = (nil, nil, nil, nil, nil, nil)
            subviews.forEach { $0.removeFromSuperview() }
        } else if version?.id != self.version?.id, writer != nil, sent == nil {
            // Taken back while it was being written in.
            close()
        }
        (self.key, self.version, self.isBusy) = (key, version, isBusy)
        if writesAnywhere != self.writesAnywhere {
            self.writesAnywhere = writesAnywhere
            window?.invalidateCursorRects(for: self)
        }
        if let sent, version?.id != sent.version ? image !== sent.image : !isBusy {
            self.sent = nil
            moved = nil
            if writer != nil { close() }
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
        if isReady, let wish {
            self.wish = nil
            switch wish {
            case .point(let point): if let block = block(at: point) { write(in: block, at: place(point)) } else if writesAnywhere { begin(at: point) }
            case .block(let id): if let block = blocks.first(where: { $0.id >= id && !$0.isLocked }) { write(in: block) }
            }
        }
    }

    private var isReady: Bool { version != nil && image != nil && !isBusy && sent == nil }
    private var blocks: [TextBlock] { version?.blocks ?? [] }
    private var scale: Double { paper.width / max(1, version?.size.width ?? 595) }

    private func place(_ share: CGPoint) -> NSPoint { NSPoint(x: paper.minX + share.x * paper.width, y: paper.minY + share.y * paper.height) }

    /// The smaller one of two that lie on each other.
    private func block(at share: CGPoint) -> TextBlock? {
        blocks.filter { !$0.isLocked && place($0.frame).insetBy(dx: -4, dy: -3).contains(place(share)) }.min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    // MARK: - Drawing

    override func drawOnPage(_ paper: NSRect, in context: CGContext) {
        guard let moved, let image else { return }
        let frame = place(moved.block.frame).insetBy(dx: -2, dy: -2)
        context.setFillColor(shade(of: moved.block.frame))
        context.fill(frame)
        context.saveGState()
        context.clip(to: frame.offsetBy(dx: moved.by.dx, dy: moved.by.dy))
        context.setBlendMode(.multiply)
        context.draw(image, in: paper.offsetBy(dx: moved.by.dx, dy: moved.by.dy))
        context.restoreGState()
    }

    override func drawTools(in context: CGContext) {
        if let writer {
            outline(writer.frame.insetBy(dx: -4, dy: -3), width: 2)
        } else if let moved {
            outline(place(moved.block.frame).insetBy(dx: -4, dy: -3).offsetBy(dx: moved.by.dx, dy: moved.by.dy), width: 2)
        } else if isReady, let block = blocks.first(where: { $0.id == hovered }) {
            outline(place(block.frame).insetBy(dx: -4, dy: -3), width: 1)
        }
    }

    private func outline(_ frame: NSRect, width: Double) {
        FormCanvas.accent.setStroke()
        let edge = NSBezierPath(roundedRect: frame, xRadius: 3, yRadius: 3)
        edge.lineWidth = width
        edge.stroke()
    }

    /// Most of what is behind some words.
    private func shade(of share: CGRect) -> CGColor {
        let white = CGColor(gray: 1, alpha: 1), side = 40
        guard let image else { return white }
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let box = CGRect(x: share.minX * whole.width, y: (1 - share.maxY) * whole.height, width: share.width * whole.width, height: share.height * whole.height).insetBy(dx: -2, dy: -2).intersection(whole)
        guard !box.isEmpty, let part = image.cropping(to: box), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return white }
        context.interpolationQuality = .none
        context.draw(part, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return white }
        var counts: [Int: (count: Int, at: Int)] = [:]
        func level(_ at: Int) -> Int { Int(data[at]) / 16 }
        for at in 0..<(side * side) { counts[level(at * 4) * 256 + level(at * 4 + 1) * 16 + level(at * 4 + 2), default: (0, at)].count += 1 }
        guard let at = counts.values.max(by: { ($0.count, $1.at) < ($1.count, $0.at) })?.at else { return white }
        return CGColor(srgbRed: Double(data[at * 4]) / 255, green: Double(data[at * 4 + 1]) / 255, blue: Double(data[at * 4 + 2]) / 255, alpha: 1)
    }

    override func setFrameSize(_ size: NSSize) {
        let before = scale
        super.setFrameSize(size)
        // What is being written goes along with the page.
        if let writer, scale != before { lay(writer, writer.words) }
    }

    // MARK: - Mouse and keys

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { hovered = block(at: share(convert(event.locationInWindow, from: nil)))?.id }
    override func mouseExited(with event: NSEvent) { hovered = nil }

    override func resetCursorRects() {
        if writesAnywhere { addCursorRect(paper.intersection(bounds), cursor: .crosshair) }
        for block in blocks where !block.isLocked { addCursorRect(place(block.frame).insetBy(dx: -4, dy: -3).intersection(bounds), cursor: .iBeam) }
    }

    override func mouseDown(with event: NSEvent) {
        commit()
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil), share = share(point)
        guard CGRect(x: 0, y: 0, width: 1, height: 1).contains(share) else { return }
        guard isReady else {
            wish = .point(share)
            return
        }
        if let block = block(at: share) { grip = (block, point) } else if writesAnywhere { begin(at: share) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let grip else { return }
        let point = convert(event.locationInWindow, from: nil), way = CGVector(dx: point.x - grip.start.x, dy: point.y - grip.start.y)
        // A hand that shakes a little does not mean to move it.
        guard moved != nil || hypot(way.dx, way.dy) > 4 else { return }
        let frame = place(grip.block.frame), paper = paper
        moved = (grip.block, CGVector(dx: min(max(way.dx, paper.minX - frame.minX), paper.maxX - frame.maxX), dy: min(max(way.dy, paper.minY - frame.minY), paper.maxY - frame.maxY)))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { grip = nil }
        guard let grip else { return }
        guard let moved else { return write(in: grip.block, at: grip.start) }
        send(TextEdit(page: 1, block: grip.block.id, before: grip.block.text, runs: grip.block.runs, alignment: grip.block.alignment, shift: CGPoint(x: moved.by.dx / paper.width, y: moved.by.dy / paper.height)))
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 48, isReady, let block = blocks.first(where: { !$0.isLocked }) { write(in: block) } else { super.keyDown(with: event) }
    }

    override func viewWillMove(toWindow window: NSWindow?) {
        super.viewWillMove(toWindow: window)
        if window == nil { commit() }
    }

    // MARK: - Writing

    /// The look of a letter as the document has it, beside what stands for it
    /// on the screen.
    static let look = NSAttributedString.Key("PageBayTextStyle")

    /// Its upper edge stays where it is when lines are added.
    final class Writer: NSTextView {
        fileprivate(set) var block: TextBlock?
        /// Of new text: its upper left corner.
        fileprivate(set) var corner = CGPoint.zero
        fileprivate(set) var width = 0.0
        fileprivate var before: [TextRun] = []
        fileprivate var top = 0.0
        /// From line to line on the screen, for letters of a size.
        fileprivate var leading = (height: 0.0, size: 1.0)
        fileprivate let steps = UndoManager()
        fileprivate var send: (TextEdit) -> Void = { _ in }

        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            if frame.maxY != top { setFrameOrigin(NSPoint(x: frame.minX, y: top - frame.height)) }
            superview?.needsDisplay = true
        }

        // Words only, however they looked where they come from.
        override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }
        override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
        // The panels of macOS do not know of `look`.
        override func changeColor(_ sender: Any?) {}
        override func changeFont(_ sender: Any?) {}
        override func changeAttributes(_ sender: Any?) {}

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, let canvas = superview as? EditCanvas else { return super.performKeyEquivalent(with: event) }
            switch event.charactersIgnoringModifiers {
            case "b": canvas.apply { $0.isBold.toggle() }
            case "i": canvas.apply { $0.isItalic.toggle() }
            case "u": canvas.apply { $0.isUnderlined.toggle() }
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }

        var words: [TextRun] {
            var runs: [TextRun] = []
            guard let storage = textStorage else { return runs }
            storage.enumerateAttribute(EditCanvas.look, in: NSRange(location: 0, length: storage.length)) { look, range, _ in
                let text = (storage.string as NSString).substring(with: range).replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{FFFC}", with: "").replacingOccurrences(of: "\t", with: " ")
                guard let style = look as? TextStyle ?? runs.last?.style ?? before.first?.style, !text.isEmpty else { return }
                if runs.last?.style == style { runs[runs.count - 1].text += text } else { runs.append(TextRun(text: text, style: style)) }
            }
            return runs
        }

        fileprivate var direction: TextBlock.Alignment {
            let style = (textStorage?.length ?? 0) > 0 ? textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) : typingAttributes[.paragraphStyle]
            return switch (style as? NSParagraphStyle)?.alignment {
            case .center: .center
            case .right: .right
            case .justified: .justified
            default: .left
            }
        }
    }

    private func write(in block: TextBlock, at point: NSPoint? = nil) {
        let writer = makeWriter()
        writer.block = block
        writer.backgroundColor = NSColor(cgColor: shade(of: block.frame)) ?? .white
        lay(writer, block.runs, alignment: block.alignment)
        writer.before = writer.words
        open(writer)
        if let point { writer.setSelectedRange(NSRange(location: writer.characterIndexForInsertion(at: writer.convert(point, from: self)), length: 0)) } else { writer.selectAll(nil) }
        tell()
    }

    /// New text, looking like what stands nearest to it.
    private func begin(at share: CGPoint) {
        let near = blocks.filter { !$0.isLocked && $0.angle == 0 && !$0.runs.isEmpty }.min { abs($0.frame.midY - share.y) < abs($1.frame.midY - share.y) }
        let model = near?.runs.max { $0.text.count < $1.text.count }?.style
        let style = TextStyle(font: model?.font ?? "Times New Roman", size: min(max(model?.size ?? 12, 6), 24), ink: model?.ink ?? [0])
        let writer = makeWriter(), height = max(1, version?.size.height ?? 842)
        // The line runs through where one clicked.
        writer.corner = CGPoint(x: share.x, y: min(1, share.y + style.size * 0.6 / height))
        writer.width = max(0.1, 0.94 - share.x)
        writer.drawsBackground = false
        writer.before = [TextRun(text: "", style: style)]
        lay(writer, writer.before)
        open(writer)
        tell()
    }

    private func makeWriter() -> Writer {
        let storage = NSTextStorage(), manager = NSLayoutManager(), container = NSTextContainer(size: NSSize(width: 100, height: 1e6))
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        let writer = Writer(frame: .zero, textContainer: container)
        // The page is white in the dark look too.
        writer.appearance = NSAppearance(named: .aqua)
        writer.insertionPointColor = .black
        writer.isRichText = true
        writer.usesFontPanel = false
        writer.importsGraphics = false
        writer.allowsUndo = true
        writer.isVerticallyResizable = true
        writer.isHorizontallyResizable = false
        writer.isAutomaticQuoteSubstitutionEnabled = false
        writer.isAutomaticDashSubstitutionEnabled = false
        writer.isAutomaticTextReplacementEnabled = false
        writer.isAutomaticSpellingCorrectionEnabled = false
        writer.isAutomaticLinkDetectionEnabled = false
        writer.isContinuousSpellCheckingEnabled = false
        writer.smartInsertDeleteEnabled = false
        writer.setAccessibilityLabel(String(localized: "Text of the page", bundle: AppLocale.bundle))
        let send = onEdit
        writer.send = { send($0) }
        return writer
    }

    private func open(_ writer: Writer) {
        self.writer = writer
        writer.delegate = self
        addSubview(writer)
        window?.makeFirstResponder(writer)
        needsDisplay = true
    }

    private func attributes(_ style: TextStyle, _ paragraph: NSParagraphStyle) -> [NSAttributedString.Key: Any] {
        let size = style.size * scale
        var result: [NSAttributedString.Key: Any] = [Self.look: style, .font: NSFont(name: style.face.name, size: size) ?? .systemFont(ofSize: size), .foregroundColor: NSColor(cgColor: style.color) ?? .black, .paragraphStyle: paragraph]
        if style.isUnderlined { result[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if style.rise != 0 { result[.baselineOffset] = style.rise * scale }
        return result
    }

    /// The lines as close as on the page, unless larger letters need more.
    private static func space(_ paragraph: NSMutableParagraphStyle, for size: Double, _ leading: (height: Double, size: Double)) {
        let height = leading.height * max(1, size / max(1, leading.size))
        (paragraph.minimumLineHeight, paragraph.maximumLineHeight) = (height, height)
    }

    /// Over the paragraph, its first line on the line that is there.
    private func lay(_ writer: Writer, _ runs: [TextRun], alignment: TextBlock.Alignment? = nil) {
        let scale = scale, first = runs.first?.style ?? writer.before.first?.style ?? TextStyle(), alignment = alignment ?? writer.direction
        let size = runs.first { !$0.text.allSatisfy(\.isWhitespace) }?.style.size ?? first.size
        let paragraph = NSMutableParagraphStyle(), leading = (writer.block.map { max($0.leading, size) } ?? size * 1.2) * scale
        paragraph.alignment = switch alignment {
        case .left: .left
        case .center: .center
        case .right: .right
        case .justified: .justified
        }
        writer.leading = (leading, size)
        Self.space(paragraph, for: runs.map(\.style.size).max() ?? size, writer.leading)
        let font = NSFont(name: first.face.name, size: size * scale) ?? .systemFont(ofSize: size * scale), line = leading
        var frame = NSRect.zero, base = 0.0
        if let block = writer.block {
            let room = place(block.room), own = place(block.frame)
            if block.angle == 0 {
                paragraph.firstLineHeadIndent = max(0, block.indent * scale)
                paragraph.headIndent = max(0, -block.indent * scale)
                // A hair wider: letters on the screen are not quite as wide.
                frame = NSRect(x: min(room.minX, own.minX), y: 0, width: max(room.maxX, own.maxX) - min(room.minX, own.minX) + 2 * scale, height: line)
            } else {
                // One writes upright, over the middle of it.
                let isSideways = abs(sin(block.angle * .pi / 180)) > 0.7, width = max(isSideways ? own.height : own.width, 60 * scale)
                frame = NSRect(x: own.midX - width / 2, y: 0, width: width, height: line)
            }
            base = block.angle == 0 ? own.maxY - size * 0.78 * scale : own.midY
        } else {
            let corner = place(writer.corner)
            frame = NSRect(x: corner.x, y: 0, width: writer.width * paper.width, height: line)
            base = corner.y - size * 0.9 * scale
        }
        writer.top = (base + line + font.descender).rounded()
        frame.origin.y = writer.top - frame.height
        writer.minSize = NSSize(width: frame.width, height: line)
        writer.maxSize = NSSize(width: frame.width, height: 1e6)
        let chosen = writer.selectedRange()
        writer.frame = frame
        writer.textStorage?.setAttributedString(runs.filter { !$0.text.isEmpty }.reduce(into: NSMutableAttributedString()) { $0.append(NSAttributedString(string: $1.text, attributes: attributes($1.style, paragraph))) })
        if NSMaxRange(chosen) <= writer.textStorage?.length ?? 0 { writer.setSelectedRange(chosen) }
        if runs.allSatisfy(\.text.isEmpty) { writer.typingAttributes = attributes(first, paragraph) }
        writer.sizeToFit()
        needsDisplay = true
    }

    /// Puts what was written on the page, if it is something else now.
    func commit() {
        guard let writer, sent == nil else { return }
        let words = writer.words, isEmpty = words.allSatisfy { $0.text.allSatisfy(\.isWhitespace) }
        let isSame = writer.block.map { words == writer.before && writer.direction == $0.alignment } ?? isEmpty
        guard !isSame, version != nil else { return close() }
        writer.isEditable = false
        writer.isSelectable = false
        send(TextEdit(page: 1, block: writer.block?.id, before: writer.block?.text ?? "", runs: isEmpty ? [] : words, alignment: writer.direction,
                      shift: writer.block == nil ? writer.corner : .zero, width: writer.width), by: writer.send)
        onDraft(false)
        onStyle(nil, .left)
    }

    private func send(_ edit: TextEdit, by way: ((TextEdit) -> Void)? = nil) {
        guard let version else { return }
        sent = (version.id, image)
        hovered = nil
        (way ?? onEdit)(edit)
    }

    private func close() {
        guard let writer else { return }
        self.writer = nil
        writer.delegate = nil
        let hadKeys = window?.firstResponder === writer
        writer.removeFromSuperview()
        if hadKeys { window?.makeFirstResponder(self) }
        needsDisplay = true
        onDraft(false)
        onStyle(nil, .left)
    }

    // MARK: - How it looks

    /// Changes the chosen words, or all of them when none are.
    func apply(_ change: (inout TextStyle) -> Void) {
        guard let writer, sent == nil, let storage = writer.textStorage else { return }
        let range = writer.selectedRange().length > 0 ? writer.selectedRange() : NSRange(location: 0, length: storage.length)
        // Everything takes the look the first of it gets, as in Word.
        var typed = writer.typingAttributes[Self.look] as? TextStyle ?? writer.before.first?.style ?? TextStyle()
        if range.length > 0 { typed = storage.attribute(Self.look, at: range.location, effectiveRange: nil) as? TextStyle ?? typed }
        let old = typed
        change(&typed)
        func changed(_ style: TextStyle) -> TextStyle {
            var new = style
            if typed.font != old.font { new.font = typed.font }
            if typed.size != old.size { new.size = typed.size }
            if typed.isBold != old.isBold { new.isBold = typed.isBold }
            if typed.isItalic != old.isItalic { new.isItalic = typed.isItalic }
            if typed.isUnderlined != old.isUnderlined { new.isUnderlined = typed.isUnderlined }
            if typed.ink != old.ink { (new.ink, new.paint) = (typed.ink, nil) }
            return new
        }
        let paragraph = writer.typingAttributes[.paragraphStyle] as? NSParagraphStyle ?? .default
        if range.length > 0, writer.shouldChangeText(in: NSRange(location: 0, length: storage.length), replacementString: nil) {
            var looks: [(NSRange, TextStyle)] = []
            storage.enumerateAttribute(Self.look, in: range) { look, range, _ in looks.append((range, look as? TextStyle ?? old)) }
            storage.beginEditing()
            for (range, look) in looks { storage.setAttributes(attributes(changed(look), storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle ?? paragraph), range: range) }
            spaced(storage, writer)
            storage.endEditing()
            writer.didChangeText()
        }
        writer.typingAttributes = attributes(typed, storage.length > 0 ? storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle ?? paragraph : paragraph)
        tell()
    }

    private func spaced(_ storage: NSTextStorage, _ writer: Writer) {
        guard let paragraph = (storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
        Self.space(paragraph, for: writer.words.map(\.style.size).max() ?? 0, writer.leading)
        storage.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: storage.length))
    }

    func align(_ alignment: TextBlock.Alignment) {
        guard let writer, sent == nil, let storage = writer.textStorage else { return }
        let whole = NSRange(location: 0, length: storage.length)
        let new = (writer.typingAttributes[.paragraphStyle] as? NSParagraphStyle ?? .default).mutableCopy() as! NSMutableParagraphStyle
        new.alignment = switch alignment {
        case .left: .left
        case .center: .center
        case .right: .right
        case .justified: .justified
        }
        if whole.length > 0, writer.shouldChangeText(in: whole, replacementString: nil) {
            storage.addAttribute(.paragraphStyle, value: new, range: whole)
            writer.didChangeText()
        }
        writer.typingAttributes[.paragraphStyle] = new
        tell()
    }

    func deleteParagraph() {
        guard let writer, sent == nil else { return }
        writer.string = ""
        commit()
    }

    private func tell() {
        guard let writer, sent == nil else { return }
        let range = writer.selectedRange(), storage = writer.textStorage
        let look = range.length > 0 && range.location < storage?.length ?? 0 ? storage?.attribute(Self.look, at: range.location, effectiveRange: nil) : writer.typingAttributes[Self.look]
        onStyle(look as? TextStyle ?? writer.before.first?.style, writer.direction)
    }

    // MARK: - NSTextViewDelegate

    func undoManager(for view: NSTextView) -> UndoManager? { writer?.steps }
    func textViewDidChangeSelection(_ notification: Notification) { tell() }

    func textDidChange(_ notification: Notification) {
        guard let writer else { return }
        onDraft(writer.block == nil ? !writer.string.isEmpty : writer.words != writer.before || writer.direction != writer.block?.alignment)
        tell()
    }

    func textView(_ view: NSTextView, doCommandBy command: Selector) -> Bool {
        guard let writer else { return false }
        switch command {
        case #selector(NSResponder.insertTab(_:)): wish = .block((writer.block?.id ?? -1) + 1)
        case #selector(NSResponder.insertBacktab(_:)): wish = blocks.last { !$0.isLocked && $0.id < writer.block?.id ?? 0 }.map { .block($0.id) }
        case #selector(NSResponder.cancelOperation(_:)): break
        default: return false
        }
        commit()
        // Nothing had to change, so the page is ready at once.
        if isReady, let version, let key { show(version, key: key, isBusy: false, writesAnywhere: writesAnywhere) }
        return true
    }

    // MARK: - VoiceOver

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }

    override func accessibilityChildren() -> [Any]? {
        (writer.map { [$0] } ?? []) + blocks.filter { $0.id != writer?.block?.id }.map { block in
            PageElement(block.isLocked ? .staticText : .button, block.text, value: block.isLocked ? block.text : nil, at: place(block.frame), on: self) { [weak self] in
                guard let self, !block.isLocked else { return }
                commit()
                if isReady { write(in: block) } else { wish = .point(CGPoint(x: block.frame.midX, y: block.frame.midY)) }
            }
        }
    }
}
