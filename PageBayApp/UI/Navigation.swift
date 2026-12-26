import Observation
import PageBayCore
import SwiftUI

/// The pages of the window.
enum AppPage: String, CaseIterable, Identifiable {
    case read, pages, compress, text, word, pictures, form, edit, marks, blackOut, sign, protect, queue, watched, settings

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .read: "Read a PDF"
        case .pages: "Pages"
        case .compress: "Compress"
        case .text: "Text"
        case .word: "Word, Excel, web"
        case .pictures: "Pictures"
        case .form: "Forms"
        case .edit: "Edit text"
        case .marks: "Numbers and marks"
        case .blackOut: "Black out"
        case .watched: "Watched folders"
        case .sign: "Digital signatures"
        case .protect: "Protect and clean"
        case .queue: "Queue"
        case .settings: "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .read: "book"
        case .pages: "square.grid.2x2"
        case .compress: "arrow.down.right.and.arrow.up.left"
        case .text: "text.viewfinder"
        case .word: "doc.richtext"
        case .pictures: "photo.on.rectangle"
        case .form: "checklist"
        case .edit: "character.cursor.ibeam"
        case .marks: "seal"
        case .blackOut: "eye.slash"
        case .watched: "folder.badge.gearshape"
        case .sign: "signature"
        case .protect: "lock"
        case .queue: "list.bullet"
        case .settings: "gearshape"
        }
    }

    static let documents: [AppPage] = [.read, .pages, .edit, .form, .marks, .blackOut, .sign, .protect], changes: [AppPage] = [.compress, .text, .word, .pictures]
}

@MainActor
@Observable
final class Navigation {
    static let shared = Navigation()

    var page = AppPage.read
    /// On the page Pictures: from a PDF to pictures, not the other way.
    var takesPicturesOut = false
    /// The sheet of the page Pages that takes them apart is open.
    var isSplitting = false
    var isCropping = false

    /// Files opened, dropped or sent from Finder go where they are of use.
    func receive(_ urls: [URL]) {
        switch page {
        case .queue, .watched, .settings:
            page = .read
            receive(urls)
        case .pages:
            Task { await PageTable.shared.add(urls) }
        case .read, .compress, .text, .word, .form, .edit, .marks, .blackOut, .sign, .protect:
            let rest = FileShelf.shared.add(urls)
            // Only pictures: they can become a PDF first.
            if rest.count == urls.count, rest.contains(where: { !FileShelf.files(in: $0) { JobRunner.isPicture($0.path) }.isEmpty }) {
                receivePictures(rest)
            } else {
                FileShelf.shared.refuse(rest)
            }
        case .pictures:
            let rest = FileShelf.shared.add(urls)
            if rest.count < urls.count { takesPicturesOut = true }
            receivePictures(rest)
        }
    }

    private func receivePictures(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        page = .pictures
        takesPicturesOut = false
        Task { await PageTable.pictures.add(urls) }
    }
}
