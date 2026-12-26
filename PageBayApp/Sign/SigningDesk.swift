import Foundation
import Observation
import PageBayCore

/// Who signs, how it looks, and what is known of the signatures that are
/// there already.
@MainActor
@Observable
final class SigningDesk {
    static let shared: SigningDesk = {
        #if DEBUG
        if Rehearsal.value("do") != nil { return SigningDesk(keychain: { [] }) }
        #endif
        return SigningDesk()
    }()

    enum State: Equatable { case reading, ready([SignatureReport]), failed(Failure) }

    /// By file. One that was replaced on the disk is read anew.
    private var checks: [UUID: (added: Date, state: State)] = [:]
    /// The signature that is pointed out on its page.
    var pointed: String?

    private(set) var identities: [Signing.Identity] = []
    /// From files. They are forgotten when PageBay quits.
    private var opened: [Signing.Identity] = []
    var chosen: String?
    /// A file that waits for its password, and what came of the last try.
    var waiting: URL?
    private(set) var refusal: Failure.Code?

    /// Seen on the page in front, or only by the programs that check it.
    var isShown = true
    /// On the upright page, from 0 to 1, from the lower left.
    var box = CGRect(x: 0.54, y: 0.07, width: 0.38, height: 0.09)
    var picture: String?
    var reason = ""
    var location = ""

    @ObservationIgnored private let engine: Engine
    @ObservationIgnored private let keychain: @Sendable () -> [Signing.Identity]

    init(engine: Engine = .quick, keychain: @escaping @Sendable () -> [Signing.Identity] = Signing.identities) { (self.engine, self.keychain) = (engine, keychain) }

    // MARK: - Checking

    func state(of entry: FileShelf.Entry) -> State {
        if let known = checks[entry.id], known.added == entry.added { known.state } else { .reading }
    }

    func check(_ entry: FileShelf.Entry) async {
        guard state(of: entry) == .reading else { return }
        let state: State
        do { state = .ready(try await engine.run(Job(sources: [entry.source], action: .signatures)).signatures ?? []) } catch {
            guard !(error is CancellationError) else { return }
            state = .failed(error as? Failure ?? Failure(.toolFailed))
        }
        checks[entry.id] = (entry.added, state)
    }

    // MARK: - Certificates

    var identity: Signing.Identity? { identities.first { $0.id == chosen } }

    /// Looks again: a token may have been plugged in since.
    func lookForCertificates() async {
        let keychain = keychain, found = await Task.detached { keychain() }.value
        identities = opened + found.filter { one in !opened.contains { $0.id == one.id } }
        if identity == nil { chosen = identities.first?.id }
    }

    func open(with password: String) async {
        guard let file = waiting else { return }
        do {
            let identity = try await Task.detached { try Signing.open(p12: file, password: password) }.value
            opened.removeAll { $0.id == identity.id }
            opened.insert(identity, at: 0)
            (waiting, refusal, chosen) = (nil, nil, identity.id)
            await lookForCertificates()
        } catch { refusal = (error as? Failure)?.code ?? .notACertificate }
    }

    func setAside() { (waiting, refusal) = (nil, nil) }

    // MARK: - Signing

    /// What stands on the page.
    func look(page: Int, date: Date = Date()) -> SignatureLook {
        let bundle = AppLocale.bundle, day = date.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: AppLocale.selected.locale))
        var lines = [identity?.organisation].compactMap(\.self).filter { $0 != identity?.name }
        lines.append(String(localized: "Signed on \(day)", bundle: bundle, comment: "In the box of a digital signature on a page"))
        if !reason.isEmpty { lines.append(String(localized: "Reason: \(reason)", bundle: bundle, comment: "In the box of a digital signature on a page")) }
        if !location.isEmpty { lines.append(String(localized: "Place: \(location)", bundle: bundle, comment: "In the box of a digital signature on a page")) }
        return SignatureLook(page: page, box: box, title: identity?.name ?? String(localized: "Your name", bundle: bundle), lines: lines, picture: picture)
    }

    func job(for entry: FileShelf.Entry, page: Int) -> WorkQueue.Item? {
        guard let identity, entry.inspection?.isProtected == false else { return nil }
        let date = Date(), request = SignatureRequest(name: identity.name, reason: reason.isEmpty ? nil : reason, location: location.isEmpty ? nil : location, date: date, look: isShown ? look(page: page, date: date) : nil)
        return .init(kind: .sign, title: entry.name, sources: [entry.source], steps: [.prepareSignature(request)], seal: { try Signing.seal($0, with: identity.identity, chain: identity.chain) })
    }
}
