import AppKit
import PageBayCore
import SwiftUI

/// A signature drawn with the pointer or typed in a flowing hand, kept for
/// the next time.
struct SignatureSheet: View {
    enum Way { case drawn, typed }

    let done: (URL) -> Void
    @State private var way = Way.drawn
    @State private var strokes: [SignatureInk.Stroke] = []
    @State private var name = ""
    @State private var font = SignatureInk.fonts[0]
    @State private var isBlue = true
    @State private var hasFailed = false
    @FocusState private var isTyping: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Make a signature").font(.system(size: 17, weight: .bold)).accessibilityAddTraits(.isHeader)
            HStack {
                Picker("How", selection: $way) {
                    Text("Draw").tag(Way.drawn)
                    Text("Type").tag(Way.typed)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Picker("Ink", selection: $isBlue) {
                    Text("Blue").tag(true)
                    Text("Black").tag(false)
                }
                .pickerStyle(.segmented).fixedSize()
            }
            Group {
                switch way {
                case .drawn: pad
                case .typed: typed
                }
            }
            .frame(width: 520, height: 210)
            Text(way == .drawn ? "Draw with the mouse or the trackpad, in one go or in several." : "Click the hand that suits you.").font(.system(size: 12.5)).foregroundStyle(Theme.muted)
            if hasFailed { Text(Failure.Code.cannotWrite.message).font(.system(size: 12.5)).foregroundStyle(Theme.danger) }
            HStack {
                if way == .drawn {
                    Button("Undo") { strokes.removeLast() }.sideButton().disabled(strokes.isEmpty).keyboardShortcut("z")
                    Button("Start Over") { strokes = [] }.sideButton().disabled(strokes.isEmpty)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.sideButton().keyboardShortcut(.cancelAction)
                MainButton("Keep and Use") {
                    guard let image = image, let file = SignatureBox.shared.keep(image) else { return hasFailed = true }
                    done(file)
                    dismiss()
                }
                .disabled(isEmpty).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .background(Theme.window)
        .onChange(of: way) { DispatchQueue.main.async { isTyping = way == .typed } }
    }

    private var ink: [Double] { isBlue ? [0.09, 0.2, 0.55] : [0.08, 0.08, 0.1] }
    private var isEmpty: Bool { way == .drawn ? strokes.isEmpty : name.allSatisfy(\.isWhitespace) }
    private var image: CGImage? { way == .drawn ? SignatureInk.picture(of: strokes, ink: ink) : SignatureInk.picture(of: name.trimmingCharacters(in: .whitespaces), font: font, ink: ink) }

    /// White in the dark look too: it will be on paper.
    private var pad: some View {
        Canvas { context, _ in
            context.withCGContext { SignatureInk.draw(strokes, ink: ink, in: $0) }
        }
        .background(alignment: .bottom) { Rectangle().fill(.gray.opacity(0.35)).frame(height: 1).padding(.horizontal, 40).padding(.bottom, 56) }
        .background(.white, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.strongLine))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local).onChanged { value in
            if value.translation == .zero || strokes.isEmpty { strokes.append([]) }
            strokes[strokes.count - 1].append(.init(place: value.location, time: value.time.timeIntervalSinceReferenceDate))
        })
        .accessibilityElement().accessibilityLabel(Text("Where the signature is drawn"))
    }

    private var typed: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Your name", text: $name).accessibilityLabel(Text("Your name")).fieldStyle().focused($isTyping)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(SignatureInk.fonts, id: \.self) { choice in
                    Button { font = choice } label: {
                        Group {
                            if let image = SignatureInk.picture(of: name.allSatisfy(\.isWhitespace) ? String(localized: "Your name", bundle: AppLocale.bundle) : name, font: choice, ink: ink) {
                                Image(decorative: image, scale: 1).resizable().scaledToFit().padding(10)
                            }
                        }
                        .frame(maxWidth: .infinity).frame(height: 74).background(.white, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(font == choice ? Theme.accentText : Theme.strongLine, lineWidth: font == choice ? 2 : 1))
                    }
                    .buttonStyle(.plain).accessibilityLabel(Text("Hand \(SignatureInk.fonts.firstIndex(of: choice)! + 1)")).accessibilityAddTraits(font == choice ? .isSelected : [])
                }
            }
        }
    }
}

/// How a signature looks, in the window and in the picture made of it.
enum SignatureInk {
    struct Point: Equatable { let place: CGPoint, time: TimeInterval }
    typealias Stroke = [Point]

    /// Flowing hands of macOS that know every Vietnamese letter.
    static let fonts = ["SnellRoundhand-Bold", "SavoyeLetPlain", "BrushScriptMT", "SignPainter-HouseScriptSemibold"]

    /// Like a pen: thinner where it was fast. From above to below, as the
    /// points of a view are.
    static func draw(_ strokes: [Stroke], ink: [Double], in context: CGContext) {
        context.setFillColor(red: ink[0], green: ink[1], blue: ink[2], alpha: 1)
        for stroke in strokes {
            guard let first = stroke.first else { continue }
            var width = 3.2, from = first.place
            func dot(_ place: CGPoint, _ width: Double) { context.fillEllipse(in: CGRect(x: place.x - width / 2, y: place.y - width / 2, width: width, height: width)) }
            guard stroke.count > 1 else {
                dot(first.place, 4)
                continue
            }
            // From the middle of one piece to the middle of the next, bent
            // around the point between them.
            for (index, point) in stroke.enumerated().dropFirst() {
                let before = stroke[index - 1], far = hypot(point.place.x - before.place.x, point.place.y - before.place.y)
                let speed = far / max(0.004, point.time - before.time), wanted = max(1.3, min(4, 4.2 - speed / 420))
                let next = width + (wanted - width) * 0.25
                let to = index == stroke.count - 1 ? point.place : CGPoint(x: (before.place.x + point.place.x) / 2, y: (before.place.y + point.place.y) / 2)
                let steps = max(1, Int((hypot(to.x - from.x, to.y - from.y) + far) / 0.5))
                for step in 0...steps {
                    let t = Double(step) / Double(steps), a = (1 - t) * (1 - t), b = 2 * t * (1 - t), c = t * t
                    dot(CGPoint(x: a * from.x + b * before.place.x + c * to.x, y: a * from.y + b * before.place.y + c * to.y), width + (next - width) * t)
                }
                (from, width) = (to, next)
            }
        }
    }

    static func picture(of strokes: [Stroke], ink: [Double]) -> CGImage? {
        let places = strokes.flatMap { $0.map(\.place) }
        guard let first = places.first else { return nil }
        let box = places.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }.insetBy(dx: -5, dy: -5)
        return picture(box.size) { context in
            context.translateBy(x: -box.minX, y: box.maxY)
            context.scaleBy(x: 1, y: -1)
            draw(strokes, ink: ink, in: context)
        }
    }

    static func picture(of name: String, font: String, ink: [Double]) -> CGImage? {
        let color = CGColor(srgbRed: ink[0], green: ink[1], blue: ink[2], alpha: 1)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: name, attributes: [.init(kCTFontAttributeName as String): CTFontCreateWithName(font as CFString, 60, nil), .init(kCTForegroundColorAttributeName as String): color]))
        let box = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds).insetBy(dx: -4, dy: -4)
        guard box.width > 8, box.height > 8 else { return nil }
        return picture(box.size) { context in
            context.textPosition = CGPoint(x: -box.minX, y: -box.minY)
            CTLineDraw(line, context)
        }
    }

    /// Clear around the ink, and sharp enough for print.
    private static func picture(_ size: CGSize, _ draw: (CGContext) -> Void) -> CGImage? {
        let scale = min(4, 1600 / max(size.width, size.height))
        guard let context = CGContext(data: nil, width: max(1, Int(size.width * scale)), height: max(1, Int(size.height * scale)), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        draw(context)
        return context.makeImage()
    }
}

/// Of one kept earlier.
struct KeptSignature: View {
    let file: URL
    @State private var image: CGImage?

    var body: some View {
        Group { if let image { Image(decorative: image, scale: 1).resizable().scaledToFit().padding(5) } else { Color.clear } }
            .task(id: file) { image = await Task.detached { MarkPicture.open(file.path, isCutOut: false) }.value }
    }
}
