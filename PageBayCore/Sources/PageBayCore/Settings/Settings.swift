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
