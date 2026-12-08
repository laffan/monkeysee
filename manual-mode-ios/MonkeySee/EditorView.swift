import AVFoundation
import AVKit
import SwiftUI
import UIKit

/// Plays a take or a saved clip's original with the trim bar under it.
/// The yellow handles trim the start and end; Cut adds a red part that is
/// left out of the middle. Keys pressed on a keyboard (or picked with the
/// Keys button) become captions on their own track, shown in a pill like
/// the Mac app's overlay. Save exports the rest as the feature's clip.
///
/// A new take opens here after recording (Discard deletes it). A saved
/// clip opens here from the Clips list, with its trim and cuts as they
/// were saved, so they can be changed and saved again.
struct EditorView: View {
    enum Source {
        case take(Take)
        case clip(SavedClip)
    }

    @ObservedObject var model: AppModel
    let source: Source

    @StateObject private var playback: Playback
    @StateObject private var keys = KeyListener()
    @Environment(\.displayScale) private var displayScale
    @State private var duration: Double = 0
    @State private var edit = ClipEdit(start: 0, end: 0)
    @State private var savedEdit: ClipEdit?
    @State private var selectedCut: UUID?
    @State private var selectedCaption: UUID?
    /// The caption added last, which a repeated modifier tap counts up.
    @State private var lastCaptionID: UUID?
    @State private var keyEntry: KeyEntry?
    /// The video's size in pixels, the right way up.
    @State private var videoSize: CGSize = .zero
    @State private var thumbnails: [UIImage] = []
    @State private var chosenFeatureID: UUID?
    @State private var loading = true
    @State private var saving = false
    @State private var message: String?
    @State private var confirmDiscard = false
    @State private var confirmClose = false

    private enum KeyEntry: Identifiable {
        case add
        case change(UUID)

        var id: String {
            switch self {
            case .add: return "add"
            case .change(let id): return id.uuidString
            }
        }
    }

    init(model: AppModel, source: Source) {
        self.model = model
        self.source = source
        let url: URL
        switch source {
        case .take(let take): url = take.videoURL
        case .clip(let clip): url = clip.sourceURL
        }
        _playback = StateObject(wrappedValue: Playback(url: url))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                VideoPlayer(player: playback.player) { captionPreview }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                if duration > 0 {
                    TrimBar(duration: duration,
                            edit: $edit,
                            selectedCut: $selectedCut,
                            thumbnails: thumbnails,
                            playhead: playback.time) { time in
                        playback.scrub(to: time)
                    }
                    CaptionTrack(duration: duration,
                                 captions: $edit.captions,
                                 selected: $selectedCaption) { time in
                        playback.scrub(to: time)
                    }
                    controls
                } else if !loading {
                    Text("This video couldn't be opened, or it's empty.")
                        .foregroundStyle(.secondary)
                }

                details
            }
            .padding()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { leadingButton }
                ToolbarItem(placement: .confirmationAction) { saveButton }
            }
            .confirmationDialog(discardTitle, isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button(discardButton, role: .destructive) { discard() }
            } message: {
                Text(discardMessage)
            }
            .sheet(item: $keyEntry) { entry in
                keyEntrySheet(entry)
            }
            .confirmationDialog("Close without saving?", isPresented: $confirmClose, titleVisibility: .visible) {
                Button("Close without saving", role: .destructive) { close() }
            } message: {
                Text("Your changes to the trim and cuts are lost. The saved clip stays as it was.")
            }
        }
        .interactiveDismissDisabled()
        .task { await load() }
        .onChange(of: edit) { _, newValue in playback.apply(newValue) }
        .onChange(of: selectedCut) { _, id in if id != nil { selectedCaption = nil } }
        .onChange(of: selectedCaption) { _, id in if id != nil { selectedCut = nil } }
        .onChange(of: keyEntry?.id) { _, id in keys.paused = id != nil }
        .onAppear {
            keys.onKeys = { caps, count in addCaption(caps, count: count) }
        }
        .onDisappear {
            keys.onKeys = nil
            playback.release()
        }
    }

    // MARK: Parts

    @ViewBuilder
    private var leadingButton: some View {
        switch source {
        case .take:
            Button("Discard", role: .destructive) { confirmDiscard = true }
                .disabled(saving)
        case .clip:
            Button("Close") {
                if duration > 0 && edit != savedEdit { confirmClose = true } else { close() }
            }
            .disabled(saving)
        }
    }

    @ViewBuilder
    private var saveButton: some View {
        if saving {
            ProgressView()
        } else {
            Button("Save") { save() }
                .bold()
                .disabled(duration <= 0 || saveFeatureName == nil || edit.keptDuration <= 0 || isUnchangedClip)
        }
    }

    private var controls: some View {
        VStack(spacing: 8) {
            HStack {
                Text(Self.format(edit.start))
                Spacer()
                Text("Clip \(Self.format(edit.keptDuration))").bold()
                Spacer()
                Text(Self.format(edit.end))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button {
                    playback.togglePlay()
                } label: {
                    Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 28)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")

                if let id = selectedCaption {
                    Button {
                        keyEntry = .change(id)
                    } label: {
                        Label("Change", systemImage: "keyboard")
                    }
                    .buttonStyle(.bordered)
                    Button(role: .destructive) {
                        edit.captions.removeAll { $0.id == id }
                        selectedCaption = nil
                    } label: {
                        Label("Remove", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    Button("Done") { selectedCaption = nil }
                        .buttonStyle(.bordered)
                } else if let id = selectedCut {
                    Button(role: .destructive) {
                        edit.cuts.removeAll { $0.id == id }
                        selectedCut = nil
                    } label: {
                        Label("Remove cut", systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(.bordered)
                    Button("Done") { selectedCut = nil }
                        .buttonStyle(.bordered)
                } else {
                    Button {
                        addCut()
                    } label: {
                        Label("Cut", systemImage: "scissors")
                    }
                    .buttonStyle(.bordered)
                    Button {
                        keyEntry = .add
                    } label: {
                        Label("Keys", systemImage: "keyboard")
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                if case .clip(let clip) = source {
                    ShareLink(item: clip.url) { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("Share clip")
                    Button(role: .destructive) {
                        confirmDiscard = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel("Delete clip")
                    .disabled(saving)
                }
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            if selectedCut != nil {
                Text("Drag the white handles to set the part to cut out. Tap another red part to pick it.")
                    .foregroundStyle(.secondary)
            } else if selectedCaption != nil {
                Text("Drag the keys to move them, or their white handles to change how long they show.")
                    .foregroundStyle(.secondary)
            } else if duration > 0 {
                Text(keys.keyboardConnected
                     ? "Press a shortcut to show it from the white line, or while it plays. Cut leaves out a part in the middle."
                     : "Keys adds a shortcut caption at the white line; with a keyboard connected, just press it. Cut leaves out a part in the middle.")
                    .foregroundStyle(.secondary)
            }
            if case .take(let take) = source, take.interrupted {
                Label("The recording stopped unexpectedly. This is what was saved.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if case .clip(let clip) = source, clip.original == nil {
                Text("This clip was saved before monkeysee kept originals, so it's edited from the clip itself. What was trimmed off before can't come back.")
                    .foregroundStyle(.secondary)
            }
            if needsFeaturePicker {
                Picker("Save as", selection: $chosenFeatureID) {
                    Text("Choose a feature").tag(UUID?.none)
                    ForEach(model.features) { feature in
                        Text(feature.name).tag(Optional(feature.id))
                    }
                }
            }
            if let text = destinationText {
                Text(text).foregroundStyle(.secondary)
            }
            if let message {
                Text(message).foregroundStyle(.red)
            }
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The caption at the playhead, drawn over the video where the export
    /// puts it.
    private var captionPreview: some View {
        GeometryReader { geo in
            let t = playback.time
            if videoSize.width > 0,
               let caption = edit.captions.last(where: { $0.start <= t && t < $0.end }) {
                let fit = aspectFit(videoSize, in: geo.size)
                let points = videoSize.width / max(displayScale, 1)
                let s = fit.width / points
                ZStack(alignment: .bottom) {
                    Color.clear
                    KeyCaptionPill(caps: caption.caps, count: caption.count)
                        .scaleEffect(s, anchor: .bottom)
                        .padding(.bottom, KeyCaptionPill.bottomInset * s)
                }
                .frame(width: fit.width, height: fit.height)
                .position(x: fit.midX, y: fit.midY)
                .allowsHitTesting(false)
            }
        }
    }

    private func aspectFit(_ size: CGSize, in box: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return CGRect(origin: .zero, size: box) }
        let s = min(box.width / size.width, box.height / size.height)
        let w = size.width * s, h = size.height * s
        return CGRect(x: (box.width - w) / 2, y: (box.height - h) / 2, width: w, height: h)
    }

    @ViewBuilder
    private func keyEntrySheet(_ entry: KeyEntry) -> some View {
        switch entry {
        case .add:
            KeyEntrySheet(title: "Add keys", initial: []) { caps in
                addCaption(caps, count: 0)
            }
        case .change(let id):
            KeyEntrySheet(title: "Change keys",
                          initial: edit.captions.first(where: { $0.id == id })?.caps ?? []) { caps in
                if let i = edit.captions.firstIndex(where: { $0.id == id }) {
                    edit.captions[i].caps = caps
                    edit.captions[i].count = 0
                }
            }
        }
    }

    // MARK: Names

    private var title: String {
        switch source {
        case .take: return "Trim “\(saveFeatureName ?? "take")”"
        case .clip(let clip): return "Edit “\(model.displayName(of: clip))”"
        }
    }

    private var needsFeaturePicker: Bool {
        guard case .take(let take) = source else { return false }
        return model.featureName(of: take) == nil
    }

    /// The feature the take was recorded for, or the one picked here for a
    /// broadcast started outside monkeysee. A saved clip keeps its name.
    private var saveFeatureName: String? {
        switch source {
        case .clip(let clip):
            return clip.name
        case .take(let take):
            if let name = model.featureName(of: take) { return name }
            if let id = chosenFeatureID { return model.feature(id)?.name }
            return nil
        }
    }

    private var takeProjectName: String {
        if case .take(let take) = source, let name = take.manifest.projectName { return name }
        return model.currentProject?.name ?? "clips"
    }

    private var destination: URL? {
        switch source {
        case .clip(let clip): return clip.url
        case .take: return saveFeatureName.map { model.outputURL(featureName: $0, projectName: takeProjectName) }
        }
    }

    private var destinationText: String? {
        guard let url = destination else { return nil }
        let path = "monkeysee › \(url.deletingLastPathComponent().lastPathComponent) › \(url.lastPathComponent)"
        if case .take = source, FileManager.default.fileExists(atPath: url.path) {
            return "Saves to \(path) in Files, replacing the clip there."
        }
        return "Saves to \(path) in Files."
    }

    /// A clip with an original and nothing changed has nothing to save.
    private var isUnchangedClip: Bool {
        if case .clip(let clip) = source, clip.original != nil { return edit == savedEdit }
        return false
    }

    private var discardTitle: String {
        if case .clip = source { return "Delete this clip?" }
        return "Discard this take?"
    }

    private var discardButton: String {
        if case .clip = source { return "Delete clip" }
        return "Discard"
    }

    private var discardMessage: String {
        if case .clip = source { return "The clip and its original recording are deleted." }
        return "The recording is deleted."
    }

    // MARK: Editing

    /// Adds a caption at the playhead (or where it's playing), or counts up
    /// the last one when a modifier is tapped again.
    private func addCaption(_ caps: [String], count: Int) {
        guard duration > 0, !saving else { return }
        let now = playback.now
        if count > 1, let id = lastCaptionID,
           let i = edit.captions.firstIndex(where: { $0.id == id }), edit.captions[i].caps == caps {
            edit.captions[i].count = count
            edit.captions[i].end = max(edit.captions[i].end, min(duration, now + KeyCaption.defaultLength))
            return
        }
        let start = min(max(0, now), max(0, duration - CaptionTrack.minimumLength))
        let caption = KeyCaption(start: start, end: min(duration, start + KeyCaption.defaultLength),
                                 caps: caps, count: count)
        edit.captions.append(caption)
        lastCaptionID = caption.id
        if !playback.isPlaying { selectedCaption = caption.id }
    }

    /// Adds a one-second cut starting at the white playhead line, or picks
    /// the cut the line is already in.
    private func addCut() {
        let minimum = TrimBar.minimumCut
        var start = playback.time
        if !(start >= edit.start && start < edit.end - minimum) {
            start = edit.start + (edit.end - edit.start) / 2
        }
        if let inside = edit.cuts.first(where: { $0.start <= start && start < $0.end }) {
            selectedCut = inside.id
            return
        }
        let cut = Cut(start: start, end: min(edit.end, start + 1))
        guard cut.end - cut.start >= minimum else { return }
        edit.cuts.append(cut)
        selectedCut = cut.id
    }

    // MARK: Loading and saving

    private func load() async {
        let asset = AVURLAsset(url: playback.url)
        let seconds = (try? await asset.load(.duration))?.seconds ?? 0
        guard seconds.isFinite, seconds > 0 else {
            loading = false
            return
        }
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let loaded = try? await track.load(.naturalSize, .preferredTransform) {
            let box = CGRect(origin: .zero, size: loaded.0).applying(loaded.1)
            videoSize = CGSize(width: abs(box.width), height: abs(box.height))
        }
        var initial = ClipEdit(start: 0, end: seconds)
        if case .clip(let clip) = source, clip.original != nil,
           let stored = ClipLibrary.loadEdit(forClip: clip.url) {
            initial = stored.clamped(to: seconds)
        }
        duration = seconds
        edit = initial
        savedEdit = initial
        playback.apply(initial)
        playback.scrub(to: initial.start)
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
        playback.release()
        saving = true
        message = nil
        let edit = self.edit.clamped(to: duration)
        let project = takeProjectName
        let source = self.source
        let scale = displayScale
        Task { @MainActor in
            do {
                switch source {
                case .take(let take):
                    try await model.save(take, edit: edit, featureName: featureName, projectName: project, scale: scale)
                case .clip(let clip):
                    try await model.save(clip, edit: edit, scale: scale)
                }
            } catch {
                message = "Couldn't save the clip: \(error.localizedDescription)"
                saving = false
                playback.reload()
            }
        }
    }

    private func discard() {
        playback.release()
        switch source {
        case .take(let take): model.discard(take)
        case .clip(let clip): model.delete(clip)
        }
    }

    private func close() {
        playback.release()
        model.activeSheet = nil
    }

    static func format(_ seconds: Double) -> String {
        let total = max(0, seconds)
        let whole = Int(total)
        let tenths = min(9, Int((total - Double(whole)) * 10))
        return String(format: "%d:%02d.%d", whole / 60, whole % 60, tenths)
    }
}

/// The player in the editor. It plays only between the trim handles and
/// jumps over the cuts, so playback shows the clip as it will be saved.
final class Playback: ObservableObject {
    let url: URL
    let player = AVPlayer()
    /// The current position, in seconds of the original.
    @Published private(set) var time: Double = 0
    @Published private(set) var isPlaying = false

    /// Where the player is right now: the live time while playing, or
    /// the frame scrubbed to while paused.
    var now: Double {
        let t = player.currentTime().seconds
        return player.rate != 0 && t.isFinite ? t : time
    }

    private var edit = ClipEdit(start: 0, end: 0)
    private var periodicObserver: Any?
    private var boundaryObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?

    init(url: URL) {
        self.url = url
        player.actionAtItemEnd = .pause
        periodicObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 15),
                                                          queue: .main) { [weak self] t in
            guard let self, t.seconds.isFinite else { return }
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

    /// Opens the video again, for example after a failed save.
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
            player.pause()
            return
        }
        var from = player.currentTime().seconds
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

    /// Shows the frame at `seconds` without playing.
    func scrub(to seconds: Double) {
        player.pause()
        time = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }
}
