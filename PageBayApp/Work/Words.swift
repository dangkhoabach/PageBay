import PageBayCore
import SwiftUI

/// What PageBay calls each kind of work, in the app's language.
extension WorkQueue.Kind {
    var symbol: String {
        switch self {
        case .join: "square.grid.2x2"
        case .split: "square.split.2x1"
        case .compress: "arrow.down.right.and.arrow.up.left"
        case .read: "text.viewfinder"
        case .fromPictures, .toPictures: "photo.on.rectangle"
        case .lock: "lock"
        case .unlock: "lock.open"
        case .clean: "person.crop.circle.badge.minus"
        case .describe: "info.circle"
        case .flatten: "pin"
        case .toText: "doc.plaintext"
        case .toWord: "doc.richtext"
        case .toExcel: "tablecells"
        case .toWeb: "globe"
        case .toMarkdown: "number"
        case .fill, .makeForm: "checklist"
        case .edit: "character.cursor.ibeam"
        case .mark: "seal"
        case .note: "note.text"
        case .redact: "eye.slash"
        case .sign: "signature"
        case .archive: "archivebox"
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .join: "Put pages together"
        case .split: "Split"
        case .compress: "Compress"
        case .read: "Read the text"
        case .fromPictures: "Pictures to PDF"
        case .toPictures: "PDF to pictures"
        case .lock: "Set a password"
        case .unlock: "Remove a password"
        case .clean: "Remove the details"
        case .describe: "Title and author"
        case .flatten: "Fix notes in place"
        case .toText: "Text to a file"
        case .toWord: "PDF to Word"
        case .toExcel: "PDF to Excel"
        case .toWeb: "PDF to a web page"
        case .toMarkdown: "PDF to Markdown"
        case .fill: "Fill in forms"
        case .makeForm: "Make a form"
        case .edit: "Edit text"
        case .mark: "Numbers and marks"
        case .note: "Notes and links"
        case .redact: "Black out"
        case .sign: "Digital signatures"
        case .archive: "PDF/A"
        }
    }

    /// Added in brackets to the original's name.
    @MainActor var note: String {
        let bundle = AppLocale.bundle
        return switch self {
        case .join: String(localized: "together", bundle: bundle, comment: "File name: Contract (together).pdf")
        case .split: String(localized: "parts", bundle: bundle, comment: "Folder name: Contract (parts)")
        case .compress: String(localized: "small", bundle: bundle, comment: "File name: Contract (small).pdf")
        case .read: String(localized: "searchable", bundle: bundle, comment: "File name: Contract (searchable).pdf")
        case .fromPictures: String(localized: "pages", bundle: bundle, comment: "File name: IMG_01 (pages).pdf")
        case .toPictures: String(localized: "pictures", bundle: bundle, comment: "Folder name: Contract (pictures)")
        case .lock: String(localized: "locked", bundle: bundle, comment: "File name: Contract (locked).pdf")
        case .unlock: String(localized: "unlocked", bundle: bundle, comment: "File name: Contract (unlocked).pdf")
        case .describe: String(localized: "described", bundle: bundle, comment: "File name: Contract (described).pdf")
        case .clean: String(localized: "clean", bundle: bundle, comment: "File name: Contract (clean).pdf")
        case .flatten: String(localized: "fixed", bundle: bundle, comment: "File name: Contract (fixed).pdf")
        case .toText: String(localized: "text", bundle: bundle, comment: "File name: Contract (text).txt")
        case .toWord: "Word"
        case .toExcel: "Excel"
        case .toWeb: "Web"
        case .toMarkdown: "Markdown"
        case .fill: String(localized: "filled in", bundle: bundle, comment: "File name: Contract (filled in).pdf")
        case .makeForm: String(localized: "form", bundle: bundle, comment: "File name: Contract (form).pdf")
        case .edit: String(localized: "edited", bundle: bundle, comment: "File name: Contract (edited).pdf")
        case .mark: String(localized: "marked", bundle: bundle, comment: "File name: Contract (marked).pdf")
        case .note: String(localized: "with notes", bundle: bundle, comment: "File name: Contract (with notes).pdf")
        case .redact: String(localized: "blacked out", bundle: bundle, comment: "File name: Contract (blacked out).pdf")
        case .sign: String(localized: "signed", bundle: bundle, comment: "File name: Contract (signed).pdf")
        case .archive: "PDF-A"
        }
    }
}

extension Failure.Code {
    var message: LocalizedStringKey { LocalizedStringKey(words.key) }

    /// What happened, and what to do about it.
    var words: LocalizedStringResource {
        switch self {
        case .notAPDF: "This is not a PDF, whatever its name says."
        case .unsupported: "There is nothing here this page can use. PageBay takes PDFs and pictures."
        case .damaged: "The file is damaged and could not be repaired. Ask for it again, or download it once more."
        case .needsPassword: "It needs a password before anything can be done with it."
        case .wrongPassword: "That is not the password of this file."
        case .unreadable: "The file is gone or may not be read. Check that its disk is connected."
        case .notAnImage: "This picture could not be opened."
        case .nothingSelected: "There is nothing to do: no page was chosen."
        case .badRange: "These pages are not in the document. Write them like 1-3, 7, 10-."
        case .passwordCharacters: "Use only letters without accents, digits and signs. Preview does not accept other passwords."
        case .cannotWrite: "The result could not be saved. Check that the disk has room and the folder may be changed."
        case .recogniserFailed: "macOS could not read the text this time. Try again in a minute."
        case .cannotSign: "This file cannot take a signature: it is damaged, has a password, or was closed to changes by its first signer."
        case .notACertificate: "There is no certificate for signing in this file."
        case .keyRefused: "The key of the certificate was not given, so nothing was signed."
        case .needsNewerSystem: "This macOS cannot open such a file for one app alone. Add it to Keychain Access, and the certificate appears in the list."
        case .toolFailed: "Something went wrong with this file. Nothing was changed."
        }
    }
}

extension CompressionLevel {
    var title: LocalizedStringKey {
        switch self {
        case .light: "Slight"
        case .medium: "Medium"
        case .strong: "Strong"
        case .blackAndWhite: "Black and white"
        }
    }

    var words: LocalizedStringKey {
        switch self {
        case .light: "Hard to tell from the original"
        case .medium: "Clear on a screen and on paper"
        case .strong: "Readable, pictures get softer"
        case .blackAndWhite: "For scans that are only text"
        }
    }
}

extension WorkQueue.Item {
    /// What came of it, once it is done.
    @MainActor var outcome: Text? {
        guard case .finished(let result) = state else { return nil }
        switch kind {
        case .compress:
            guard let sizes = result.compression, !result.files.isEmpty else { return Text("Nothing could get smaller, so no new file was made") }
            if case .compressToFit(let limit)? = steps.last, sizes.after > limit {
                return Text("\(sizes.after.asFileSize) is the least it comes to. Split it on the page Pages to stay under \(limit.asFileSize).")
            }
            return Text("\(sizes.before.asFileSize) → \(sizes.after.asFileSize), \((1 - Double(sizes.after) / Double(max(1, sizes.before))).formatted(.percent.precision(.fractionLength(0)))) lighter")
        case .read:
            guard let pages = result.recognition else { return nil }
            // Another step may have made one, in a watched folder.
            if pages.recognised == 0, !result.files.isEmpty { return Text("Every page had text already") }
            if pages.recognised == 0 {
                return pages.empty == 0 ? Text("Every page had text already, so no new file was made") : Text("No words were found, so no new file was made")
            }
            var text = Text("Read \(pages.recognised) pages")
            if pages.alreadyText > 0 { text = text + Text(verbatim: ", ") + Text("\(pages.alreadyText) had text already") }
            if pages.empty > 0 { text = text + Text(verbatim: ", ") + Text("\(pages.empty) had no words") }
            return text
        case .join, .fromPictures:
            return sources.count > 1 && kind == .join ? Text("\(pageCount) pages") + Text(verbatim: " ") + Text("from \(sources.count) files") : Text("\(pageCount) pages")
        case .split: return Text("\(result.count) files")
        case .toPictures: return Text("\(result.count) pictures")
        case .lock: return Text("Opens only with the password")
        case .unlock: return result.files.isEmpty ? Text("It had no password, so no new file was made") : Text("Opens without a password")
        case .clean: return Text("The details are gone")
        case .describe: return Text("The title and the author are written into the file")
        case .flatten: return Text("The notes are part of the pages now")
        case .toText: return result.files.isEmpty ? Text("No words were found, so no new file was made") : Text("The words of all pages")
        case .toWord, .toExcel, .toWeb, .toMarkdown:
            guard !result.files.isEmpty else { return Text("The pages are empty, so no new file was made") }
            return switch kind {
            case .toExcel: Text("Ready for Excel, Numbers and Google Sheets")
            case .toWeb: Text("Opens in every browser, with its pictures inside")
            case .toMarkdown: Text("Plain text with headings, lists and tables")
            default: Text("Ready for Word, Pages and Google Docs")
            }
        case .fill: return steps.count > 1 ? Text("Filled in, and the answers are part of the page") : Text("Filled in, and the boxes can still be changed")
        case .makeForm: return Text("Ready to be filled in, here and in other programs")
        case .edit: return Text("The new words are on the pages")
        case .mark: return Text("The marks are on the pages")
        case .note: return Text("Notes, links and outline are in the file")
        case .sign: return Text("Signed and checked")
        case .redact:
            let gone = Text("What was under the boxes is gone"), pictures = result.pictured ?? []
            guard !pictures.isEmpty else { return result.pictured == nil ? gone : gone + Text(verbatim: ", ") + Text("and the pages stay sharp") }
            return gone + Text(verbatim: ". ") + Text("Now a picture: page \(PageRanges.text(pictures).replacingOccurrences(of: ",", with: ", "))")
        case .archive: return isByItself && result.files.isEmpty ? nil : Text("Ready to be kept for years")
        }
    }

    /// Where the result is.
    @MainActor var place: Text? {
        guard case .finished(let result) = state, let file = result.files.first, let source = sources.first else { return nil }
        let original = URL(fileURLWithPath: source.path)
        if file.path == original.path { return Text("in place of the original, which is in the Trash") }
        if file.deletingLastPathComponent().path == original.deletingLastPathComponent().path { return Text("next to the original") }
        return Text("in the folder “\(FileManager.default.displayName(atPath: file.deletingLastPathComponent().path))”")
    }

    /// Seconds left at the pace so far; nil until there is a pace.
    var secondsLeft: Int? {
        guard case .working(let done, let total) = state, let started, done >= 4, total > done else { return nil }
        return Int((Date().timeIntervalSince(started) / Double(done) * Double(total - done)).rounded(.up))
    }
}

/// What people call the entries in which a PDF tells about itself.
enum DetailName: CaseIterable {
    case author, program, dates, title, keywords, metadata, other

    init(_ key: String) {
        self = switch key {
        case "Author": .author
        case "Creator", "Producer": .program
        case "CreationDate", "ModDate": .dates
        case "Title", "Subject": .title
        case "Keywords": .keywords
        case "Metadata": .metadata
        default: .other
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .author: "Author"
        case .program: "Program"
        case .dates: "Dates"
        case .title: "Title"
        case .keywords: "Keywords"
        case .metadata: "Hidden description"
        case .other: "Other details"
        }
    }
}
