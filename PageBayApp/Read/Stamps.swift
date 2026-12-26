import AppKit
import Observation
import PageBayCore
import SwiftUI

/// What the stamp in hand leaves on a page.
struct StampChoice: Equatable {
    var words = ""
    var below = ""
    var ink = Self.red
    var picture: String?

    static let red = [0.76, 0.13, 0.13], green = [0.09, 0.45, 0.24], blue = [0.13, 0.29, 0.62]

    /// The words offices ask for, in the language of the app.
    @MainActor static var usual: [StampChoice] {
        let bundle = AppLocale.bundle
        return [
            StampChoice(words: String(localized: "APPROVED", bundle: bundle), ink: green), StampChoice(words: String(localized: "RECEIVED", bundle: bundle), ink: blue), StampChoice(words: String(localized: "PAID", bundle: bundle), ink: green),
            StampChoice(words: String(localized: "URGENT", bundle: bundle)), StampChoice(words: String(localized: "CONFIDENTIAL", bundle: bundle)), StampChoice(words: String(localized: "DRAFT", bundle: bundle), ink: blue),
            StampChoice(words: String(localized: "COPY", bundle: bundle), ink: blue), StampChoice(words: String(localized: "CANCELLED", bundle: bundle)),
        ]
    }

    @MainActor static var today: String { Date.now.formatted(Date.FormatStyle(date: .numeric, time: .omitted, locale: AppLocale.selected.locale)) }

    /// As large as such a stamp is on paper, with its middle at the point.
    func note(page: Int, turn: Int, near point: CGPoint, image: (Note) -> CGImage?) -> Note? {
        var note = Note(page: page, kind: .stamp(below: below), turn: turn, ink: ink, words: words), size: CGSize
        if let picture {
            (note.kind, note.words) = (.picture(path: picture), "")
            guard let image = image(note) else { return nil }
            let width = min(170, 90 * Double(image.width) / Double(max(1, image.height)))
            size = CGSize(width: width, height: width * Double(image.height) / Double(max(1, image.width)))
        } else {
            let height = below.isEmpty ? 34.0 : 44.0
            size = CGSize(width: height * NotePainter.shape(ofStamp: words, below: below), height: height)
        }
        if turn % 180 != 0 { size = CGSize(width: size.height, height: size.width) }
        note.frame = CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height)
        return note
    }
}

/// Signatures the user has made, kept on this Mac for the next time.
@MainActor
@Observable
final class SignatureBox {
    static let shared = SignatureBox(folder: SettingsStore.shared.folder.appendingPathComponent("signatures"))

    private(set) var files: [URL] = []
    private let folder: URL

    init(folder: URL) {
        self.folder = folder
        read()
    }

    private func read() {
        files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "png" }.map { folder.appendingPathComponent($0.lastPathComponent) }
            .sorted { ((try? $0.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast) }
    }

    /// Only the user may read it: it is their hand.
    @discardableResult
    func keep(_ image: CGImage) -> URL? {
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return nil }
        let file = folder.appendingPathComponent(UUID().uuidString + ".png"), files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard files.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return nil }
        read()
        return file
    }

    func forget(_ file: URL) {
        guard file.deletingLastPathComponent().path == folder.path else { return }
        try? FileManager.default.removeItem(at: file)
        read()
    }

    func holds(_ path: String) -> Bool { files.contains { $0.path == path } }
}
