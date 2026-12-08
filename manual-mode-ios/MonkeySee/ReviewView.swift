import AVFoundation
import AVKit
import SwiftUI
import UIKit

/// Plays a finished take with a trim bar under it. Save exports the part
/// between the yellow handles as the feature's clip; Discard deletes the
/// take. The iOS counterpart of the Mac app's trim window.
struct ReviewView: View {
    @ObservedObject var model: AppModel
    let take: Take

    @StateObject private var playback: Playback
    @State private var duration: Double = 0
    @State private var start: Double = 0
    @State private var end: Double = 0
    @State private var thumbnails: [UIImage] = []
    @State private var chosenFeatureID: UUID?
    @State private var loading = true
    @State private var saving = false
    @State private var message: String?
    @State private var confirmDiscard = false

    init(model: AppModel, take: Take) {
        self.model = model
        self.take = take
        _playback = StateObject(wrappedValue: Playback(url: take.videoURL))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                VideoPlayer(player: playback.player)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                if duration > 0 {
                    TrimBar(duration: duration, start: $start, end: $end, thumbnails: thumbnails) { time in
                        playback.scrub(to: time)
                    }
                    rangeLabel
                } else if !loading {
                    Text("This take couldn't be opened, or it's empty.")
                        .foregroundStyle(.secondary)
                }

                details
            }
            .padding()
            .navigationTitle("Trim “\(displayName)”")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Discard", role: .destructive) { confirmDiscard = true }
                        .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Save") { save() }
                            .bold()
                            .disabled(duration <= 0 || saveFeatureName == nil)
                    }
                }
            }
            .confirmationDialog("Discard this take?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard", role: .destructive) {
                    playback.stop()
                    model.discard(take)
                }
            } message: {
                Text("The recording is deleted.")
            }
        }
        .interactiveDismissDisabled()
        .task { await load() }
        .onChange(of: start) { _, _ in updateRange() }
        .onChange(of: end) { _, _ in updateRange() }
        .onDisappear { playback.stop() }
    }

    // MARK: Parts

    private var rangeLabel: some View {
        HStack {
            Text(Self.format(start))
            Spacer()
            Text(String(format: "%.1f s", end - start)).bold()
            Spacer()
            Text(Self.format(end))
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            if take.interrupted {
                Label("The recording stopped unexpectedly. This is what was saved.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if take.manifest.featureID == nil && model.featureName(of: take) == nil {
                Picker("Save as", selection: $chosenFeatureID) {
                    Text("Choose a feature").tag(UUID?.none)
                    ForEach(model.features) { feature in
                        Text(feature.name).tag(Optional(feature.id))
                    }
                }
            }
            if let name = saveFeatureName {
                Text(destinationText(featureName: name))
                    .foregroundStyle(.secondary)
            }
            if let message {
                Text(message).foregroundStyle(.red)
            }
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Names

    private var displayName: String {
        saveFeatureName ?? "take"
    }

    private var projectName: String {
        take.manifest.projectName ?? model.currentProject?.name ?? "clips"
    }

    /// The feature the take was recorded for, or the one picked here for a
    /// broadcast started outside monkeysee.
    private var saveFeatureName: String? {
        if let name = model.featureName(of: take) { return name }
        if let id = chosenFeatureID { return model.feature(id)?.name }
        return nil
    }

    private func destinationText(featureName: String) -> String {
        let url = model.outputURL(featureName: featureName, projectName: projectName)
        let path = "monkeysee › \(url.deletingLastPathComponent().lastPathComponent) › \(url.lastPathComponent)"
        if FileManager.default.fileExists(atPath: url.path) {
            return "Saves to \(path), replacing the clip there."
        }
        return "Saves to \(path) in Files."
    }

    private func updateRange() {
        playback.range = min(start, end)...max(start, end)
    }

    // MARK: Loading and saving

    private func load() async {
        let asset = AVURLAsset(url: take.videoURL)
        let seconds = (try? await asset.load(.duration).seconds) ?? 0
        guard seconds.isFinite, seconds > 0 else {
            loading = false
            return
        }
        duration = seconds
        start = 0
        end = seconds
        playback.range = 0...seconds
        loading = false

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 180, height: 180)
        let count = 10
        var images: [UIImage] = []
        for i in 0..<count {
            let time = CMTime(seconds: seconds * (Double(i) + 0.5) / Double(count), preferredTimescale: 600)
            if let image = try? await generator.image(at: time).image {
                images.append(UIImage(cgImage: image))
            }
        }
        thumbnails = images
    }

    private func save() {
        guard let featureName = saveFeatureName else { return }
        playback.stop()
        saving = true
        message = nil
        let range = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                end: CMTime(seconds: min(end, duration), preferredTimescale: 600))
        Task { @MainActor in
            do {
                _ = try await model.save(take, range: range, featureName: featureName, projectName: projectName)
            } catch {
                message = "Couldn't save the clip: \(error.localizedDescription)"
                saving = false
            }
        }
    }

    private static func format(_ seconds: Double) -> String {
        let whole = Int(seconds)
        let tenths = Int((seconds - Double(whole)) * 10)
        return String(format: "%d:%02d.%d", whole / 60, whole % 60, tenths)
    }
}

/// The player for a take. Plays only between the trim handles and goes
/// back to the start handle at the end.
final class Playback: ObservableObject {
    let player: AVPlayer
    var range: ClosedRange<Double> = 0...0 {
        didSet {
            player.currentItem?.forwardPlaybackEndTime = CMTime(seconds: range.upperBound, preferredTimescale: 600)
            let now = player.currentTime().seconds
            if now.isFinite, now < range.lowerBound || now > range.upperBound { scrub(to: range.lowerBound) }
        }
    }

    private var endObserver: NSObjectProtocol?

    init(url: URL) {
        player = AVPlayer(url: url)
        player.actionAtItemEnd = .pause
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                             object: player.currentItem, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.scrub(to: self.range.lowerBound)
        }
    }

    deinit {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    /// Shows the frame at `seconds` without playing.
    func scrub(to seconds: Double) {
        player.pause()
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stop() {
        player.pause()
    }
}
