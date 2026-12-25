import PageBayCore
import SwiftUI

/// Passwords, and what a file tells about its maker.
struct ProtectView: View {
    @State private var password = ""
    @State private var again = ""
    @State private var known = ""
    /// The password last tried on the locked files was not theirs.
    @State private var isWrong = false
    private let shelf = FileShelf.shared, queue = WorkQueue.shared
    private static let kinds: Set<WorkQueue.Kind> = [.lock, .unlock, .clean, .flatten, .archive]

    var body: some View {
        Group {
            if shelf.entries.isEmpty {
                EmptyPage(title: "Drop PDFs or folders here", words: "Set or remove a password, take out who made them, fix notes in place. The originals stay as they are.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if shelf.ready.contains(where: { $0.inspection?.isSigned == true }) {
                            Notice(text: "Any change breaks the digital signature. The original stays as it is; only the new file loses it.")
                        }
                        VStack(spacing: 8) { ForEach(shelf.entries) { entry in card(entry) } }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14, alignment: .top)], spacing: 14) {
                            lock
                            unlock
                            clean
                            flatten
                            archive
                        }
                    }
                    .padding(.init(top: 8, leading: 22, bottom: 22, trailing: 22))
                }
            }
        }
        .takesFiles()
        .toolbar {
            ToolbarGap()
            ToolbarItem(placement: .primaryAction) { AddButton() }
        }
    }

    private func card(_ entry: FileShelf.Entry) -> some View {
        DocumentCard(entry: entry, kinds: Self.kinds, isCompact: true) { facts in
            HStack(spacing: 6) {
                if facts.isSigned { Badge(text: "Digitally signed", systemImage: "signature", color: Theme.warning) }
                if facts.isProtected { Badge(text: "Has a password", systemImage: "lock", color: Theme.accentText) }
            }
        } content: { _ in EmptyView() }
    }

    // MARK: - The jobs

    private var lock: some View {
        let isUsable = Protection.isUsable(password), matches = password == again
        return ActionCard(symbol: "lock", title: "Set a password", words: "AES-256. Without the password nobody can open the file, and nobody can recover it.") {
            HStack(alignment: .top, spacing: 10) {
                field("Password", $password)
                field("Again", $again)
            }
            if !password.isEmpty, !isUsable {
                Text(Failure.Code.passwordCharacters.message).font(.system(size: 12)).foregroundStyle(Theme.danger)
            } else if !again.isEmpty, !matches {
                Text("The two are not the same yet.").font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
            }
        } button: {
            // The one main button here: it needs two fields filled in first.
            MainButton(shelf.ready.count > 1 ? "Lock \(shelf.ready.count) Files" : "Set the Password") {
                add(.lock, .setPassword(password), to: shelf.ready)
                password = ""
                again = ""
            }
            .disabled(!isUsable || !matches || shelf.ready.isEmpty)
        }
    }

    private var locked: [FileShelf.Entry] { shelf.entries.filter { if case .locked = $0.state { true } else { false } } }
    private var protected: [FileShelf.Entry] { shelf.ready.filter { $0.inspection?.isProtected == true } }

    private var unlock: some View {
        let count = locked.count + protected.count
        return ActionCard(symbol: "lock.open", title: "Remove a password", words: "For files you can open. Type the password once and get copies that ask for none.") {
            if locked.isEmpty {
                chips(protected.isEmpty ? [Text("No file here has a password")] : [Text("\(protected.count) files are open already")])
            } else {
                field("Password", $known).onSubmit(removePasswords)
                if isWrong { Text("That is not the password of this file.").font(.system(size: 12)).foregroundStyle(Theme.danger) }
            }
        } button: {
            Button(action: removePasswords) { Text(count > 1 ? "Unlock \(count) Files" : "Remove the Password") }
                .sideButton().disabled(count == 0 || (protected.isEmpty && known.isEmpty && locked.allSatisfy(\.typed.isEmpty)))
        }
    }

    private func removePasswords() {
        // The password is taken from here, or from the row of the file itself.
        let passwords = locked.map { ($0.id, known.isEmpty ? $0.typed : known) }.filter { !$0.1.isEmpty }, tried = passwords.map(\.0)
        passwords.forEach { shelf.unlock($0, with: $1) }
        Task {
            await shelf.settle(tried)
            isWrong = !known.isEmpty && shelf.entries.contains { tried.contains($0.id) && $0.inspection == nil }
            if !isWrong { known = "" }
            add(.unlock, .removePassword, to: protected)
        }
    }

    private var clean: some View {
        let names = DetailName.allCases.filter(Set(shelf.ready.compactMap(\.inspection).flatMap(\.details).map(DetailName.init)).contains)
        return ActionCard(symbol: "person.crop.circle.badge.minus", title: "Remove the details", words: "Takes out the author, the program, the dates and the hidden description.") {
            chips(names.isEmpty ? [Text("Nothing to take out")] : names.map { Text($0.title) })
        } button: {
            Button("Take the Details Out") {
                add(.clean, .clean(information: true, flatten: false), to: shelf.ready.filter { $0.inspection?.details.isEmpty == false })
            }
            .sideButton().disabled(names.isEmpty)
        }
    }

    private var flatten: some View {
        let facts = shelf.ready.compactMap(\.inspection), notes = facts.reduce(0) { $0 + $1.notes }, fields = facts.reduce(0) { $0 + $1.fields }
        return ActionCard(symbol: "pin", title: "Fix notes in place", words: "Notes, stamps and filled-in boxes become part of the page and can no longer be edited.") {
            chips(notes + fields == 0 ? [Text("No notes and no boxes")]
                : (notes > 0 ? [Text("\(notes) notes")] : []) + (fields > 0 ? [Text("\(fields) boxes")] : []))
        } button: {
            Button("Fix Them in Place") {
                add(.flatten, .clean(information: false, flatten: true), to: shelf.ready.filter { ($0.inspection?.notes ?? 0) + ($0.inspection?.fields ?? 0) > 0 })
            }
            .sideButton().disabled(notes + fields == 0)
        }
    }

    private var archive: some View {
        ActionCard(symbol: "archivebox", title: "Make it PDF/A", words: "The kind courts, offices and archives ask for: everything needed to show it is inside, so it still opens the same in many years.") {
            Text("PDF/A cannot have a password, and notes become part of the page.").font(.system(size: 12.5)).foregroundStyle(Theme.muted)
        } button: {
            Button(shelf.ready.count > 1 ? "Convert \(shelf.ready.count) Files" : "Convert to PDF/A") { add(.archive, .archive, to: shelf.ready) }
                .sideButton().disabled(shelf.ready.isEmpty)
        }
    }

    private func add(_ kind: WorkQueue.Kind, _ step: Job.Action, to entries: [FileShelf.Entry]) {
        queue.add(entries.map { .init(kind: kind, title: $0.name, sources: [$0.source], steps: [step]) })
    }

    // MARK: - Pieces

    private func field(_ title: LocalizedStringKey, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.secondaryText).accessibilityHidden(true)
            SecureField(title, text: text, prompt: Text(verbatim: "")).accessibilityLabel(Text(title)).fieldStyle()
        }
    }

    private func chips(_ words: [Text]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { chipRow(words) }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) { chipRow(Array(words.prefix(3))) }
                HStack(spacing: 6) { chipRow(Array(words.dropFirst(3))) }
            }
        }
        .frame(minHeight: 30, alignment: .leading)
    }

    private func chipRow(_ words: [Text]) -> some View {
        ForEach(words.indices, id: \.self) { index in
            words[index].font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.secondaryText).lineLimit(1).fixedSize()
                .padding(.horizontal, 8).frame(height: 21).background(Theme.well, in: RoundedRectangle(cornerRadius: 7))
        }
    }
}

/// One job: what it does, what it needs, the button that does it.
private struct ActionCard<Content: View, Action: View>: View {
    let symbol: String
    let title: LocalizedStringKey
    let words: LocalizedStringKey
    @ViewBuilder let content: Content
    @ViewBuilder let button: Action

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.accentText).frame(width: 38, height: 38)
                    .background(Theme.accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 11)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
                    Text(words).font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
                }
            }
            content
            Spacer(minLength: 0)
            HStack {
                Spacer()
                button
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .frame(maxWidth: .infinity, minHeight: 188, maxHeight: .infinity, alignment: .topLeading)
        .card()
        .accessibilityElement(children: .contain)
    }
}
