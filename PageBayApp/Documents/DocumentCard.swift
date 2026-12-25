import PageBayCore
import SwiftUI

/// The first page of a file, small.
struct FirstPage: View {
    let source: Source
    var width = 44.0
    /// In place of the page of a file that does not open.
    var symbol: String?
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let symbol {
                Image(systemName: symbol).font(.system(size: width * 0.42)).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.well, in: RoundedRectangle(cornerRadius: 3))
            } else if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 3))
                    .background(RoundedRectangle(cornerRadius: 3).fill(.white).shadow(color: .black.opacity(0.2), radius: 2.5, y: 1.5))
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.black.opacity(0.18), lineWidth: 0.5))
            } else {
                SkeletonBlock(width: width, height: width * 1.414).skeleton()
            }
        }
        .frame(width: width, height: (width * 1.414).rounded())
        .accessibilityHidden(true)
        .task(id: symbol == nil ? source : nil) { if symbol == nil { image = await Thumbnails.shared.picture(of: source, page: 1, size: Int(width * 1.414 * 2)) } }
    }
}

/// One file of the shelf: what it is, what a page has to say about it, and
/// what came of the last work on it.
struct DocumentCard<Trailing: View, Content: View>: View {
    let entry: FileShelf.Entry
    let kinds: Set<WorkQueue.Kind>
    /// Where the page has nothing to show of the file's own pages.
    var isCompact = false
    @ViewBuilder let trailing: (Inspection) -> Trailing
    @ViewBuilder let content: (Inspection) -> Content
    private var shelf: FileShelf { .shared }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            FirstPage(source: entry.source, width: isCompact ? 27 : 44, symbol: symbol)
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: entry.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                            .lineLimit(1).truncationMode(.middle).help(entry.url.path)
                        facts.font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if let facts = entry.inspection { trailing(facts).layoutPriority(1) }
                    Button("Take off the list", systemImage: "xmark") { shelf.remove(entry.id) }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Theme.muted).help("Take off the list")
                }
                switch entry.state {
                case .reading: SkeletonBlock(height: 24).skeleton()
                case .ready(let facts): content(facts)
                case .locked(let isWrong): PasswordRow(isWrong: isWrong, typed: { shelf.type($0, for: entry.id) }) { shelf.unlock(entry.id, with: $0) }
                case .failed(let failure):
                    Label { Text(failure.code.message) } icon: { Image(systemName: "exclamationmark.octagon") }
                        .font(.system(size: 12.5)).foregroundStyle(Theme.danger)
                }
                if let item = WorkQueue.shared.latest(kinds, on: entry.url), !item.isOpen || item.kind != .read {
                    WorkLine(item: item)
                }
            }
        }
        .padding(isCompact ? .init(top: 9, leading: 12, bottom: 9, trailing: 15) : .init(top: 13, leading: 14, bottom: 14, trailing: 15))
        .card()
        .accessibilityElement(children: .contain)
    }

    private var symbol: String? {
        switch entry.state {
        case .locked: "lock"
        case .failed: "exclamationmark"
        case .reading, .ready: nil
        }
    }

    private var facts: Text {
        switch entry.state {
        case .reading: Text(verbatim: entry.size.asFileSize)
        case .ready(let facts): Text("\(facts.pages.count) pages") + Text(verbatim: " · " + entry.size.asFileSize)
        case .locked: Text("Locked with a password")
        case .failed: Text("Not readable")
        }
    }
}

/// Asks for the password of a file, where the file is shown.
struct PasswordRow: View {
    let isWrong: Bool
    /// For a button elsewhere on the page that does the same.
    var typed: (String) -> Void = { _ in }
    let open: (String) -> Void
    @State private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                SecureField("Password", text: $password, prompt: Text("Password")).accessibilityLabel(Text("Password")).fieldStyle(width: 200).onSubmit(submit)
                    .onChange(of: password) { typed(password) }
                Button("Open", action: submit).sideButton().disabled(password.isEmpty)
            }
            if isWrong { Text("That is not the password of this file.").font(.system(size: 12)).foregroundStyle(Theme.danger) }
        }
    }

    private func submit() { if !password.isEmpty { open(password) } }
}

/// Files dropped anywhere on a page.
struct DropArea: ViewModifier {
    let receive: ([URL]) -> Void
    @State private var isOver = false

    func body(content: Content) -> some View {
        content
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                receive(files)
                return !files.isEmpty
            } isTargeted: { isOver = $0 }
            .overlay {
                if isOver {
                    RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.accentText, lineWidth: 2.5).padding(6).allowsHitTesting(false)
                }
            }
    }
}

extension View {
    func takesFiles(_ receive: @escaping ([URL]) -> Void = { Navigation.shared.receive($0) }) -> some View { modifier(DropArea(receive: receive)) }
}

/// A page without files: what the page is for, and where to begin.
struct EmptyPage: View {
    let title: LocalizedStringKey
    let words: LocalizedStringKey
    var button: LocalizedStringKey = "Choose Files…"
    var action: @MainActor () -> Void = { Panels.addFiles() }

    var body: some View {
        VStack(spacing: 24) {
            HStack(alignment: .bottom, spacing: 12) {
                ForEach(0..<5) { index in
                    DrawnSheet(kind: DrawnSheet.Kind.allCases[index]).frame(width: 84, height: 119)
                        .rotationEffect(.degrees([-7, -3, 0, 3, 7][index])).offset(y: [10, 0, -8, 0, 10][index])
                }
            }
            .accessibilityHidden(true)
            VStack(spacing: 7) {
                Text(title).font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
                Text(words).font(.system(size: 13.5)).foregroundStyle(Theme.secondaryText).frame(maxWidth: 460)
            }
            .multilineTextAlignment(.center)
            MainButton(button, systemImage: "plus", action: action).controlSize(.large)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Theme.strongLine, style: StrokeStyle(lineWidth: 2, dash: [7, 6])))
        .padding(.init(top: 4, leading: 22, bottom: 22, trailing: 22))
        .contentShape(Rectangle())
    }
}

/// A sheet of paper with invented lines. Paper stays white in the dark look.
private struct DrawnSheet: View {
    enum Kind: CaseIterable { case letter, text, table, photo, page }
    let kind: Kind

    nonisolated private static let ink = Color(red: 0.36, green: 0.39, blue: 0.45), pale = Color(red: 0.79, green: 0.81, blue: 0.84)

    var body: some View {
        Canvas { canvas, size in
            canvas.scaleBy(x: size.width / 100, y: size.height / 141.4)
            func line(_ x: Double, _ y: Double, _ width: Double, _ color: Color = Self.pale, _ height: Double = 2.6) {
                canvas.fill(Path(roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerRadius: 1.3), with: .color(color))
            }
            // Always the same, uneven like the ends of real lines.
            func end(_ index: Int) -> Double { [72, 75, 70, 74, 76, 71][index % 6] }
            switch kind {
            case .letter:
                line(12, 12, 30, Self.ink); line(16, 17, 22); line(58, 12, 30, Self.ink); line(62, 17, 22)
                line(24, 34, 52, Self.ink, 4.4); line(32, 42, 36, Self.ink, 3)
                for row in 0..<9 { line(12, 56 + Double(row) * 6.4, row % 4 == 3 ? 48 : end(row)) }
                let red = Color(red: 0.78, green: 0.25, blue: 0.23)
                canvas.stroke(Path(ellipseIn: CGRect(x: 60.5, y: 112.5, width: 19, height: 19)), with: .color(red.opacity(0.8)), lineWidth: 1.8)
                canvas.stroke(Path(ellipseIn: CGRect(x: 64.5, y: 116.5, width: 11, height: 11)), with: .color(red.opacity(0.7)), lineWidth: 1)
            case .text, .page:
                line(12, 12, kind == .text ? 44 : 34, Self.ink, 3.2)
                for row in 0..<17 where row % 6 != 5 { line(12, 22 + Double(row) * 6.4, row % 6 == 4 ? 42 : end(row + (kind == .text ? 0 : 3))) }
            case .table:
                line(12, 12, 54, Self.ink, 3.4)
                for row in 0..<12 {
                    let area = Path(CGRect(x: 12, y: 24 + Double(row) * 8.6, width: 76, height: 8.6))
                    if row == 0 { canvas.fill(area, with: .color(Color(red: 0.9, green: 0.93, blue: 0.96))) }
                    canvas.stroke(area, with: .color(Self.pale), lineWidth: 0.7)
                    line(15, 27 + Double(row) * 8.6, 20 + end(row) - 70, row == 0 ? Self.ink : Self.pale)
                    line(52, 27 + Double(row) * 8.6, 12)
                    line(72, 27 + Double(row) * 8.6, 12)
                }
            case .photo:
                line(12, 12, 46, Self.ink, 3.4)
                canvas.fill(Path(roundedRect: CGRect(x: 12, y: 22, width: 76, height: 52), cornerRadius: 3), with: .color(Color(red: 0.73, green: 0.8, blue: 0.89)))
                canvas.fill(Path(ellipseIn: CGRect(x: 62, y: 31, width: 12, height: 12)), with: .color(Color(red: 1, green: 0.97, blue: 0.86)))
                canvas.fill(Path { path in
                    path.addLines([.init(x: 12, y: 66), .init(x: 34, y: 44), .init(x: 52, y: 62), .init(x: 66, y: 52), .init(x: 88, y: 68), .init(x: 88, y: 74), .init(x: 12, y: 74)])
                }, with: .color(Color(red: 0.43, green: 0.55, blue: 0.69)))
                for row in 0..<7 { line(12, 84 + Double(row) * 6.4, row == 6 ? 34 : end(row)) }
            }
        }
        .background(.white, in: RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.black.opacity(0.14), lineWidth: 1))
        .shadow(color: .black.opacity(0.16), radius: 4.5, y: 3)
    }
}
