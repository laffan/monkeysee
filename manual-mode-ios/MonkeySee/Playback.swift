import AVFoundation
import SwiftUI
import UIKit

/// The player in the editor. It plays only between the trim handles and
/// jumps over the cuts, so playback shows the clip as it will be saved.
final class Playback: ObservableObject {
    let url: URL
    let player = AVPlayer()
    /// The current position, in seconds of the original.
    @Published private(set) var time: Double = 0
    @Published private(set) var isPlaying = false

    /// One frame of the exported clip.
    static let frame = 1.0 / Double(ClipExporter.fps)

    private var edit = ClipEdit(start: 0, end: 0)
    private var periodicObserver: Any?
    private var boundaryObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?

    init(url: URL) {
        self.url = url
        player.actionAtItemEnd = .pause
        periodicObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30),
                                                          queue: .main) { [weak self] t in
            guard let self, t.seconds.isFinite, self.player.rate != 0 else { return }
            self.time = t.seconds
        }
        statusObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            let playing = player.timeControlStatus != .paused
            DispatchQueue.main.async { self?.isPlaying = playing }
        }
        reload()
    }

    deinit {
        if let periodicObserver { player.removeTimeObserver(periodicObserver) }
        if let boundaryObserver { player.removeTimeObserver(boundaryObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    /// Where the player is right now: the live time while playing, or
    /// the frame scrubbed to while paused.
    var now: Double {
        let t = player.currentTime().seconds
        return player.rate != 0 && t.isFinite ? t : time
    }

    /// Opens the video again, for example after saving.
    func reload() {
        let item = AVPlayerItem(url: url)
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                             object: item, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.scrub(to: self.edit.start)
        }
        player.replaceCurrentItem(with: item)
        apply(edit)
        if edit.end > edit.start { scrub(to: min(max(time, edit.start), edit.end)) }
    }

    /// Lets go of the file so it can be moved or deleted.
    func release() {
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    /// Follows the trim and cuts: stops at the end handle and jumps over
    /// each cut while playing.
    func apply(_ edit: ClipEdit) {
        self.edit = edit
        if edit.end > edit.start {
            player.currentItem?.forwardPlaybackEndTime = CMTime(seconds: edit.end, preferredTimescale: 600)
        }
        if let boundaryObserver {
            player.removeTimeObserver(boundaryObserver)
            self.boundaryObserver = nil
        }
        let gaps = edit.removedInside
        if !gaps.isEmpty {
            let times = gaps.map { NSValue(time: CMTime(seconds: $0.lowerBound, preferredTimescale: 600)) }
            boundaryObserver = player.addBoundaryTimeObserver(forTimes: times, queue: .main) { [weak self] in
                self?.skipGap()
            }
        }
    }

    private func skipGap() {
        guard player.rate != 0 else { return }
        let now = player.currentTime().seconds
        guard let gap = edit.removedInside.first(where: { $0.lowerBound - 0.1 <= now && now < $0.upperBound }) else { return }
        player.seek(to: CMTime(seconds: gap.upperBound, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func togglePlay() {
        if player.rate != 0 {
            pause()
            return
        }
        guard player.currentItem != nil else { return }
        var from = time
        if !from.isFinite || from < edit.start || from >= edit.end - 0.05 {
            from = edit.start
        }
        // Starting inside a cut plays from the end of the cut.
        if let gap = edit.removedInside.first(where: { $0.contains(from) }) {
            from = gap.upperBound
        }
        player.seek(to: CMTime(seconds: from, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async { self?.player.play() }
        }
    }

    func pause() {
        player.pause()
        let t = player.currentTime().seconds
        if t.isFinite { time = t }
    }

    /// Shows the frame at `seconds` without playing.
    func scrub(to seconds: Double) {
        player.pause()
        time = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Moves by whole frames, staying inside the video.
    func step(frames: Int, duration: Double) {
        let target = (now + Double(frames) * Self.frame).clamped(0, max(0, duration - Self.frame))
        scrub(to: target)
    }
}

extension Double {
    func clamped(_ low: Double, _ high: Double) -> Double {
        Swift.min(Swift.max(self, low), high)
    }
}

/// The video alone, with no system controls, scaled to fit.
struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.backgroundColor = .black
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ view: PlayerLayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}

final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    // swiftlint:disable:next force_cast
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
