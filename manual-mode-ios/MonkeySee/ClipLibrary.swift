import AVFoundation
import Foundation

/// A part cut out of the middle of a clip, in seconds of the original take.
struct Cut: Identifiable, Codable, Equatable {
    var id = UUID()
    var start: Double
    var end: Double
}

/// How a clip is made from its original take: the part between `start` and
/// `end`, minus the cuts. Saved beside the original so the trim and cuts
/// can be changed later.
struct ClipEdit: Codable, Equatable {
    var start: Double
    var end: Double
    var cuts: [Cut] = []

    /// The parts that end up in the clip, in order.
    var segments: [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        var cursor = start
        for cut in cuts.sorted(by: { $0.start < $1.start }) {
            let a = max(cut.start, start)
            let b = min(cut.end, end)
            guard b > a else { continue }
            if a > cursor { result.append(cursor...a) }
            cursor = max(cursor, b)
        }
        if end > cursor { result.append(cursor...end) }
        return result.filter { $0.upperBound - $0.lowerBound >= 0.05 }
    }

    /// The parts that are left out between `start` and `end`.
    var removedInside: [ClosedRange<Double>] {
        let kept = segments
        guard kept.count > 1 else { return [] }
        return zip(kept, kept.dropFirst()).map { $0.upperBound...$1.lowerBound }
    }

    var keptDuration: Double {
        segments.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
    }

    var timeRanges: [CMTimeRange] {
        segments.map {
            CMTimeRange(start: CMTime(seconds: $0.lowerBound, preferredTimescale: 600),
                        end: CMTime(seconds: $0.upperBound, preferredTimescale: 600))
        }
    }

    /// Keeps everything within a take of `duration` seconds.
    func clamped(to duration: Double) -> ClipEdit {
        var edit = self
        edit.end = min(max(edit.end, 0), duration)
        edit.start = min(max(edit.start, 0), edit.end)
        edit.cuts = edit.cuts.compactMap { cut in
            let a = max(cut.start, 0), b = min(cut.end, duration)
            return b > a ? Cut(id: cut.id, start: a, end: b) : nil
        }
        return edit
    }
}

/// A finished clip in Documents/<project>/<feature>.mp4.
struct SavedClip: Identifiable, Equatable {
    let url: URL
    /// The take it was made from. Nil for a clip saved before monkeysee
    /// kept originals; editing such a clip starts from the clip itself.
    var original: URL?

    var id: String { url.path }
    var name: String { url.deletingPathExtension().lastPathComponent }
    var sourceURL: URL { original ?? url }
}

/// Where clips, their original takes and their edits live.
///
/// Clips go to Documents (shown in the Files app). Each clip's original
/// take and its edit are kept in Application Support/Originals/<project>/,
/// out of sight, so the trim and cuts can be changed later without losing
/// anything. Deleting a clip in monkeysee deletes all three.
enum ClipLibrary {
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var originalsFolder: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Originals", isDirectory: true)
    }

    private static func folder(forClip clip: URL) -> URL {
        originalsFolder.appendingPathComponent(clip.deletingLastPathComponent().lastPathComponent, isDirectory: true)
    }

    private static func baseName(_ clip: URL) -> String {
        clip.deletingPathExtension().lastPathComponent
    }

    static func originalURL(forClip clip: URL, fileExtension: String) -> URL {
        folder(forClip: clip).appendingPathComponent(baseName(clip) + "." + fileExtension)
    }

    static func existingOriginal(forClip clip: URL) -> URL? {
        for ext in ["mov", "mp4"] {
            let url = originalURL(forClip: clip, fileExtension: ext)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    static func removeOriginals(forClip clip: URL) {
        for ext in ["mov", "mp4", "json"] {
            try? FileManager.default.removeItem(at: originalURL(forClip: clip, fileExtension: ext))
        }
    }

    static func loadEdit(forClip clip: URL) -> ClipEdit? {
        guard let data = try? Data(contentsOf: originalURL(forClip: clip, fileExtension: "json")) else { return nil }
        return try? JSONDecoder().decode(ClipEdit.self, from: data)
    }

    static func saveEdit(_ edit: ClipEdit, forClip clip: URL) {
        let url = originalURL(forClip: clip, fileExtension: "json")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(edit) {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// The saved clips of one project, by name.
    static func clips(inProject projectName: String) -> [SavedClip] {
        let folder = documents.appendingPathComponent(slugify(projectName), isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension.lowercased() == "mp4" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { SavedClip(url: $0, original: existingOriginal(forClip: $0)) }
    }

    /// Exports `edit` from `source` as the clip at `destination`, then keeps
    /// `source` as the clip's original (moving it there if it isn't already)
    /// and saves the edit beside it. The export comes first, so nothing is
    /// moved or replaced if it fails.
    static func make(_ destination: URL, from source: URL, edit: ClipEdit) async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("monkeysee-\(UUID().uuidString).mp4")
        try await ClipExporter.export(source: source, segments: edit.timeRanges, to: temp)

        let original = originalURL(forClip: destination, fileExtension: source.pathExtension.lowercased())
        if source.standardizedFileURL.path != original.standardizedFileURL.path {
            // A new take, or a clip saved before originals were kept.
            removeOriginals(forClip: destination)
            try fm.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: source, to: original)
        }
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: temp, to: destination)
        saveEdit(edit, forClip: destination)
    }

    static func delete(_ clip: SavedClip) {
        try? FileManager.default.removeItem(at: clip.url)
        removeOriginals(forClip: clip.url)
    }
}
