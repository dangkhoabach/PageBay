import AppKit
import SwiftUI

/// Brings the main window forward, or opens it anew after it was closed.
@MainActor
enum WindowPresenter {
    static let mainWindowID = "main"
    /// SwiftUI's own way to open the window, there before any window is.
    static var openWindow: OpenWindowAction?
    static weak var window: NSWindow?

    static func show() {
        if let window, window.isVisible || window.isMiniaturized {
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow?(id: mainWindowID)
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Lets the content run under a transparent title bar, as in the author's
/// other apps.
struct WindowSetup: NSViewRepresentable {
    final class Finder: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            WindowPresenter.window = window
            window.titlebarAppearsTransparent = true
            window.backgroundColor = Theme.windowColor
            window.styleMask.insert(.fullSizeContentView)
            #if DEBUG
            // Kept out of Stage Manager, which would make it a thumbnail.
            if Rehearsal.value("settings") != nil { window.collectionBehavior = [.stationary, .canJoinAllSpaces] }
            if let size = Rehearsal.value("size")?.split(separator: "x").compactMap({ Double($0) }), size.count == 2 {
                DispatchQueue.main.async { window.setContentSize(NSSize(width: size[0], height: size[1])) }
            }
            #endif
        }
    }

    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) {}
}
