import CoreGraphics
import Foundation
import ImageIO

/// The picture of a signature or a stamp, ready to be put on a page.
public enum MarkPicture {
    public static func open(_ path: String, isCutOut: Bool) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1600,
                                                                          kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil }
        return isCutOut ? cutOut(image) ?? image : image
    }

    /// Only the ink. The paper goes by its own colour, taken from around each
    /// spot, so that a photo with a shadow on it works too. A picture that is
    /// clear in places already stays as it is.
    static func cutOut(_ image: CGImage) -> CGImage? {
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        for index in stride(from: 3, to: width * height * 4, by: 97 * 4) where pixels[index] < 250 { return nil }

        // The paper in each part of the picture: brighter than nine tenths.
        let side = max(1, max(width, height) / 16), columns = (width + side - 1) / side, rows = (height + side - 1) / side
        func bright(_ counts: [Int]) -> Double {
            var left = counts.reduce(0, +) / 10
            for value in stride(from: 255, through: 1, by: -1) {
                left -= counts[value]
                if left < 0 { return Double(value) }
            }
            return 1
        }
        var paper = [[Double]](repeating: [1, 1, 1], count: columns * rows), all = [[Int]](repeating: Array(repeating: 0, count: 256), count: 3)
        for row in 0..<rows {
            for column in 0..<columns {
                var counts = [[Int]](repeating: Array(repeating: 0, count: 256), count: 3)
                for y in stride(from: row * side, to: min(height, (row + 1) * side), by: 2) {
                    for x in stride(from: column * side, to: min(width, (column + 1) * side), by: 2) {
                        for color in 0..<3 { counts[color][Int(pixels[(y * width + x) * 4 + color])] += 1 }
                    }
                }
                paper[row * columns + column] = counts.map(bright)
                for color in 0..<3 { for value in 0..<256 { all[color][value] += counts[color][value] } }
            }
        }
        // A part that is all ink takes the paper from its neighbours, and the
        // middle of something large and solid from the picture as a whole.
        let whole = all.map(bright)
        let known = paper
        for row in 0..<rows {
            for column in 0..<columns {
                for color in 0..<3 {
                    var best = whole[color] * 0.65
                    for y in max(0, row - 1)...min(rows - 1, row + 1) { for x in max(0, column - 1)...min(columns - 1, column + 1) { best = max(best, known[y * columns + x][color]) } }
                    paper[row * columns + column][color] = best
                }
            }
        }

        var top = height, bottom = -1, left = width, right = -1, inColumn = [Int](repeating: 0, count: width)
        for y in 0..<height {
            var inRow = 0
            let v = min(max((Double(y) + 0.5) / Double(side) - 0.5, 0), Double(rows - 1)), v0 = Int(v), v1 = min(rows - 1, v0 + 1), dv = v - Double(v0)
            for x in 0..<width {
                let u = min(max((Double(x) + 0.5) / Double(side) - 0.5, 0), Double(columns - 1)), u0 = Int(u), u1 = min(columns - 1, u0 + 1), du = u - Double(u0)
                let index = (y * width + x) * 4
                var share = (0.0, 0.0, 0.0), least = 1.0
                for color in 0..<3 {
                    let above = paper[v0 * columns + u0][color] * (1 - du) + paper[v0 * columns + u1][color] * du
                    let below = paper[v1 * columns + u0][color] * (1 - du) + paper[v1 * columns + u1][color] * du
                    let part = min(1, Double(pixels[index + color]) / max(1, above * (1 - dv) + below * dv))
                    if color == 0 { share.0 = part } else if color == 1 { share.1 = part } else { share.2 = part }
                    least = min(least, part)
                }
                let alpha = min(1, max(0, (1 - least - 0.12) / 0.28))
                // Written with the alpha already in it, as the picture wants.
                func ink(_ part: Double) -> UInt8 { UInt8(max(0, min(alpha, part - (1 - alpha))) * 255) }
                (pixels[index], pixels[index + 1], pixels[index + 2], pixels[index + 3]) = (ink(share.0), ink(share.1), ink(share.2), UInt8(alpha * 255))
                if alpha > 0.5 {
                    inRow += 1
                    inColumn[x] += 1
                }
            }
            if inRow > 1 { (top, bottom) = (min(top, y), y) }
        }
        for x in 0..<width where inColumn[x] > 1 { (left, right) = (min(left, x), x) }
        guard bottom >= top, right >= left, let whole = context.makeImage() else { return nil }
        return whole.cropping(to: CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1).insetBy(dx: -2, dy: -2).intersection(CGRect(x: 0, y: 0, width: width, height: height)))
    }
}
