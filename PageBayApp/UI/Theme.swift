import AppKit
import SwiftUI

/// PageBay's colours, light and dark, taken from the slate blue of its icon.
/// Text on each of them has a contrast of 4.5:1 or more.
enum Theme {
    static let windowColor = nsColor(light: 0xF8FAFB, dark: 0x121417)
    static let window = Color(nsColor: windowColor)
    static let sidebar = color(light: 0xEEF0F4, dark: 0x171A1F)
    static let card = color(light: 0xFFFFFF, dark: 0x1C1F24)
    /// A field, a tile or a tag on a card.
    static let well = color(light: 0xECEFF3, dark: 0x272A30)
    static let line = color(light: 0xDEE2E8, dark: 0x2C2F35)
    static let strongLine = color(light: 0xC4CAD4, dark: 0x3C4149)
    /// The empty part of a bar.
    static let track = color(light: 0xD8DDE4, dark: 0x32373E)

    static let text = color(light: 0x161B22, dark: 0xF3F4F6)
    static let secondaryText = color(light: 0x3D434D, dark: 0xC8CBD0)
    static let muted = color(light: 0x5A626C, dark: 0x9CA2AB)

    /// Fills only, under `onAccent` text.
    static let accent = color(light: 0x8FAEDC, dark: 0x8FAEDC)
    static let onAccent = color(light: 0x0B1A33, dark: 0x0B1A33)
    /// The accent as text, icons and outlines.
    static let accentText = color(light: 0x36558A, dark: 0xA9C1E8)
    /// An outline that says something, such as a page without text.
    static let outline = color(light: 0x6D8FC4, dark: 0x6D8FC4)
    /// Behind what is selected.
    static let selection = color(light: 0xE4EBF7, dark: 0x2B3240)

    static let good = color(light: 0x136B37, dark: 0x4ADE80)
    static let warning = color(light: 0x8F4408, dark: 0xFDBA4D)
    static let danger = color(light: 0xB3261E, dark: 0xFF8A8A)

    /// One for each file on the table, so that its pages can be told apart.
    static let files = [
        nsColor(light: 0x4C74B4, dark: 0x8FAEDC), nsColor(light: 0x2F8A67, dark: 0x7CC4A4), nsColor(light: 0xA9741A, dark: 0xE0B26B),
        nsColor(light: 0xB65C8A, dark: 0xD491B5), nsColor(light: 0x7A63B8, dark: 0xB6A5E6), nsColor(light: 0x2C8592, dark: 0x79C5CF),
    ]

    static func color(light: UInt32, dark: UInt32) -> Color { Color(nsColor: nsColor(light: light, dark: dark)) }

    static func nsColor(light: UInt32, dark: UInt32) -> NSColor {
        func make(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        let lightColor = make(light), darkColor = make(dark)
        return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? darkColor : lightColor }
    }
}

extension View {
    func card(radius: CGFloat = 16) -> some View {
        background(Theme.card, in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Theme.line))
    }

    /// A button beside the main one.
    @ViewBuilder
    func sideButton() -> some View {
        if #available(macOS 26, *) {
            buttonStyle(.glass).buttonBorderShape(.capsule).tint(nil as Color?)
        } else {
            buttonStyle(.bordered).tint(nil as Color?)
        }
    }

    /// A field on a card: macOS draws its own without an edge one can see.
    func fieldStyle(width: CGFloat? = nil) -> some View {
        textFieldStyle(.plain)
            .padding(.horizontal, 10)
            .frame(width: width, height: 30)
            .background(Theme.well, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.color(light: 0x858D99, dark: 0x6C737E)))
    }
}

/// The one main button of a page: Liquid Glass from macOS 26, the prominent
/// button before it. Written dark on the accent, where macOS would write in
/// white.
struct MainButton: View {
    let title: LocalizedStringKey
    var systemImage: String?
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    /// In a window that is behind, macOS takes the accent away, and dark
    /// text would be lost on the grey.
    @Environment(\.controlActiveState) private var windowState

    init(_ title: LocalizedStringKey, systemImage: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        if #available(macOS 26, *) {
            button.buttonStyle(.glassProminent).tint(Theme.accent).buttonBorderShape(.capsule)
        } else {
            button.buttonStyle(.borderedProminent).tint(Theme.accent)
        }
    }

    private var button: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage { Image(systemName: systemImage).accessibilityHidden(true) }
                Text(title).lineLimit(1)
            }
            .fontWeight(.semibold)
            .monospacedDigit()
            .foregroundStyle(!isEnabled ? Theme.text.opacity(0.32) : windowState == .inactive ? Theme.secondaryText : Theme.onAccent)
            .padding(.horizontal, 4)
        }
    }
}

/// How something is doing: always a symbol or words with the colour.
struct Badge: View {
    let text: LocalizedStringKey
    var systemImage: String?
    var color = Theme.secondaryText

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage).imageScale(.small).accessibilityHidden(true) }
            Text(text).lineLimit(1)
        }
        .font(.system(size: 11.5, weight: .semibold))
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .frame(height: 21)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
        .fixedSize()
    }
}

/// A sentence to be read before going on.
struct Notice: View {
    let text: LocalizedStringKey
    var button: (title: LocalizedStringKey, action: () -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.warning).accessibilityHidden(true)
            Text(text).foregroundStyle(Theme.text)
            Spacer(minLength: 0)
            if let button { Button(button.title, action: button.action).buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(Theme.accentText) }
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.warning.opacity(0.13), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Over a document that somebody signed, where a change is about to be made.
struct SignedNotice: View {
    var body: some View {
        Notice(text: "Any change breaks the digital signature. The original stays as it is; only the new file loses it.", button: ("Check It", { Navigation.shared.page = .sign }))
    }
}

/// The answer a page gives first, set large.
struct Headline: View {
    let figure: Text
    let words: LocalizedStringKey

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            figure.font(.system(size: 36, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(Theme.text).layoutPriority(1)
            Text(words).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.muted)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .contentTransition(.numericText())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Something in the title bar without the glass macOS 26 puts behind buttons.
struct PlainToolbarItem<Content: View>: ToolbarContent {
    let placement: ToolbarItemPlacement
    @ViewBuilder let content: Content

    var body: some ToolbarContent {
        if #available(macOS 26, *) {
            ToolbarItem(placement: placement) { content }.sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: placement) { content }
        }
    }
}

/// Pushes the buttons after it to the right end of the title bar.
struct ToolbarGap: ToolbarContent {
    var body: some ToolbarContent {
        if #available(macOS 26, *) {
            ToolbarSpacer(.flexible, placement: .primaryAction)
        } else {
            ToolbarItem(placement: .primaryAction) { Spacer() }
        }
    }
}

/// Keeps groups of toolbar buttons apart.
struct ToolbarBreak: ToolbarContent {
    var body: some ToolbarContent {
        if #available(macOS 26, *) { ToolbarSpacer(.fixed, placement: .primaryAction) }
    }
}
