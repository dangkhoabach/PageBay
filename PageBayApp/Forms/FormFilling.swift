import Foundation
import Observation
import PageBayCore

/// Which box of a form is in front.
struct FormSpot: Hashable {
    var field: String
    /// A field can be on the page in more than one place.
    var place = 0
}

extension FormField {
    /// Not for people to write in.
    var isClosed: Bool { isLocked || isCalculated }
}

/// What was written into the forms so far, on every file of the shelf.
@MainActor
@Observable
final class FormFilling: Steps {
    static let shared = FormFilling()

    /// By file, then by the field's `id`. Only what is not in the file yet.
    typealias Entries = [UUID: [String: [String]]]
    enum State: Equatable { case reading, ready(Form), failed(Failure) }
    /// With the place it was at, to show it when it is taken back.
    private struct Step { let entries: Entries, file: UUID, spot: FormSpot }

    private(set) var entries: Entries = [:]
    private var past: [Step] = []
    private var future: [Step] = []
    /// By file. One that was replaced on the disk is read anew.
    private var forms: [UUID: (added: Date, state: State)] = [:]
    private var delivered: Entries = [:]
    var spot: FormSpot?
    /// The result has the words as part of the page, with no boxes left.
    var isFinal = false
    @ObservationIgnored private let shelf: FileShelf
    @ObservationIgnored private let stage: Stage
    @ObservationIgnored private let engine: Engine

    init(shelf: FileShelf = .shared, stage: Stage = .shared, engine: Engine = .quick) { (self.shelf, self.stage, self.engine) = (shelf, stage, engine) }

    // MARK: - Reading the form

    func state(of entry: FileShelf.Entry) -> State {
        if let known = forms[entry.id], known.added == entry.added { known.state } else { .reading }
    }

    func form(of entry: FileShelf.Entry) -> Form? { if case .ready(let form) = state(of: entry) { form } else { nil } }

    func load(_ entry: FileShelf.Entry) async {
        if let known = forms[entry.id] {
            guard known.added != entry.added || known.state == .reading else { return }
            // Another file is there now: its boxes are not the same ones.
            if known.added != entry.added { (entries[entry.id], past, future, spot) = (nil, [], [], nil) }
        }
        forms[entry.id] = (entry.added, .reading)
        let state: State
        do { state = .ready(try await engine.run(Job(sources: [entry.source], action: .form)).form ?? PageBayCore.Form()) } catch {
            guard !(error is CancellationError) else { return }
            state = .failed(error as? Failure ?? Failure(.toolFailed))
        }
        if forms[entry.id]?.added == entry.added { forms[entry.id] = (entry.added, state) }
    }

    // MARK: - Filling it in

    func values(of field: FormField, in file: UUID) -> [String] { entries[file]?[field.id] ?? field.values }

    /// `goesOn`: more letters into the same box, which are one step together.
    func set(_ values: [String], for field: FormField, at place: Int = 0, of file: UUID, goesOn: Bool = false) {
        var new = entries
        new[file, default: [:]][field.id] = values == field.values ? nil : values
        change(to: new, file, FormSpot(field: field.id, place: place), goesOn: goesOn)
    }

    /// With the boxes the form works out by itself.
    func shown(_ entry: FileShelf.Entry) -> [String: [String]] {
        guard let form = form(of: entry) else { return [:] }
        let own = entries[entry.id] ?? [:]
        return own.merging(form.worked(own)) { $1 }
    }

    func clear(_ file: UUID) {
        var new = entries
        new[file] = nil
        change(to: new, file, spot ?? FormSpot(field: ""))
    }

    private func change(to new: Entries, _ file: UUID, _ spot: FormSpot, goesOn: Bool = false) {
        let new = new.filter { !$0.value.isEmpty }
        guard new != entries else { return }
        if !goesOn || past.isEmpty { past = past.suffix(99) + [Step(entries: entries, file: file, spot: spot)] }
        future = []
        entries = new
    }

    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    func undo() {
        guard let last = past.popLast() else { return }
        future.append(Step(entries: entries, file: last.file, spot: last.spot))
        go(to: last)
    }

    func redo() {
        guard let next = future.popLast() else { return }
        past.append(Step(entries: entries, file: next.file, spot: next.spot))
        go(to: next)
    }

    private func go(to step: Step) {
        entries = step.entries
        guard let entry = shelf.entries.first(where: { $0.id == step.file }) else { return }
        if stage.entry?.id != entry.id { stage.show(entry.id) }
        show(step.spot, of: entry)
    }

    func show(_ spot: FormSpot, of entry: FileShelf.Entry) {
        guard let places = form(of: entry)?.fields.first(where: { $0.id == spot.field })?.places, places.indices.contains(spot.place) else { return }
        self.spot = spot
        if stage.page != places[spot.place].page { stage.turn(to: places[spot.place].page) }
    }

    // MARK: - What is missing

    /// A tick left out says something too, unless the form asks for it.
    static func asks(_ field: FormField) -> Bool { !field.isClosed && (field.kind != .check || field.isRequired) }

    func isEmpty(_ field: FormField, in file: UUID) -> Bool { values(of: field, in: file).allSatisfy(\.isEmpty) }

    /// After the box in front, then from the start.
    func nextEmpty(of entry: FileShelf.Entry) -> FormSpot? {
        let fields = form(of: entry)?.fields ?? [], after = fields.firstIndex { $0.id == spot?.field }.map { $0 + 1 } ?? fields.firstIndex { $0.places[0].page >= stage.page } ?? 0
        return (fields[after...] + fields[..<after]).first { Self.asks($0) && isEmpty($0, in: entry.id) && $0.id != spot?.field }.map { FormSpot(field: $0.id) }
    }

    // MARK: - The results

    var isUnsaved: Bool { shelf.entries.contains { entries[$0.id] != nil && entries[$0.id] != delivered[$0.id] } }

    func jobs() -> [WorkQueue.Item] {
        shelf.ready.compactMap { entry in
            guard let new = entries[entry.id], form(of: entry) != nil else { return nil }
            // Looks the same afterwards, only that nothing can be typed.
            return .init(kind: .fill, title: entry.name, sources: [entry.source], steps: [.fill(new)] + (isFinal ? [.clean(information: false, flatten: true)] : []))
        }
    }

    func markDelivered() { delivered = entries }
}
