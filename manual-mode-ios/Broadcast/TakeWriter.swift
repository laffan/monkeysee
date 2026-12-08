import AVFoundation
import ImageIO
import ReplayKit

/// Writes the broadcast's video frames to a QuickTime movie with H.264.
///
/// ReplayKit only sends a frame when the screen changes, so the movie has
/// a variable frame rate here; the app makes it a constant 30 fps when it
/// exports the clip. The movie is written in one-second fragments, so if
/// iOS kills the extension mid-take, what was recorded can still be opened.
final class TakeWriter {
    enum Outcome {
        case saved
        case empty
        case failed(String)
    }

    private let url: URL
    private let skipSeconds: Double
    private let started = Date()

    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var sessionStarted = false
    private var framesAppended = 0
    private var lastTime = CMTime.invalid
    private var lastArrival = Date()
    private var failure: String?

    init(url: URL, skipSeconds: Double) {
        self.url = url
        self.skipSeconds = max(0, skipSeconds)
    }

    func append(_ buffer: CMSampleBuffer) {
        guard failure == nil,
              CMSampleBufferIsValid(buffer),
              CMSampleBufferDataIsReady(buffer),
              let pixels = CMSampleBufferGetImageBuffer(buffer) else { return }
        // The countdown: leave out the first seconds of the broadcast.
        guard Date().timeIntervalSince(started) >= skipSeconds else { return }

        let time = CMSampleBufferGetPresentationTimeStamp(buffer)
        guard time.isValid, time.isNumeric else { return }
        if lastTime.isValid, time <= lastTime { return }

        if writer == nil {
            do {
                try makeWriter(width: CVPixelBufferGetWidth(pixels),
                               height: CVPixelBufferGetHeight(pixels),
                               orientation: Self.orientation(of: buffer))
            } catch {
                failure = error.localizedDescription
                return
            }
        }
        guard let writer, let input else { return }
        if !sessionStarted {
            guard writer.startWriting() else {
                failure = writer.error?.localizedDescription ?? "The video file couldn't be started."
                return
            }
            writer.startSession(atSourceTime: time)
            sessionStarted = true
        }
        // Real-time input: if the encoder is busy, drop this frame.
        guard input.isReadyForMoreMediaData else { return }
        if input.append(buffer) {
            framesAppended += 1
            lastTime = time
            lastArrival = Date()
        } else {
            failure = writer.error?.localizedDescription ?? "A frame couldn't be written."
        }
    }

    /// Finishes the file and waits for it (up to a few seconds).
    func finish() -> Outcome {
        guard let writer, let input, sessionStarted, framesAppended > 0 else {
            if let writer, writer.status == .writing { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: url)
            if let failure { return .failed(failure) }
            return .empty
        }
        input.markAsFinished()
        // Hold the last frame until the moment the take was stopped.
        let held = CMTime(seconds: Date().timeIntervalSince(lastArrival), preferredTimescale: 600)
        writer.endSession(atSourceTime: CMTimeAdd(lastTime, held))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        if done.wait(timeout: .now() + 8) == .timedOut {
            return .failed("The video file took too long to finish; it may be cut short.")
        }
        if writer.status == .completed { return .saved }
        return .failed(writer.error?.localizedDescription ?? failure ?? "The video file couldn't be finished.")
    }

    // MARK: Setup

    private func makeWriter(width: Int, height: Int, orientation: CGImagePropertyOrientation) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: 1, preferredTimescale: 600)
        // About the same bits per pixel as the Mac app's 12 Mbps at 2560 x 1600.
        let bitRate = max(4_000_000, width * height * 3)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoMaxKeyFrameIntervalKey: 60,
            ] as [String: Any],
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        input.transform = Self.transform(for: orientation, width: CGFloat(width), height: CGFloat(height))
        guard writer.canAdd(input) else {
            throw Handoff.error("The video writer refused its input.")
        }
        writer.add(input)
        self.writer = writer
        self.input = input
    }

    /// ReplayKit sends frames in the screen's native (portrait) layout and
    /// says in an attachment how they should be turned for display.
    private static func orientation(of buffer: CMSampleBuffer) -> CGImagePropertyOrientation {
        guard let number = CMGetAttachment(buffer, key: RPVideoSampleOrientationKey as CFString,
                                           attachmentModeOut: nil) as? NSNumber,
              let orientation = CGImagePropertyOrientation(rawValue: number.uint32Value) else { return .up }
        return orientation
    }

    /// The display transform for a frame of `width` x `height` pixels, with
    /// the translation that keeps the turned frame at the origin.
    static func transform(for orientation: CGImagePropertyOrientation, width: CGFloat, height: CGFloat) -> CGAffineTransform {
        switch orientation {
        case .right, .rightMirrored:
            // Turn 90 degrees clockwise.
            return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: height, ty: 0)
        case .left, .leftMirrored:
            // Turn 90 degrees counterclockwise.
            return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: width)
        case .down, .downMirrored:
            return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: width, ty: height)
        default:
            return .identity
        }
    }
}
