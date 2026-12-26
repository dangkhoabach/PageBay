import Foundation
import Observation
import PageBayCore
import SwiftUI

/// The boxes of a form as they are being made, on every file of the shelf.
@MainActor
@Observable
final class FormMaking: Steps {
    static let shared = FormMaking()

    /// What one can put on a page.
    enum Sort: String, CaseIterable, Identifiable {
        case text, paragraph, date, cells, check, radio, choice, signature
        var id: Self { self }

        var kind: FormBox.Kind {
            switch self {
            case .text: .text
            case .paragraph: .paragraph
            case .date: .date
            case .cells: .cells(12)
            case .check: .check
            case .radio: .radio(value: "")
            case .choice: .choice(allowsOther: false)
            case .signature: .signature
            }
        }

        /// In points, for a click without a drag.
        var size: CGSize {
            switch self {
            case .text, .choice: CGSize(width: 170, height: 20)
            case .paragraph: CGSize(width: 260, height: 60)
            case .date: CGSize(width: 90, height: 20)
            case .cells: CGSize(width: 216, height: 20)
            case .check, .radio: CGSize(width: 14, height: 14)
            case .signature: CGSize(width: 180, height: 60)
            }
        }

        init(_ kind: FormBox.Kind) {
            self = switch kind {
            case .text: .text
            case .paragraph: .paragraph
            case .date: .date
            case .cells: .cells
            case .check: .check
            case .radio: .radio
            case .choice, .list: .choice
            case .signature: .signature
            }
        }
    }

    private struct Sheet {
        let added: Date
        /// nil until the file has been read.
        var original: [FormBox]?
        var boxes: [FormBox] = []
        var past: [[FormBox]] = []
        var future: [[FormBox]] = []
        var saved: [FormBox]?
        var failure: Failure?
    }

    /// The page Fill in forms makes boxes instead of filling them in.
    var isOn = false
    /// What a drag on the page puts there; nil to take hold of what is there.
    var tool: Sort? { didSet { if tool != nil, tool != oldValue { chosen = nil } } }
    var chosen: String?
    private(set) var isSuggesting = false
    /// How many the last look at the document found.
    private(set) var suggested: Int?

    private var sheets: [UUID: Sheet] = [:]
    /// Letters typed one after another into the same field are one step.
    @ObservationIgnored private var lastEdit: (path: AnyKeyPath, id: String, at: Date)?
    @ObservationIgnored private let shelf: FileShelf
    @ObservationIgnored private let stage: Stage
    @ObservationIgnored private let engine: Engine

    init(shelf: FileShelf = .shared, stage: Stage = .shared, engine: Engine = .quick) { (self.shelf, self.stage, self.engine) = (shelf, stage, engine) }

    // MARK: - Reading

    private func sheet(of entry: FileShelf.Entry?) -> Sheet? { entry.flatMap { entry in sheets[entry.id].flatMap { $0.added == entry.added ? $0 : nil } } }
    var isReady: Bool { sheet(of: stage.entry)?.original != nil }
    var failure: Failure? { sheet(of: stage.entry)?.failure }
    var boxes: [FormBox] { sheet(of: stage.entry)?.boxes ?? [] }
    var box: FormBox? { boxes.first { $0.id == chosen } }

    func load(_ entry: FileShelf.Entry) async {
        guard sheet(of: entry) == nil else { return }
        (sheets[entry.id], chosen, suggested) = (Sheet(added: entry.added), nil, nil)
        do {
            let found = try await engine.run(Job(sources: [entry.source], action: .boxes)).boxes ?? []
            guard sheets[entry.id]?.added == entry.added else { return }
            (sheets[entry.id]!.original, sheets[entry.id]!.boxes) = (found, found)
        } catch {
            if error is CancellationError { sheets[entry.id] = nil } else { sheets[entry.id]?.failure = error as? Failure ?? Failure(.toolFailed) }
        }
    }

    // MARK: - Changes

    private func change(goesOn: Bool = false, _ edit: (inout [FormBox]) -> Void) {
        guard let id = stage.entry?.id, var sheet = sheet(of: stage.entry), sheet.original != nil else { return }
        let before = sheet.boxes
        edit(&sheet.boxes)
        guard sheet.boxes != before else { return }
        if !goesOn || sheet.past.isEmpty { sheet.past = sheet.past.suffix(99) + [before] }
        sheet.future = []
        sheets[id] = sheet
        if !goesOn { lastEdit = nil }
    }

    /// In `frame`, a share of the page in front, which is `size` points large.
    func add(_ sort: Sort, in frame: CGRect, of size: CGSize) {
        var box = FormBox(page: stage.page, frame: frame, kind: sort.kind)
if case .cells = box.kind { box.kind = .cells(max(2, Int((frame.width * size.width / 18).rounded()))) }
        // One after another, they answer the same question.
        if sort == .radio {
            let group = boxes.last.flatMap { if case .radio = $0.kind, $0.page == box.page { $0 } else { nil } }
            box.name = group?.name ?? free(String(localized: "Question", bundle: AppLocale.bundle, comment: "Name of a new question in a form, followed by a number"))
            box.kind = .radio(value: String(boxes.count { if case .radio = $0.kind { $0.name == box.name } else { false } } + 1))
        }
        if sort == .choice { box.options = ["A", "B", "C"].map { .init(value: $0, title: $0) } }
        change { $0.append(box) }
        chosen = box.id
    }

    private func free(_ name: String) -> String { (1...).lazy.map { "\(name) \($0)" }.first { name in !boxes.contains { $0.name == name } }! }

    func move(_ id: String, to frame: CGRect, goesOn: Bool) { change(goesOn: goesOn) { boxes in if let index = boxes.firstIndex(where: { $0.id == id }) { boxes[index].frame = frame } } }

    /// Changes one thing about the box in hand.
    func set<Value: Equatable>(_ path: WritableKeyPath<FormBox, Value>, _ value: Value) {
        guard let chosen else { return }
        let goesOn = lastEdit.map { $0.path == path && $0.id == chosen && Date().timeIntervalSince($0.at) < 2 } ?? false, old = box
        change(goesOn: goesOn) { boxes in
            for index in boxes.indices where boxes[index].id == chosen { boxes[index][keyPath: path] = value }
            // A question has one name, whichever of its answers is in hand.
            if path == \FormBox.name, let old, case .radio = old.kind, let name = value as? String {
                for index in boxes.indices where boxes[index].name == old.name { if case .radio = boxes[index].kind { boxes[index].name = name } }
            }
        }
        lastEdit = (path, chosen, Date())
    }

    func duplicate() {
        guard var copy = box else { return }
        copy.id = UUID().uuidString
        // Below itself, as the lines of a form are.
        copy.frame.origin.y = max(0, copy.frame.minY - copy.frame.height * 1.4)
        if case .radio(let value) = copy.kind { copy.kind = .radio(value: value + " 2") } else { copy.name = copy.name.isEmpty ? "" : free(copy.name) }
        change { $0.append(copy) }
        chosen = copy.id
    }

    func remove() {
        guard let chosen else { return }
        change { $0.removeAll { $0.id == chosen } }
        self.chosen = nil
    }

    /// Puts boxes where the paper has dots, lines and empty squares.
    func suggest(allPages: Bool) async {
        guard let entry = stage.entry, isReady, !isSuggesting else { return }
        (isSuggesting, suggested) = (true, nil)
        defer { isSuggesting = false }
        guard let found = try? await engine.run(Job(sources: [entry.source], action: .suggestBoxes(pages: allPages ? nil : [stage.page]))).boxes, stage.entry?.id == entry.id else { return }
        // What the user has put there already stays alone.
        let new = found.filter { one in
            !boxes.contains { other in
                let shared = other.frame.intersection(one.frame)
                return other.page == one.page && !shared.isNull && shared.width * shared.height > 0.3 * min(one.frame.width * one.frame.height, other.frame.width * other.frame.height)
            }
        }
        suggested = new.count
        change { $0 += new }
    }

    // MARK: - Steps

    var canUndo: Bool { sheet(of: stage.entry)?.past.isEmpty == false }
    var canRedo: Bool { sheet(of: stage.entry)?.future.isEmpty == false }
    func undo() { step(from: \.past, to: \.future) }
    func redo() { step(from: \.future, to: \.past) }

    private func step(from: WritableKeyPath<Sheet, [[FormBox]]>, to: WritableKeyPath<Sheet, [[FormBox]]>) {
        guard let id = stage.entry?.id, var sheet = sheet(of: stage.entry), let boxes = sheet[keyPath: from].popLast() else { return }
        sheet[keyPath: to].append(sheet.boxes)
        // Where something changed is the page to show.
        if let page = (boxes.filter { !sheet.boxes.contains($0) } + sheet.boxes.filter { !boxes.contains($0) }).first?.page, page != stage.page { stage.turn(to: page) }
        sheet.boxes = boxes
        sheets[id] = sheet
        (lastEdit, chosen) = (nil, box?.id)
    }

    // MARK: - The results

    private func changes(of entry: FileShelf.Entry) -> Job.Action? {
        guard let sheet = sheet(of: entry), let original = sheet.original, sheet.boxes != original else { return nil }
        let known = Dictionary(original.map { ($0.id, $0) }) { first, _ in first }, left = Set(sheet.boxes.map(\.id))
        return .setBoxes(sheet.boxes.filter { known[$0.id] != $0 }, removed: original.map(\.id).filter { !left.contains($0) })
    }

    var isUnsaved: Bool { shelf.ready.contains { entry in changes(of: entry) != nil && sheets[entry.id]?.boxes != sheets[entry.id]?.saved } }
    func jobs() -> [WorkQueue.Item] { shelf.ready.compactMap { entry in changes(of: entry).map { .init(kind: .makeForm, title: entry.name, sources: [entry.source], steps: [$0]) } } }
    func markDelivered() {
        sheets = sheets.mapValues { sheet in
            var sheet = sheet
            sheet.saved = sheet.boxes
            return sheet
        }
    }
}

extension FormMaking.Sort {
    var title: LocalizedStringKey { LocalizedStringKey(words.key) }

    var words: LocalizedStringResource {
        switch self {
        case .text: "A line"
        case .paragraph: "Several lines"
        case .date: "A date"
        case .cells: "Letter boxes"
        case .check: "Tick"
        case .radio: "Pick one"
        case .choice: "From a list"
        case .signature: "Signature"
        }
    }

    var symbol: String {
        switch self {
        case .text: "character.cursor.ibeam"
        case .paragraph: "text.justify.left"
        case .date: "calendar"
        case .cells: "squareshape.split.3x3"
        case .check: "checkmark.square"
        case .radio: "smallcircle.filled.circle"
        case .choice: "chevron.up.chevron.down.square"
        case .signature: "signature"
        }
    }
}
