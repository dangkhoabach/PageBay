import Foundation

/// What came to a file after it was signed. Every program that signs adds to
/// the end of the file, and so does every program that changes a signed one.
final class History {
    private let workspace: Workspace
    private let bytes: FileHandle
    private let password: [String]
    private let objects: PDFObjects
    /// Where each object is, as it now counts.
    private let places: [String: Int]
    /// The file as it was, made longer or shorter for each signature.
    private let earlier: URL
    private var copy: (file: FileHandle, size: Int)?
    /// Objects that were written again since, as they were.
    private var was: [String: Any] = [:]

    init(of file: URL, _ objects: PDFObjects, _ bytes: FileHandle, password: String?, in workspace: Workspace) throws {
        (self.workspace, self.bytes, self.objects) = (workspace, bytes, objects)
        self.password = password.map { ["--password=" + $0] } ?? []
        places = try Self.places(in: file, start: bytes.headerStart(), self.password, workspace) ?? [:]
        earlier = workspace.url("earlier.pdf")
    }

    deinit { try? copy?.file.close() }

    private static func places(in file: URL, start: Int, _ password: [String], _ workspace: Workspace) throws -> [String: Int]? {
        let (list, _, isRebuilt) = try workspace.qpdf.ask(password + ["--show-xref", file.path], in: workspace.folder)
        guard !isRebuilt else { return nil }
        var places: [String: Int] = [:], packed: [String: String] = [:]
        // "12/0: uncompressed; offset = 300270" or "13/0: compressed; stream = 5, index = 3"
        for line in String(decoding: list, as: UTF8.self).split(separator: "\n") {
            let words = line.split(separator: " "), reference = (words.first?.dropLast().split(separator: "/") ?? []).joined(separator: " ") + " R"
            guard words.count > 4 else { continue }
            if words[1] == "uncompressed;", let place = Int(words[4]) { places[reference] = start + place } else if words[1] == "compressed;" { packed[reference] = words[4].dropLast() + " 0 R" }
        }
        for (reference, stream) in packed { places[reference] = places[stream] }
        return places
    }

    func wasThere(_ reference: String, before end: Int) -> Bool { places[reference].map { $0 < end } ?? false }

    /// Whether only signatures were added since the file ended at `end`, by
    /// comparing every object that was written again with what it was.
    func isOnlySigned(since end: Int) throws -> Bool {
        do {
            let (file, size) = try copy ?? (QPDF.newFile(earlier), 0)
            if size < end { try bytes.pass(size..<end) { try file.write(contentsOf: $0) } } else { try file.truncate(atOffset: UInt64(end)) }
            copy = (file, end)
        } catch { throw error as? Failure ?? Failure(.cannotWrite) }
        guard let known = try? Self.places(in: earlier, start: bytes.headerStart(), password, workspace), known.keys.allSatisfy({ places[$0] != nil }) else { return false }

        let new = places.filter { $0.value >= end }.keys, changed = new.filter { known[$0] != nil }
        let wanted = ["trailer"] + changed.map { $0.dropLast(2).replacing(" ", with: ",") }
        guard let data = try? workspace.qpdf.run(password + ["--json=2", "--json-key=qpdf"] + wanted.map { "--json-object=" + $0 } + [earlier.path], in: workspace.folder),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let parts = root["qpdf"] as? [Any], let found = parts.last as? [String: Any] else { return false }
        was = found
        guard ((found["trailer"] as? [String: Any])?["value"] as? [String: Any])?["/Root"] as? String == objects.catalogReference else { return false }

        // One that was asked for but missing may have been given now.
        var then: Set<String> = []
        PDFObjects.references(in: found) { then.insert($0) }
        return changed.allSatisfy(isHarmless) && !new.contains { known[$0] == nil && (then.contains($0) || asked[$0] ?? .max < end) }
    }

    /// Where each object is first asked for.
    private lazy var asked: [String: Int] = {
        var asked: [String: Int] = [:]
        for (reference, place) in places { PDFObjects.references(in: objects.value(reference)) { asked[$0] = min(asked[$0] ?? .max, place) } }
        return asked
    }()

    /// A value as it was.
    private func old(_ item: Any?) -> Any? {
        guard let reference = item as? String, let object = was["obj:" + reference] as? [String: Any] else { return objects.value(item) }
        return object["value"] ?? (object["stream"] as? [String: Any])?["dict"]
    }

    private func isHarmless(_ reference: String) -> Bool {
        let before = old(reference), after = objects.value(reference)
        // What the file says about itself is on no page. No other data may be
        // written again: whether it is the same is not looked at.
        if [was, objects.objects].contains(where: { ($0["obj:" + reference] as? [String: Any])?["stream"] != nil }) {
            return [before, after].allSatisfy { ($0 as? [String: Any])?["/Type"] as? String == "/Metadata" }
        }
        return isHarmless(before, after)
    }

    private func isHarmless(_ before: Any?, _ after: Any?) -> Bool {
        if isSame(before, after) { return true }
        if let before = before as? [Any], let after = after as? [Any] { return isLonger(before, after, isSignature) }
        guard let before = before as? [String: Any], let after = after as? [String: Any] else { return false }
        // A field that was waiting for its signature.
        let isSigned = [old(before["/FT"] ?? (old(before["/Parent"]) as? [String: Any])?["/FT"]) as? String, kind(of: after)] == ["/Sig", "/Sig"] && old(before["/V"]) == nil
        return Set(before.keys).union(after.keys).allSatisfy { key in
            let one = before[key], other = after[key]
            if isSame(one, other) { return true }
            switch key {
            case "/DSS", "/SigFlags", "/Extensions", "/Version", "/Metadata", "/ModDate", "/LastModified", "/Producer": return true
            // How the text of other boxes would look, had it to be written.
            case "/DA", "/DR": return one == nil
            case "/Annots", "/Fields": return isLonger(old(one) as? [Any] ?? [], objects.value(other) as? [Any] ?? [], isSignature)
            case "/AcroForm": return isHarmless(old(one) ?? [:], objects.value(other))
            // What is read out to those who cannot see the page.
            case "/ParentTree", "/ParentTreeNextKey": return true
            case "/K":
                func list(_ item: Any?) -> [Any] { item as? [Any] ?? item.map { [$0] } ?? [] }
                return isLonger(list(old(one)), list(objects.value(other))) { _ in true }
            default: return isSigned && !["/FT", "/T", "/Kids", "/Parent"].contains(key)
            }
        }
    }

    private func isSame(_ one: Any?, _ other: Any?) -> Bool { one as? NSObject == other as? NSObject }

    /// Whether everything in a list is still there, in its order, and what
    /// came to it `isFine`.
    private func isLonger(_ before: [Any], _ after: [Any], _ isFine: (Any) -> Bool) -> Bool {
        var left = before[...]
        for item in after { if let next = left.first, isSame(next, item) { left = left.dropFirst() } else if !isFine(item) { return false } }
        return left.isEmpty
    }

    private func kind(of field: [String: Any]) -> String? { objects.value(field["/FT"] ?? objects.dictionary(field["/Parent"])?["/FT"]) as? String }

    private func isSignature(_ item: Any) -> Bool { objects.dictionary(item).map { kind(of: $0) == "/Sig" } ?? false }
}

extension FileHandle {
    /// Offsets in a PDF count from its header, which may follow something else.
    func headerStart() throws -> Int {
        try seek(toOffset: 0)
        let first = try read(upToCount: 1029) ?? Data()
        return first.range(of: Data("%PDF-".utf8))?.lowerBound ?? 0
    }
}
