import PageBayCore
import SwiftUI

/// What can be done with the picture that is chosen on the page.
struct PictureCard: View {
    let picture: PictureBlock
    /// Of the page, in points.
    let size: CGSize
    private let work = TextEditing.shared
    @State private var angle = 0.0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("The picture").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
            if picture.pixels.width > 0, picture.pixels.height > 0 {
                Text("\(Int(picture.pixels.width)) × \(Int(picture.pixels.height)) pixels, \(sharpness) to an inch").font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                tool("Turn left", "rotate.left") { $0.angle += 90 }
                tool("Turn right", "rotate.right") { $0.angle -= 90 }
                tool("Change left and right", "arrow.left.and.right.righttriangle.left.righttriangle.right") { $0.isFlipped.toggle() }
                Spacer(minLength: 0)
                TextField("Angle", value: $angle, format: .number.precision(.fractionLength(0...1)))
                    .multilineTextAlignment(.trailing).monospacedDigit().accessibilityLabel(Text("Angle")).fieldStyle(width: 58).help("Angle")
                    .onSubmit { if abs(angle - picture.placement.angle) > 0.05 { work.canvas?.hand.change { $0.angle = angle } } }
                Text(verbatim: "°").foregroundStyle(Theme.muted)
            }
            HStack(spacing: 8) {
                Button("To the Front") { work.canvas?.hand.change(order: .front) }.sideButton()
                Button("To the Back") { work.canvas?.hand.change(order: .back) }.sideButton()
            }
            HStack(spacing: 8) {
                Button("Replace…") { DispatchQueue.main.async { if let file = Panels.choosePicture().flatMap(work.keep) { work.canvas?.hand.change(file: file) } } }.sideButton()
                Button("Delete", role: .destructive) { work.canvas?.hand.remove() }.sideButton()
            }
            Text(picture.fillsPage ? "It fills the page: what stands over it stays where it is." : "Drag it, or pull a corner. With ⇧ it may change its shape, and turns in steps.").font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
        .disabled(work.isBusy)
        .padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
        .onAppear { angle = picture.placement.angle }
        .onChange(of: picture) { angle = picture.placement.angle }
    }

    /// Pixels to an inch of the page, whichever way it lies.
    private var sharpness: Int {
        let area = picture.placement.size.width * size.width * picture.placement.size.height * size.height
        return Int((picture.pixels.width * picture.pixels.height / max(area, 0.01)).squareRoot() * 72)
    }

    private func tool(_ title: LocalizedStringKey, _ symbol: String, _ change: @escaping (inout PicturePlacement) -> Void) -> some View {
        Button { work.canvas?.hand.change(change) } label: { Image(systemName: symbol).frame(width: 18) }.help(title).accessibilityLabel(Text(title))
    }
}
