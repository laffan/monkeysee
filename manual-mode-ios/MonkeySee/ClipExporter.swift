import AVFoundation

/// Turns the kept parts of a take into the finished clip: an H.264 mp4 at
/// a constant 30 fps, the right way up, at the screen's own pixel size.
///
/// Unlike the Mac app, every clip is exported, trimmed or not: the take
/// from the broadcast extension has a variable frame rate and is stored
/// turned, so it always needs one pass to match agent mode's clips.
enum ClipExporter {
    static let fps: Int32 = 30

    static func export(source: URL, segments: [CMTimeRange], to output: URL) async throws {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw Handoff.error("The take has no video in it.")
        }
        let (naturalSize, transform, trackRange) = try await track.load(.naturalSize, .preferredTransform, .timeRange)

        // A composition holding the kept parts back to back, from zero.
        let composition = AVMutableComposition()
        guard let compositionTrack = composition.addMutableTrack(withMediaType: .video,
                                                                 preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Handoff.error("The clip couldn't be put together.")
        }
        var cursor = CMTime.zero
        for segment in segments {
            let range = CMTimeRangeGetIntersection(segment, otherRange: trackRange)
            guard range.duration.seconds > 0 else { continue }
            try compositionTrack.insertTimeRange(range, of: track, at: cursor)
            cursor = CMTimeAdd(cursor, range.duration)
        }
        guard cursor.seconds > 0 else {
            throw Handoff.error("Nothing is left to save: the trim and cuts remove the whole take.")
        }

        // Turn the frames upright and keep them at the origin.
        let box = CGRect(origin: .zero, size: naturalSize).applying(transform)
        let upright = transform.concatenating(CGAffineTransform(translationX: -box.minX, y: -box.minY))

        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: compositionTrack)
        layer.setTransform(upright, at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: composition.duration)
        instruction.layerInstructions = [layer]

        let video = AVMutableVideoComposition()
        video.renderSize = CGSize(width: even(box.width), height: even(box.height))
        video.frameDuration = CMTime(value: 1, timescale: fps)
        video.instructions = [instruction]

        try? FileManager.default.removeItem(at: output)
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw Handoff.error("The clip couldn't be exported.")
        }
        export.outputURL = output
        export.outputFileType = .mp4
        export.videoComposition = video
        export.shouldOptimizeForNetworkUse = true
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            export.exportAsynchronously { done.resume() }
        }
        guard export.status == .completed else {
            throw export.error ?? Handoff.error("The clip couldn't be exported.")
        }
    }

    private static func even(_ value: CGFloat) -> CGFloat {
        let n = Int(abs(value).rounded())
        return CGFloat(n - n % 2)
    }
}
