import AVFoundation
import Foundation

/// A part cut out of the middle of a clip, in seconds of the original take.
struct Cut: Identifiable, Codable, Equatable {
    var id = UUID()
    var start: Double
    var end: Double
}

/// Keys shown in a pill near the bottom of the clip, like agent mode's
/// HUD, from `start` to `end` in seconds of the original take. `caps` are
/// the labels in order ("⌘", "K"); `count` is the "× 2" of a modifier
/// tapped again, or 0.
struct KeyCaption: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var start: Double
    var end: Double
    var caps: [String]
    var count: Int = 0

    /// How long a new caption shows, like the HUD's hold.
    static let defaultLength = 1.4

    var label: String {
        caps.joined(separator: " ") + (count > 1 ? " × \(count)" : "")
    }
}

/// A caption placed in the saved clip, in seconds of the clip.
struct TimedCaption: Sendable {
    var caption: KeyCaption
    var start: Double
    var end: Double
}

/// How a clip is made from its original take: the part between `start` and
/// `end`, minus the cuts, with the key captions on top. Saved beside the
/// original so all of it can be changed later.
struct ClipEdit: Codable, Equatable {
    var start: Double
    var end: Double
    var cuts: [Cut] = []
    var captions: [KeyCaption] = []

    enum CodingKeys: String, CodingKey {
        case start, end, cuts, captions
    }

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

    /// Where each caption shows in the saved clip. A caption over a cut is
    /// shortened by the cut; one that's only in trimmed or cut parts is
    /// left out.
    var timedCaptions: [TimedCaption] {
        var placed: [(range: ClosedRange<Double>, offset: Double)] = []
        var offset = 0.0
        for segment in segments {
            placed.append((segment, offset))
            offset += segment.upperBound - segment.lowerBound
        }
        var result: [TimedCaption] = []
        for caption in captions.sorted(by: { $0.start < $1.start }) {
            var pieces: [TimedCaption] = []
            for (range, offset) in placed {
                let a = max(caption.start, range.lowerBound)
                let b = min(caption.end, range.upperBound)
                guard b - a >= 0.05 else { continue }
                let start = offset + a - range.lowerBound
                let end = offset + b - range.lowerBound
                if let last = pieces.last, abs(last.end - start) < 0.001 {
                    pieces[pieces.count - 1].end = end
                } else {
                    pieces.append(TimedCaption(caption: caption, start: start, end: end))
                }
            }
            result += pieces
        }
        return result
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
        edit.captions = edit.captions.compactMap { caption in
            var c = caption
            c.start = max(caption.start, 0)
            c.end = min(caption.end, duration)
            return c.end > c.start ? c : nil
        }
        return edit
    }
}

extension ClipEdit {
    /// Reads edits saved before cuts or captions existed too.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        start = try container.decode(Double.self, forKey: .start)
        end = try container.decode(Double.self, forKey: .end)
        cuts = try container.decodeIfPresent([Cut].self, forKey: .cuts) ?? []
        captions = try container.decodeIfPresent([KeyCaption].self, forKey: .captions) ?? []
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
    /// `scale` is pixels per point on the screen that was recorded, so the
    /// key captions come out at the HUD's size.
    static func make(_ destination: URL, from source: URL, edit: ClipEdit, scale: CGFloat) async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("monkeysee-\(UUID().uuidString).mp4")
        try await ClipExporter.export(source: source, segments: edit.timeRanges,
                                      captions: edit.timedCaptions, scale: scale, to: temp)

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
