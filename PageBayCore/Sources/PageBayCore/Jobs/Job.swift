import Foundation

/// One thing to do with one or more files. The app writes it as a line of
/// JSON to `pdfwork` and gets events back the same way.
public struct Job: Codable, Sendable {
    public enum Action: Codable, Equatable, Sendable {
        case inspect
        /// With a title for each source that is to have an entry of its own in
        /// the outline; a picture has none.
        case assemble(pages: [PagePick], titles: [String?] = [])
        /// One result per group of page numbers.
        case split(groups: [[Int]])
        case compress(CompressionLevel)
        /// Goes from the lightest level down until the result fits.
        case compressToFit(bytes: Int)
        case estimate(levels: [CompressionLevel])
        case recognise(languages: [String], fixTones: Bool)
        case picturesToPDF(paper: PaperSize, margin: Double)
        case pagesToPictures(PictureExport)
        case removePassword
        case lock(Lock)
        case clean(information: Bool, flatten: Bool)
        /// Gives the file these details about itself.
        case describe(About)
        case mark([Mark])
        /// With no languages, the pages that become pictures get no text; those
        /// that stay sharp keep theirs.
        case redact([Redaction], languages: [String], fixTones: Bool)
        /// Where some words stand, as boxes to black out.
        case find(String)
        case extractText
        case form
        /// What goes into each field, by its `id`.
        case fill([String: [String]])
        /// The boxes of the form, to make changes to.
        case boxes
        /// Puts in new boxes, changes those with the `id` of one that is
        /// there, and takes away others by theirs.
        case setBoxes([FormBox], removed: [String] = [])
        /// Where the paper wants to be filled in, on all pages or some.
        case suggestBoxes(pages: [Int]? = nil)
        /// The paragraphs of a page, from 1.
        case paragraphs(page: Int)
        case edit([TextEdit])
        /// Where some words stand in the paragraphs of the whole document.
        case occurrences(of: String, wholeWords: Bool)
        case signatures
        /// Everything but the signature itself: the app holds the key.
        case prepareSignature(SignatureRequest)
        /// The pictures of a page, from 1.
        case pictures(page: Int)
        case editPictures([PictureEdit])
        /// Pages without words are recognised on the way.
        case word(languages: [String], fixTones: Bool)
        case excel(languages: [String], fixTones: Bool)
        case web(languages: [String], fixTones: Bool)
        case markdown(languages: [String], fixTones: Bool)
        case archive
        /// The notes and links of the file, and its outline.
        case annotations
        case annotate(Annotations)
        /// An outline made from what looks like headings.
        case headings
    }

    public var id: UUID
    public var sources: [Source]
    public var action: Action

    public init(id: UUID = UUID(), sources: [Source], action: Action) {
        self.id = id
        self.sources = sources
        self.action = action
    }
}

public struct JobEvent: Codable, Sendable {
    public enum Kind: Codable, Equatable, Sendable {
        case progress(done: Int, total: Int)
        case finished(Outcome)
        case failed(Failure)
    }

    public var id: UUID
    public var kind: Kind

    public init(id: UUID, kind: Kind) {
        self.id = id
        self.kind = kind
    }
}

public struct SizeEstimate: Codable, Equatable, Sendable {
    public var level: CompressionLevel
    public var bytes: Int
    /// What the pictures of each page would come to, as in `Inspection.Page`.
    public var pictures: [Int]
    /// How many pictures were tried out.
    public var sample: Int
    public var isExact: Bool
}

public struct Outcome: Codable, Equatable, Sendable {
    /// Finished files in the job's folder, for the app to move into place.
    /// Empty when nothing had to change.
    public var files: [String] = []
    public var inspection: Inspection?
    public var compression: CompressionResult?
    public var estimates: [SizeEstimate]?
    public var recognition: RecognitionResult?
    public var found: [Redaction]?
    /// Pages with something blacked out that did not become pictures, from 1.
    public var keptSharp: [Int]?
    public var form: Form?
    public var boxes: [FormBox]?
    public var paragraphs: [TextBlock]?
    public var notes: [EditNote]?
    public var occurrences: [Occurrence]?
    public var signatures: [SignatureReport]?
    public var annotations: Annotations?
    public var pictures: [PictureBlock]?

    public init() {}
}
