import Foundation

public struct Settings: Codable, Equatable, Sendable {
    public enum Appearance: String, Codable, CaseIterable, Sendable { case system, light, dark }

    /// "en" or "vi"; nil follows the system.
    public var language: String?
    public var appearance = Appearance.system
    public var level = CompressionLevel.medium
    public var readingLanguages = ["vi-VT", "en-US"]
    public var fixTones = true
    public var paper = PaperSize.a4
    /// Points around a picture on its page.
    public var margin = 0.0
    /// How far pictures are made smaller on their way into a PDF, if at all.
    public var shrinksPictures = true
    public var pictureLevel = CompressionLevel.medium
    /// Whether a PDF made of pictures gets a text layer.
    public var readsPictures = true
    public var pictures = PictureExport()
    /// Where results go; nil puts them next to the original.
    public var folder: String?
    /// The original goes to the Trash once its result is in place.
    public var replacesOriginals = false
    public var marks = MarkSettings()
    public var watched: [WatchedFolder] = []

    public init() {}

    /// Keys an older version did not write keep their default, and so does a
    /// value a newer version wrote that this one does not know.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? values.decodeIfPresent(T.self, forKey: key)) ?? fallback }
        language = read(.language, language)
        appearance = read(.appearance, appearance)
        level = read(.level, level)
        readingLanguages = read(.readingLanguages, readingLanguages)
        fixTones = read(.fixTones, fixTones)
        paper = read(.paper, paper)
        margin = read(.margin, margin)
        shrinksPictures = read(.shrinksPictures, shrinksPictures)
        pictureLevel = read(.pictureLevel, pictureLevel)
        readsPictures = read(.readsPictures, readsPictures)
        pictures = read(.pictures, pictures)
        folder = read(.folder, folder)
        replacesOriginals = read(.replacesOriginals, replacesOriginals)
        marks = read(.marks, marks)
        watched = read(.watched, watched)
    }

    public static func load(from file: URL) -> Settings {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
    }

    public func save(to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: file, options: .atomic)
    }
}

/// What the page of marks is set to. Which of them are on is not kept: a
/// signature must not end up on the next document by itself.
public struct MarkSettings: Codable, Equatable, Sendable {
    public enum Pages: String, Codable, CaseIterable, Sendable { case shown, last, all }
    private enum CodingKeys: CodingKey { case numbers, hasLogo, words, logo, signature, signedPages }

    public var hasNumbers = false
    public var numbers = Mark.Numbers()
    public var hasWatermark = false
    /// A picture in place of the words.
    public var hasLogo = false
    public var words = Mark.Words(text: "")
    public var logo = Mark.Picture(path: "", width: 0.5, opacity: 0.15)
    public var hasSignature = false
    public var signature = Mark.Picture(path: "", center: CGPoint(x: 0.72, y: 0.2), width: 0.28, isCutOut: true)
    public var signedPages = Pages.shown

    public init() {}

    /// For a document of so many pages. `shown` is the page the user has in
    /// front, nil for another document than that one.
    public func marks(for count: Int, shown: Int?) -> [Mark] {
        var marks: [Mark] = []
        if hasWatermark {
            if hasLogo { if !logo.path.isEmpty { marks.append(.picture(logo)) } } else if !words.text.trimmingCharacters(in: .whitespaces).isEmpty { marks.append(.words(words)) }
        }
        if hasNumbers, count > numbers.skipped { marks.append(.numbers(numbers)) }
        if hasSignature, !signature.path.isEmpty {
            var signature = signature
            signature.pages = switch signedPages {
            case .shown: shown.map { [$0] } ?? []
            case .last: [count]
            case .all: nil
            }
            if signature.pages != [] { marks.append(.picture(signature)) }
        }
        return marks
    }
}

/// A folder whose new PDFs are worked on by themselves.
public struct WatchedFolder: Codable, Equatable, Identifiable, Sendable {
    /// Where the results go, inside the folder. What is in there is left alone.
    public static let results = "PageBay"

    public var id = UUID()
    public var path: String
    public var isOn = true
    public var reads = true
    public var level: CompressionLevel?
    public var archives = false

    public init(path: String) { self.path = path }
}
