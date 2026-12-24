import CoreGraphics
import Foundation

/// An image of the file and the largest size any page shows it at.
struct PlacedImage {
    let reference: String
    let stream: CGPDFStreamRef
    /// Pixels per inch where it is shown largest: the least it needs.
    var resolution: Double
    /// Part of the page it covers, where it covers most.
    var coverage: Double
    /// From 0.
    let firstPage: Int
}

/// Walks the pages' drawing commands to learn how large each image is shown.
/// Its pixel count alone does not say: a small logo may be a huge picture.
final class PlacedImages {
    private(set) var images: [String: PlacedImage] = [:]
    private let objects: PDFObjects
    private let document: CGPDFDocument

    init(in document: CGPDFDocument, objects: PDFObjects) {
        self.document = document
        self.objects = objects
        for (index, reference) in objects.pages.enumerated() {
            guard let page = document.page(at: index + 1) else { continue }
            let box = page.getBoxRect(.cropBox)
            let area = max(1, box.width * box.height)
            walk(CGPDFContentStreamCreateWithPage(page), objects.resources(ofPage: reference), .identity, area: area, page: index, depth: 0)
        }
    }

    private final class State {
        let owner: PlacedImages, stream: CGPDFContentStreamRef, resources: [String: Any], area: Double, page: Int, depth: Int
        var transforms: [CGAffineTransform]

        init(owner: PlacedImages, stream: CGPDFContentStreamRef, resources: [String: Any], transform: CGAffineTransform, area: Double, page: Int, depth: Int) {
            self.owner = owner
            self.stream = stream
            self.resources = resources
            self.area = area
            self.page = page
            self.depth = depth
            transforms = [transform]
        }

        static func from(_ info: UnsafeMutableRawPointer?) -> State { Unmanaged<State>.fromOpaque(info!).takeUnretainedValue() }
    }

    private func walk(_ stream: CGPDFContentStreamRef, _ resources: [String: Any], _ transform: CGAffineTransform, area: Double, page: Int, depth: Int) {
        guard let table = CGPDFOperatorTableCreate() else { return }
        defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            let state = State.from(info)
            state.transforms.append(state.transforms[state.transforms.count - 1])
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            let state = State.from(info)
            if state.transforms.count > 1 { state.transforms.removeLast() }
        }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            var numbers = [CGFloat](repeating: 0, count: 6)
            for index in (0..<6).reversed() { guard CGPDFScannerPopNumber(scanner, &numbers[index]) else { return } }
            let state = State.from(info), last = state.transforms.count - 1
            state.transforms[last] = CGAffineTransform(a: numbers[0], b: numbers[1], c: numbers[2], d: numbers[3],
                                                       tx: numbers[4], ty: numbers[5]).concatenating(state.transforms[last])
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            var name: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &name), let name else { return }
            State.from(info).owner.draw(name, State.from(info))
        }
        let state = State(owner: self, stream: stream, resources: resources, transform: transform, area: area, page: page, depth: depth)
        withExtendedLifetime(state) {
            let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(state).toOpaque())
            CGPDFScannerScan(scanner)
            CGPDFScannerRelease(scanner)
        }
        CGPDFContentStreamRelease(stream)
    }

    private func draw(_ name: UnsafePointer<CChar>, _ state: State) {
        var stream: CGPDFStreamRef?
        guard let object = CGPDFContentStreamGetResource(state.stream, "XObject", name),
              CGPDFObjectGetValue(object, .stream, &stream), let stream,
              let reference = objects.dictionary(state.resources["/XObject"])?["/" + String(cString: name)] as? String,
              let dictionary = objects.dictionary(reference) else { return }
        let transform = state.transforms[state.transforms.count - 1]

        if dictionary["/Subtype"] as? String == "/Image" {
            let width = hypot(transform.a, transform.b), height = hypot(transform.c, transform.d)
            guard width > 0, height > 0, let across = dictionary["/Width"] as? Int, let down = dictionary["/Height"] as? Int else { return }
            let resolution = min(Double(across) / width, Double(down) / height) * 72
            let coverage = width * height / state.area
            if var known = images[reference] {
                known.resolution = min(known.resolution, resolution)
                known.coverage = max(known.coverage, coverage)
                images[reference] = known
            } else {
                images[reference] = PlacedImage(reference: reference, stream: stream, resolution: resolution, coverage: coverage, firstPage: state.page)
            }
        } else if state.depth < 8, let form = CGPDFStreamGetDictionary(stream) {
            var matrix = CGAffineTransform.identity
            if let numbers = objects.value(dictionary["/Matrix"]) as? [NSNumber], numbers.count == 6 {
                let n = numbers.map(\.doubleValue)
                matrix = CGAffineTransform(a: n[0], b: n[1], c: n[2], d: n[3], tx: n[4], ty: n[5])
            }
            var resources: CGPDFDictionaryRef?
            CGPDFDictionaryGetDictionary(form, "Resources", &resources)
            walk(CGPDFContentStreamCreateWithStream(stream, resources ?? form, state.stream),
                 objects.dictionary(dictionary["/Resources"]) ?? state.resources, matrix.concatenating(transform), area: state.area, page: state.page, depth: state.depth + 1)
        }
    }
}
