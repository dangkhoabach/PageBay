import PDFKit

/// One page at a time over the whole screen.
@MainActor
enum Slides {
    private static var window: Window?

    static func show(_ paper: Reading.Paper, from page: Int, done: @escaping (Int) -> Void) {
        guard window == nil, let screen = WindowPresenter.window?.screen ?? .main else { return }
        let view = View(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.document = paper.document
        view.displayMode = .singlePage
        view.displaysPageBreaks = false
        view.backgroundColor = .black
        view.pageShadowsEnabled = false
        view.autoScales = true
        paper.document.page(at: page - 1).map(view.go)
        let new = Window(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        new.isReleasedWhenClosed = false
        new.level = .screenSaver
        new.backgroundColor = .black
        new.contentView = view
        window = new
        view.onEnd = {
            let page = view.currentPage.map { paper.document.index(for: $0) + 1 } ?? page
            NSApp.presentationOptions = []
            window?.orderOut(nil)
            window = nil
            WindowPresenter.show()
            done(page)
        }
        NSApp.presentationOptions = [.hideDock, .hideMenuBar]
        new.makeKeyAndOrderFront(nil)
        new.makeFirstResponder(view)
        NSCursor.setHiddenUntilMouseMoves(true)
    }

    private final class Window: NSWindow {
        override var canBecomeKey: Bool { true }
    }

    private final class View: PDFView {
        var onEnd: () -> Void = {}
        override func keyDown(with event: NSEvent) {
            switch event.specialKey {
            case .rightArrow, .downArrow, .pageDown, .carriageReturn: goToNextPage(nil)
            case .leftArrow, .upArrow, .pageUp, .delete, .backspace: goToPreviousPage(nil)
            case .home: goToFirstPage(nil)
            case .end: goToLastPage(nil)
            default:
                if event.keyCode == 53 || event.charactersIgnoringModifiers == "q" { onEnd() } else if event.charactersIgnoringModifiers == " " { event.modifierFlags.contains(.shift) ? goToPreviousPage(nil) : goToNextPage(nil) }
            }
        }
        override func mouseDown(with event: NSEvent) { goToNextPage(nil) }
        override func rightMouseDown(with event: NSEvent) { goToPreviousPage(nil) }
        override func menu(for event: NSEvent) -> NSMenu? { nil }
    }
}
