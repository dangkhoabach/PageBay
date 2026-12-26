import PageBayCore
import SwiftUI

/// Digital signatures: whether those in a document are good, and one's own.
struct SignView: View {
    private let shelf = FileShelf.shared, queue = WorkQueue.shared, stage = Stage.shared, signatures = SignatureBox.shared
    @Bindable private var desk = SigningDesk.shared
    @State private var password = ""
    @State private var isDrawing = false
    @State private var showsAll = false
    @State private var picture: CGImage?
    @State private var size: CGSize?

    var body: some View {
        Group {
            if shelf.entries.isEmpty {
                EmptyPage(title: "Drop PDFs or folders here", words: "See who signed a document and whether it was changed since, and sign with your own certificate. Nothing leaves this Mac.")
            } else {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        PageStage(label: "The page with its signatures", make: SignCanvas.init, update: update)
                        if let item = queue.items.last(where: { $0.kind == .sign }) { WorkLine(item: item).barStyle() }
                    }
                    SideColumn {
                        if let entry = stage.entry, entry.inspection != nil {
                            found(desk.state(of: entry))
                            sign(entry)
                        }
                    }
                }
            }
        }
        .takesFiles()
        .sheet(isPresented: $isDrawing) { SignatureSheet { desk.picture = $0.path } }
        .task(id: stage.entry.flatMap { $0.inspection == nil ? nil : $0.added }) { if let entry = stage.entry, entry.inspection != nil { await desk.check(entry) } }
        .task { await desk.lookForCertificates() }
        .task(id: desk.picture) { picture = await Task.detached { [path = desk.picture] in path.flatMap { MarkPicture.open($0, isCutOut: false) } }.value }
        .task(id: Shown(source: stage.entry?.source, page: stage.page)) { if let source = stage.entry?.source { size = await Thumbnails.shared.size(of: source, page: stage.page) } }
        .toolbar {
            ToolbarGap()
            ToolbarItem(placement: .primaryAction) { AddButton() }
            ToolbarBreak()
            ToolbarItem(placement: .primaryAction) {
                MainButton("Sign the File", systemImage: "signature") { if let job { queue.add([job]) } }
                    .disabled(job == nil || queue.open.contains { $0.kind == .sign })
            }
        }
    }

    private struct Shown: Equatable { let source: Source?, page: Int }
    private var job: WorkQueue.Item? { stage.entry.flatMap { desk.job(for: $0, page: stage.page) } }
    private var reports: [SignatureReport] { if let entry = stage.entry, case .ready(let reports) = desk.state(of: entry) { reports } else { [] } }

    private func update(_ canvas: SignCanvas) {
        canvas.size = size ?? CGSize(width: 595, height: 595 / max(0.01, canvas.shape))
        canvas.look = desk.isShown && desk.identity != nil ? desk.look(page: stage.page) : nil
        canvas.picture = picture
        canvas.pointed = reports.first { $0.id == desk.pointed && $0.page == stage.page }?.box
        canvas.onMove = { desk.box = $0 }
    }

    // MARK: - Those that are there

    @ViewBuilder private func found(_ state: SigningDesk.State) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            title("In this document", "checkmark.seal")
            switch state {
            case .reading: ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            case .failed(let failure): note(failure.code.message)
            case .ready([]): note("Nobody has signed it digitally. A picture of a signature is not one.")
            case .ready(let reports):
                if reports.count > 1 {
                    let sound = reports.count(where: \.isSound)
                    Text(sound == reports.count ? "All \(sound) signatures fit the document" : "\(sound) of \(reports.count) signatures fit the document").font(.system(size: 13)).foregroundStyle(reports.allSatisfy(\.isPlain) ? Theme.good : Theme.warning)
                }
                // Those that need a look are never among the hidden ones.
                let few = reports.count > 4 && !showsAll ? reports.filter { !$0.isPlain || reports.suffix(3).contains($0) || $0.id == desk.pointed } : reports
                ForEach(few) { SignatureRow(report: $0, isOpen: desk.pointed == $0.id || reports.count == 1, show: show) }
                if few.count < reports.count { Button("Show All \(reports.count)") { showsAll = true }.sideButton() }
                Divider()
                note("Whether an issuer has called a certificate back is not checked: asking would tell it what you read.")
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
    }

    private func show(_ report: SignatureReport) {
        desk.pointed = desk.pointed == report.id ? nil : report.id
        if let page = report.page, desk.pointed != nil { stage.turn(to: page) }
    }

    // MARK: - One's own

    @ViewBuilder private func sign(_ entry: FileShelf.Entry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            title("Sign with a certificate", "signature")
            if entry.inspection?.isProtected == true {
                note("A file with a password cannot be signed. Remove the password first, on the page Protect and clean.")
            } else {
                certificate
                if let identity = desk.identity {
                    owner(of: identity)
                    look
                    note(entry.inspection?.isSigned == true ? "Signing only adds to the file, so the signatures in it stay good." : "Any change after this breaks the signature. Sign last.")
                }
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
    }

    @ViewBuilder private var certificate: some View {
        if let file = desk.waiting {
            Text("Password of “\(file.lastPathComponent)”").font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
            SecureField("Password", text: $password, prompt: Text(verbatim: "")).accessibilityLabel(Text("Password")).fieldStyle().onSubmit(open)
            if let refusal = desk.refusal {
                Text(refusal == .wrongPassword ? "That is not the password of this file." : refusal.message).font(.system(size: 12)).foregroundStyle(Theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button("Open", action: open)
                Button("Cancel") {
                    password = ""
                    desk.setAside()
                }
            }
            .sideButton()
        } else {
            if desk.identities.isEmpty {
                note("There is no certificate for signing on this Mac. An authority hands one out as a .p12 or .pfx file, or on a token.")
            } else {
                Picker("Certificate", selection: $desk.chosen) { ForEach(desk.identities) { Text(verbatim: $0.name).tag(Optional($0.id)) } }.labelsHidden()
            }
            Button("Open a Certificate File…") {
                // A turn later: the button is still being let go.
                DispatchQueue.main.async { if let file = Panels.chooseCertificate() { desk.waiting = file } }
            }
            .sideButton()
        }
    }

    private func open() {
        let words = password
        password = ""
        Task { await desk.open(with: words) }
    }

    private func owner(of identity: Signing.Identity) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: identity.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
            if let organisation = identity.organisation, organisation != identity.name { Text(verbatim: organisation) }
            if let issuer = identity.issuer { Text("Issued by \(issuer)") }
            Text(identity.isExpired ? "Ended on \(identity.expires.asDay)" : "Good until \(identity.expires.asDay)").foregroundStyle(identity.isExpired ? Theme.warning : Theme.secondaryText)
        }
        .font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var look: some View {
        TextField("Reason", text: $desk.reason, prompt: Text("Reason, if you like")).accessibilityLabel(Text("Reason")).fieldStyle()
        TextField("Place", text: $desk.location, prompt: Text("Place, if you like")).accessibilityLabel(Text("Place")).fieldStyle()
        Toggle("Show it on this page", isOn: $desk.isShown).toggleStyle(.checkbox).font(.system(size: 13)).foregroundStyle(Theme.text)
        if desk.isShown {
            if !signatures.files.isEmpty {
                ScrollView(.horizontal) { HStack(spacing: 8) { ForEach(Array(signatures.files.enumerated()), id: \.element) { kept($1, $0 + 1) } }.padding(1) }.scrollIndicators(.never)
            }
            Button("Draw or Type One…") { isDrawing = true }.sideButton()
            note("Drag it into place on the page, and its corners to the size you want.")
        }
    }

    private func kept(_ file: URL, _ number: Int) -> some View {
        let isOn = desk.picture == file.path
        return Button { desk.picture = isOn ? nil : file.path } label: {
            KeptSignature(file: file).frame(width: 92, height: 46).background(.white, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isOn ? Theme.accentText : Theme.strongLine, lineWidth: isOn ? 2 : 1))
        }
        .buttonStyle(.plain).accessibilityLabel(Text("Signature \(number)")).accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func title(_ words: LocalizedStringKey, _ symbol: String) -> some View {
        Label { Text(words).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text) } icon: { Image(systemName: symbol).foregroundStyle(Theme.accentText) }.accessibilityAddTraits(.isHeader)
    }

    private func note(_ words: LocalizedStringKey) -> some View {
        Text(words).font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
    }
}

/// Who signed, and whether it still holds.
private struct SignatureRow: View {
    let report: SignatureReport
    let isOpen: Bool
    let show: (SignatureReport) -> Void

    var body: some View {
        let (symbol, color, words) = report.verdict
        VStack(alignment: .leading, spacing: 6) {
            Button { show(report) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: report.signer ?? report.field).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                        if isOpen || !report.isPlain { Text(words).font(.system(size: 12.5)).foregroundStyle(color) }
                        if let date = report.date { Text(verbatim: date.asMoment).font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText) }
                    }
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityValue(Text(words)).accessibilityHint(Text(report.page == nil ? "Not shown on any page" : "Shows it on its page"))
            if isOpen { details.padding(.leading, 25) }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 5) {
            if report.isTimestamp { Text("Proof of the time, not a person’s signature.") }
            if let organisation = report.organisation, organisation != report.signer { Text(verbatim: organisation) }
            if let trust = report.trust { Text(trust.words).foregroundStyle(trust == .trusted || trust == .unknownIssuer ? Theme.secondaryText : Theme.warning) }
            if let issuer = report.issuer { Text("Issued by \(issuer)") }
            if let from = report.validFrom, let to = report.validTo { Text("Certificate good from \(from.asDay) to \(to.asDay)") }
            if let serial = report.serial { Text("Number \(serial)").textSelection(.enabled) }
            if let reason = report.reason { Text("Reason: \(reason)") }
            if let place = report.location { Text("Place: \(place)") }
            if let stamp = report.stamp {
                Text(stamp.isTrusted ? "The time is confirmed by \(stamp.authority ?? "–"): \(stamp.date.asMoment)" : "The time comes from \(stamp.authority ?? "–"), which this Mac does not know: \(stamp.date.asMoment)")
            } else if report.date != nil, !report.isTimestamp { Text("The time is by the clock of the signer.") }
            if report.page == nil { Text("Not shown on any page") }
        }
        .font(.system(size: 12)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
    }
}

private extension SignatureReport {
    /// The document is what was signed.
    var isSound: Bool { state == .intact || state == .signedAgain }
    /// And nothing about the certificate asks for a second look.
    var isPlain: Bool { isSound && trust != .selfSigned && trust != .expired }

    var verdict: (symbol: String, color: Color, words: LocalizedStringKey) {
        switch state {
        case .intact where !isPlain, .signedAgain where !isPlain: ("checkmark.seal", Theme.warning, trust == .expired ? "Unchanged, but its certificate was not good then" : "Unchanged, but anyone could have made its certificate")
        case .intact: ("checkmark.seal.fill", Theme.good, "Unchanged since it was signed")
        case .signedAgain: ("checkmark.seal.fill", Theme.good, "Unchanged, others have signed since")
        case .addedTo: ("exclamationmark.triangle.fill", Theme.warning, "Something was added after it was signed")
        case .broken: ("xmark.seal.fill", Theme.danger, "Changed after it was signed")
        case .unknown: ("questionmark.circle", Theme.muted, "Of a kind PageBay cannot check")
        }
    }
}

private extension SignatureReport.Trust {
    var words: LocalizedStringKey {
        switch self {
        case .trusted: "macOS knows the issuer and vouches for the name."
        case .unknownIssuer: "macOS does not know this issuer, as is so with those of Vietnam. Nothing in the file is wrong: only make sure you know the issuer."
        case .selfSigned: "Issued by the signer to themselves: the name could be anyone’s."
        case .expired: "The certificate was not good on the day of the signature."
        }
    }
}

private extension Date {
    @MainActor var asDay: String { formatted(Date.FormatStyle(date: .numeric, time: .omitted, locale: AppLocale.selected.locale)) }
    @MainActor var asMoment: String { formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: AppLocale.selected.locale)) }
}
