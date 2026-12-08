import AVFoundation
import QuartzCore
import UIKit

/// Turns the kept parts of a take into the finished clip: an H.264 mp4 at
/// a constant 30 fps, the right way up, at the screen's own pixel size,
/// with the key captions drawn in.
///
/// Unlike the Mac app, every clip is exported, trimmed or not: the take
/// from the broadcast extension has a variable frame rate and is stored
/// turned, so it always needs one pass to match agent mode's clips.
enum ClipExporter {
    static let fps: Int32 = 30

    /// `captions` are in seconds of the clip; `scale` is pixels per point,
    /// so the captions come out at the HUD's size in points.
    static func export(source: URL, segments: [CMTimeRange], captions: [TimedCaption] = [],
                       scale: CGFloat = 3, to output: URL) async throws {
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
        if !captions.isEmpty {
            video.animationTool = try await captionTool(captions, renderSize: video.renderSize, scale: scale)
        }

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

    /// Layers that show each caption's pill at its time, fading in and out
    /// like the HUD, over the video.
    private static func captionTool(_ captions: [TimedCaption], renderSize: CGSize,
                                    scale: CGFloat) async throws -> AVVideoCompositionCoreAnimationTool {
        let images: [CGImage?] = await MainActor.run {
            captions.map { KeyCaptionPill.image(caps: $0.caption.caps, count: $0.caption.count, scale: scale) }
        }
        let parent = CALayer()
        parent.frame = CGRect(origin: .zero, size: renderSize)
        let videoLayer = CALayer()
        videoLayer.frame = parent.frame
        parent.addSublayer(videoLayer)

        // Core Animation here puts the origin at the bottom left of the frame.
        let bottom = (KeyCaptionPill.bottomInset - KeyCaptionPill.renderPadding) * scale
        let drop = 12 * scale
        for (timed, image) in zip(captions, images) {
            guard let image else { continue }
            let length = timed.end - timed.start
            guard length > 0 else { continue }
            let size = CGSize(width: CGFloat(image.width), height: CGFloat(image.height))
            let layer = CALayer()
            layer.contents = image
            layer.contentsGravity = .resize
            layer.frame = CGRect(x: ((renderSize.width - size.width) / 2).rounded(), y: bottom,
                                 width: size.width, height: size.height)
            layer.opacity = 0

            let fade = min(0.18 / length, 0.5)
            let keyTimes: [NSNumber] = [0, NSNumber(value: fade), NSNumber(value: 1 - fade), 1]
            let opacity = CAKeyframeAnimation(keyPath: "opacity")
            opacity.values = [0, 1, 1, 0]
            opacity.keyTimes = keyTimes
            let rise = CAKeyframeAnimation(keyPath: "position.y")
            let y = layer.position.y
            rise.values = [y - drop, y, y, y - drop]
            rise.keyTimes = keyTimes
            let group = CAAnimationGroup()
            group.animations = [opacity, rise]
            group.beginTime = timed.start <= 0 ? AVCoreAnimationBeginTimeAtZero : timed.start
            group.duration = length
            group.fillMode = .both
            group.isRemovedOnCompletion = false
            layer.add(group, forKey: "show")
            parent.addSublayer(layer)
        }
        return AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: videoLayer, in: parent)
    }

    private static func even(_ value: CGFloat) -> CGFloat {
        let n = Int(abs(value).rounded())
        return CGFloat(n - n % 2)
    }
}
