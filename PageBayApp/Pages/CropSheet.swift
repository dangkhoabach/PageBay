import PageBayCore
import SwiftUI

/// Cuts the margins of the chosen pages, all by the same frame.
struct CropSheet: View {
    let table: PageTable
    @State private var box = CGRect(x: 0, y: 0, width: 1, height: 1)
    @State private var image: CGImage?
    @State private var number = 0
    @State private var isLooking = false
    @State private var isForAll = false
    @Environment(\.dismiss) private var dismiss

    private static let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
    private var chosen: [PageTable.Page] { table.chosen.filter { $0.blank == nil } }
    private var page: PageTable.Page? { chosen.indices.contains(number) ? chosen[number] : nil }
    /// The pages the frame is for.
    private var meant: [PageTable.Page] { isForAll ? table.pages.filter { $0.blank == nil } : chosen }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Cut the margins").font(.system(size: 17, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text("Pull the edges of the frame. What lies outside is hidden, not deleted: to take it out for good, use the page Black out.").font(.system(size: 12.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            ZStack {
                if let image { CropFrame(image: image, box: $box) } else { ProgressView().controlSize(.small) }
            }
            .frame(maxWidth: .infinity).frame(height: 400)
            HStack(spacing: 10) {
                Button("Cut to What Is on the Pages") { Task { await look() } }.sideButton().disabled(isLooking)
                Button("Whole Page") { box = Self.whole }.sideButton().disabled(box == Self.whole)
                if isLooking { ProgressView().controlSize(.small) }
                Spacer()
                if chosen.count > 1 {
                    Button("Page Before", systemImage: "chevron.left") { number -= 1 }.disabled(number == 0)
                    Text("\(number + 1) of \(chosen.count)").monospacedDigit().font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).fixedSize()
                    Button("Next Page", systemImage: "chevron.right") { number += 1 }.disabled(number + 1 >= chosen.count)
                }
            }
            .labelStyle(.iconOnly)
            HStack {
                if chosen.count < table.pages.count { Toggle("On every page of the table", isOn: $isForAll).toggleStyle(.checkbox).font(.system(size: 13)) }
                Spacer()
                Button("Cancel") { dismiss() }.sideButton().keyboardShortcut(.cancelAction)
                MainButton(meant.count > 1 ? "Cut \(meant.count) Pages" : "Cut the Page") {
                    table.crop(Set(meant.map(\.id)), to: box)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .foregroundStyle(Theme.text)
        .padding(22)
        .frame(width: 560)
        .background(Theme.card)
        .onAppear { if let crop = chosen.first?.crop { box = crop } }
        .task(id: number) {
            guard let page, let file = table.file(of: page) else { return }
            image = await Thumbnails.shared.picture(of: file.source, page: page.number, size: 960)
        }
    }

    /// A frame around all that is printed on any of the pages.
    private func look() async {
        isLooking = true
        defer { isLooking = false }
        var found: CGRect?
        // Enough to know the margins of a long document by.
        let pages = meant, step = max(1, pages.count / 150)
        for index in stride(from: 0, to: pages.count, by: step) {
            guard let file = table.file(of: pages[index]), let image = await Thumbnails.shared.picture(of: file.source, page: pages[index].number, size: 420) else { continue }
            if let printed = await Task.detached(operation: { Self.printed(on: image) }).value { found = found.map { $0.union(printed) } ?? printed }
        }
        guard let found else { return }
        box = found.insetBy(dx: -0.02, dy: -0.015).intersection(Self.whole)
    }

    /// Where a page differs from its paper, but for lone specks.
    nonisolated static func printed(on image: CGImage) -> CGRect? {
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var counts = [Int](repeating: 0, count: 256)
        for index in 0..<width * height { counts[Int(pixels[index])] += 1 }
        // The paper is what there is most of.
        let paper = counts.indices.max { counts[$0] < counts[$1] } ?? 255, dark = max(0, paper - 40)
        var rows = [Int](repeating: 0, count: height), columns = [Int](repeating: 0, count: width)
        for y in 0..<height { for x in 0..<width where Int(pixels[y * width + x]) < dark { (rows[y], columns[x]) = (rows[y] + 1, columns[x] + 1) } }
        guard let top = rows.firstIndex(where: { $0 > 1 }), let bottom = rows.lastIndex(where: { $0 > 1 }), let left = columns.firstIndex(where: { $0 > 1 }), let right = columns.lastIndex(where: { $0 > 1 }), right > left, bottom > top else { return nil }
        return CGRect(x: Double(left) / Double(width), y: 1 - Double(bottom + 1) / Double(height), width: Double(right + 1 - left) / Double(width), height: Double(bottom + 1 - top) / Double(height))
    }
}

/// A page with a frame on it to be pulled at its edges, its corners or whole.
private struct CropFrame: View {
    let image: CGImage
    @Binding var box: CGRect
    /// The frame as it was when the pointer went down, and which edges move.
    @State private var grip: (box: CGRect, left: Bool, right: Bool, top: Bool, bottom: Bool)?

    var body: some View {
        Image(decorative: image, scale: 1).resizable().scaledToFit()
            .overlay {
                GeometryReader { space in
                    let size = space.size, frame = CGRect(x: box.minX * size.width, y: (1 - box.maxY) * size.height, width: box.width * size.width, height: box.height * size.height)
                    ZStack(alignment: .topLeading) {
                        Path { $0.addRect(CGRect(origin: .zero, size: size)); $0.addRect(frame) }.fill(.black.opacity(0.45), style: FillStyle(eoFill: true))
                        Path { $0.addRect(frame) }.stroke(Color(red: 0.21, green: 0.33, blue: 0.54), lineWidth: 1.5)
                        ForEach(0..<8) { place in
                            let x: CGFloat = [0, 0.5, 1, 1, 1, 0.5, 0, 0][place], y: CGFloat = [0, 0, 0, 0.5, 1, 1, 1, 0.5][place]
                            Circle().fill(.white).overlay(Circle().strokeBorder(Color(red: 0.21, green: 0.33, blue: 0.54), lineWidth: 1.5)).frame(width: 10, height: 10)
                                .position(x: frame.minX + x * frame.width, y: frame.minY + y * frame.height)
                        }
                    }
                    .contentShape(Rectangle().inset(by: -10))
                    .gesture(DragGesture(minimumDistance: 0).onChanged { pull($0, frame, size) }.onEnded { _ in grip = nil })
                }
            }
            .border(.black.opacity(0.18), width: 0.5)
            .accessibilityElement().accessibilityLabel(Text("The frame that is left of the page"))
            .accessibilityAdjustableAction { box = $0 == .increment ? box.insetBy(dx: -0.01, dy: -0.01).intersection(CGRect(x: 0, y: 0, width: 1, height: 1)) : box.insetBy(dx: 0.01, dy: 0.01) }
    }

    private func pull(_ drag: DragGesture.Value, _ frame: CGRect, _ size: CGSize) {
        if grip == nil {
            let start = drag.startLocation, reach = 12.0
            var new = (box: box, left: abs(start.x - frame.minX) < reach, right: abs(start.x - frame.maxX) < reach, top: abs(start.y - frame.minY) < reach, bottom: abs(start.y - frame.maxY) < reach)
            // Inside, the whole frame moves.
            if !new.left, !new.right, !new.top, !new.bottom {
                guard frame.contains(start) else { return }
                new = (box, true, true, true, true)
            }
            grip = new
        }
        guard let grip else { return }
        let x = drag.translation.width / size.width, y = -drag.translation.height / size.height, old = grip.box
        if grip.left, grip.right, grip.top, grip.bottom {
            box.origin = CGPoint(x: min(max(0, old.minX + x), 1 - old.width), y: min(max(0, old.minY + y), 1 - old.height))
        } else {
            let left = grip.left ? min(max(0, old.minX + x), old.maxX - 0.08) : old.minX, right = grip.right ? max(min(1, old.maxX + x), old.minX + 0.08) : old.maxX
            let low = grip.bottom ? min(max(0, old.minY + y), old.maxY - 0.08) : old.minY, high = grip.top ? max(min(1, old.maxY + y), old.minY + 0.08) : old.maxY
            box = CGRect(x: left, y: low, width: right - left, height: high - low)
        }
    }
}
