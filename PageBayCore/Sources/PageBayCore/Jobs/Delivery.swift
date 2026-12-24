import Foundation

/// Names finished files and puts them where the user wants them.
public enum Delivery {
    /// "Contract (small).pdf", then "Contract (small) 2.pdf": an existing file
    /// is never written over. Without an ending, the name of a folder.
    public static func freeName(for base: String, note: String?, ending: String, in folder: URL) -> URL {
        // The file system takes 255 bytes, counted with every accent apart:
        // one Vietnamese letter may need five.
        func length(_ text: String) -> Int { text.decomposedStringWithCanonicalMapping.utf8.count }
        let tail = (note.map { " (\($0))" } ?? ""), room = 255 - length(tail) - length(ending) - 6
        var stem = base
        while length(stem) > room { stem.removeLast() }
        for number in 1... {
            let url = folder.appendingPathComponent(stem + tail + (number == 1 ? "" : " \(number)") + (ending.isEmpty ? "" : "." + ending))
            // A broken link does not "exist" but would still be in the way.
            if (try? FileManager.default.attributesOfItem(atPath: url.path)) == nil { return url }
        }
        fatalError("unreachable")
    }

    /// Whole or not at all: across disks the file is copied under a hidden
    /// name first and gets its own name once it is complete.
    public static func move(_ file: URL, to target: URL) throws {
        let manager = FileManager.default
        if rename(file.path, over: target.path) { return }
        let waiting = target.deletingLastPathComponent().appendingPathComponent(".PageBay-\(UUID().uuidString)")
        do {
            try manager.copyItem(at: file, to: waiting)
            guard rename(waiting.path, over: target.path) else { throw CocoaError(.fileWriteUnknown) }
            try? manager.removeItem(at: file)
        } catch {
            try? manager.removeItem(at: waiting)
            throw Failure(.cannotWrite, "\((error as NSError).code)")
        }
    }

    /// Fails when something with that name has appeared in the meantime.
    private static func rename(_ source: String, over target: String) -> Bool {
        if renamex_np(source, target, UInt32(RENAME_EXCL)) == 0 { return true }
        // Some disks, such as network shares, do not know the exclusive way.
        guard errno == ENOTSUP, !FileManager.default.fileExists(atPath: target) else { return false }
        return Darwin.rename(source, target) == 0
    }
}
