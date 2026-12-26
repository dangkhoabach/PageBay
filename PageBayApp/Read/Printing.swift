import AppKit
import PDFKit

/// The document in front, on paper: always what one sees, with or without the
/// notes.
@MainActor
enum Printing {
    static func operation(for paper: Reading.Paper, withNotes: Bool, info: NSPrintInfo) -> NSPrintOperation? {
        info.isVerticallyCentered = true
        info.isHorizontallyCentered = true
        if !withNotes { return bare(paper)?.printOperation(for: info, scalingMode: .pageScaleDownToFit, autoRotate: true) }
        let operation = paper.document.printOperation(for: info, scalingMode: .pageScaleDownToFit, autoRotate: true)
        return operation
    }

    /// The document as it came, without what others noted on it either: it is
    /// drawn page by page after this, so it needs a copy of its own.
    private static func bare(_ paper: Reading.Paper) -> PDFDocument? {
        guard let document = PDFDocument(url: URL(fileURLWithPath: paper.source.path)), !document.isLocked || document.unlock(withPassword: paper.source.password ?? "") else { return nil }
        for page in (0..<document.pageCount).compactMap(document.page) { for note in page.annotations where note.type != "Widget" { note.shouldPrint = false } }
        return document
    }

    static func print(_ paper: Reading.Paper, name: String, withNotes: Bool = true) {
        guard paper.document.allowsPrinting else { return NSSound.beep() }
        guard let operation = operation(for: paper, withNotes: withNotes, info: NSPrintInfo.shared.copy() as! NSPrintInfo) else { return }
        operation.jobTitle = name
        operation.printPanel.options.insert([.showsPaperSize, .showsOrientation, .showsScaling, .showsPageRange, .showsPreview, .showsCopies])
        if let window = WindowPresenter.window { operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil) } else { operation.run() }
    }
}
