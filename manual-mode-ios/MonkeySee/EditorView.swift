import AVFoundation
import SwiftUI
import UIKit

/// The main area of the app: a take or a saved clip, played without the
/// system controls, over a timeline.
///
/// The timeline has a time ruler, the trim bar (yellow handles trim the
/// start and end, red parts are cut out of the middle) and the Keys track
/// (shortcut captions shown in a pill like the Mac app's overlay). Save
/// exports the kept parts as the feature's clip, with the captions drawn
/// in. A saved clip keeps its original, so all of it can be changed later.
///
/// With a hardware keyboard: space plays, ← → step a frame, ⌘← ⌘→ go to
/// the trim's start and end, ⌘B cuts, ⌫ removes what's picked, ⌘Z and ⇧⌘Z
/// undo and redo, ⌘S saves, ⇧⌘K captures keys. While keys are captured,
/// every shortcut pressed becomes a caption instead (space still plays).
struct EditorView: View {
    typealias Source = EditorSource

    @ObservedObject var model: AppModel
    let source: Source

    @StateObject private var playback: Playback
    @StateObject private var keys = KeyListener()
    @Environment(\.displayScale) private var displayScale
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var duration: Double = 0
    @State private var edit = ClipEdit(start: 0, end: 0)
    /// The edit as it was opened or last saved.
    @State private var savedEdit: ClipEdit?
    @State private var selectedCut: UUID?
    @State private var selectedCaption: UUID?
    /// The caption added last, which a repeated modifier tap counts up.
    @State private var lastCaptionID: UUID?
    @State private var keyEntry: KeyEntry?
    @State private var capturingKeys = false
    /// The video's size in pixels, the right way up.
    @State private var videoSize: CGSize = .zero
    @State private var thumbnails: [UIImage] = []
    @State private var chosenFeatureID: UUID?
    @State private var loading = true
    @State private var saving = false
    @State private var message: String?
    @State private var confirmDiscard = false

    // Undo: changes closer together than `coalesceSeconds` (a drag) are one step.
    @State private var undoStack: [ClipEdit] = []
    @State private var redoStack: [ClipEdit] = []
    @State private var lastChange = Date.distantPast
    /// An edit set by undo, redo, revert or loading, not to be recorded.
    @State private var historyTarget: ClipEdit?
    private static let coalesceSeconds: TimeInterval = 0.6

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

    private var regular: Bool { sizeClass == .regular }
    private var ready: Bool { duration > 0 && !saving }
    private var hasChanges: Bool { savedEdit != nil && edit != savedEdit }

    var body: some View {
        VStack(spacing: 0) {
            stage
            Divider()
            timelinePanel
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarRole(.editor)
        .toolbar { toolbarContent }
        .confirmationDialog(discardTitle, isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button(discardButton, role: .destructive) { discard() }
        } message: {
            Text(discardMessage)
        }
        .sheet(item: $keyEntry) { entry in
            keyEntrySheet(entry)
        }
        .task { await load() }
        .onChange(of: edit) { old, new in editChanged(from: old, to: new) }
        .onChange(of: selectedCut) { _, id in if id != nil { selectedCaption = nil } }
        .onChange(of: selectedCaption) { _, id in if id != nil { selectedCut = nil } }
        .onChange(of: keyEntry?.id) { _, _ in updateListening() }
        .onChange(of: capturingKeys) { _, _ in updateListening() }
        .onChange(of: saving) { _, _ in updateListening() }
        .onChange(of: keys.keyboardConnected) { _, connected in if !connected { capturingKeys = false } }
        .onAppear {
            keys.onKeys = { caps, count in addCaption(caps, count: count) }
            updateListening()
        }
        .onDisappear {
            keys.onKeys = nil
            playback.release()
            model.editorHasChanges = false
        }
        .sensoryFeedback(.impact(weight: .light), trigger: edit.cuts.count)
        .sensoryFeedback(.impact(weight: .light), trigger: edit.captions.count)
    }

    // MARK: Stage

    private var stage: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                PlayerSurface(player: playback.player)
                captionPreview(in: geo.size)
                if loading {
                    ProgressView().tint(.white)
                } else if duration <= 0 {
                    Label("This video couldn't be opened, or it's empty.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.white)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { if ready { playback.togglePlay() } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) {
            if capturingKeys {
                Label("Capturing keys", systemImage: "record.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.red.opacity(0.85)))
                    .padding(12)
                    .transition(.opacity)
            }
        }
        .overlay {
            if saving {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Saving…").font(.callout.weight(.medium))
                }
                .padding(20)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: capturingKeys)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Video")
        .accessibilityAction(named: playback.isPlaying ? "Pause" : "Play") { if ready { playback.togglePlay() } }
    }

    /// The caption at the playhead, drawn over the video where the export
    /// puts it.
    @ViewBuilder
    private func captionPreview(in size: CGSize) -> some View {
        let t = playback.time
        if videoSize.width > 0,
           let caption = edit.captions.last(where: { $0.start <= t && t < $0.end }) {
            let fit = aspectFit(videoSize, in: size)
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

    private func aspectFit(_ size: CGSize, in box: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return CGRect(origin: .zero, size: box) }
        let s = min(box.width / size.width, box.height / size.height)
        let w = size.width * s, h = size.height * s
        return CGRect(x: (box.width - w) / 2, y: (box.height - h) / 2, width: w, height: h)
    }

    // MARK: Timeline

    private var timelinePanel: some View {
        VStack(spacing: regular ? 12 : 8) {
            transportRow
            if duration > 0 {
                VStack(spacing: 6) {
                    TimeRuler(duration: duration) { scrub(to: $0) }
                    TrimBar(duration: duration,
                            edit: $edit,
                            selectedCut: $selectedCut,
                            thumbnails: thumbnails,
                            playhead: playback.time,
                            barHeight: regular ? 64 : 52) { scrub(to: $0) }
                    CaptionTrack(duration: duration,
                                 captions: $edit.captions,
                                 selected: $selectedCaption,
                                 trackHeight: regular ? 36 : 30) { scrub(to: $0) }
                }
                .disabled(saving)
            }
            actionRow
            footer
        }
        .padding(.horizontal, regular ? 20 : 12)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(.bar)
    }

    private var transportRow: some View {
        HStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(Self.format(playback.time))
                    .font((regular ? Font.title3 : Font.body).monospacedDigit().weight(.semibold))
                Text("Clip \(Self.format(edit.keptDuration))")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)

            HStack(spacing: regular ? 14 : 4) {
                transportButton("backward.end.fill", "Go to start", shortcut(.leftArrow, .command)) {
                    scrub(to: edit.start)
                }
                transportButton("backward.frame.fill", "Back one frame", shortcut(.leftArrow)) {
                    playback.step(frames: -1, duration: duration)
                }
                Button {
                    playback.togglePlay()
                } label: {
                    Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title2)
                        .frame(width: 48, height: 40)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .keyboardShortcut(.space, modifiers: [])
                .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
                transportButton("forward.frame.fill", "Forward one frame", shortcut(.rightArrow)) {
                    playback.step(frames: 1, duration: duration)
                }
                transportButton("forward.end.fill", "Go to end", shortcut(.rightArrow, .command)) {
                    scrub(to: max(edit.start, edit.end - Playback.frame))
                }
            }
            .disabled(!ready)

            HStack(spacing: regular ? 14 : 4) {
                transportButton("arrow.uturn.backward", "Undo", shortcut("z", .command)) { undo() }
                    .disabled(undoStack.isEmpty || saving)
                transportButton("arrow.uturn.forward", "Redo", shortcut("z", [.command, .shift])) { redo() }
                    .disabled(redoStack.isEmpty || saving)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func transportButton(_ systemImage: String, _ label: String, _ shortcut: KeyboardShortcut?,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(regular ? .title3 : .body)
                .frame(width: regular ? 40 : 34, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .hoverEffect(.highlight)
        .keyboardShortcut(shortcut)
        .accessibilityLabel(label)
    }

    private var actionRow: some View {
        HStack(spacing: 10) {
            if let cut = edit.cuts.first(where: { $0.id == selectedCut }) {
                selectionLabel("scissors", tint: .red, title: "Cut", start: cut.start, end: cut.end)
                Spacer(minLength: 8)
                Button(role: .destructive) { removeSelection() } label: {
                    Label("Remove cut", systemImage: "trash")
                }
                .keyboardShortcut(shortcut(.delete))
                Button("Done") { deselect() }
                    .keyboardShortcut(shortcut(.escape))
            } else if let caption = edit.captions.first(where: { $0.id == selectedCaption }) {
                selectionLabel("keyboard", tint: .accentColor, title: caption.label, start: caption.start, end: caption.end)
                Spacer(minLength: 8)
                Button { keyEntry = .change(caption.id) } label: {
                    Label("Change keys", systemImage: "pencil")
                }
                Button(role: .destructive) { removeSelection() } label: {
                    Label("Remove", systemImage: "trash")
                }
                .keyboardShortcut(shortcut(.delete))
                Button("Done") { deselect() }
                    .keyboardShortcut(shortcut(.escape))
            } else {
                Button { addCut() } label: {
                    Label("Cut", systemImage: "scissors")
                }
                .keyboardShortcut(shortcut("b", .command))
                Button { keyEntry = .add } label: {
                    Label("Add keys", systemImage: "plus")
                }
                Spacer(minLength: 8)
            }
            captureToggle
        }
        .buttonStyle(.bordered)
        .controlSize(regular ? .regular : .small)
        .labelStyle(regular ? AnyLabelStyle(.titleAndIcon) : AnyLabelStyle(.iconOnly))
        .disabled(!ready)
    }

    private var captureToggle: some View {
        Toggle(isOn: $capturingKeys) {
            Label(capturingKeys ? "Capturing keys" : "Capture keys",
                  systemImage: capturingKeys ? "record.circle.fill" : "keyboard")
        }
        .toggleStyle(.button)
        .tint(.red)
        .disabled(!keys.keyboardConnected)
        .keyboardShortcut(capturingKeys ? nil : KeyboardShortcut("k", modifiers: [.command, .shift]))
        .accessibilityHint(keys.keyboardConnected
                           ? "While on, shortcuts you press become captions."
                           : "Connect a keyboard to capture keys.")
    }

    private func selectionLabel(_ systemImage: String, tint: Color, title: String,
                                start: Double, end: Double) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage).foregroundStyle(tint)
            Text(title).fontWeight(.semibold).lineLimit(1)
            Text("\(Self.format(start)) – \(Self.format(end))  ·  \(String(format: "%.1f s", end - start))")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if needsFeaturePicker {
                HStack {
                    Text("Save as")
                    Picker("Save as", selection: $chosenFeatureID) {
                        Text("Choose a feature").tag(UUID?.none)
                        ForEach(model.features) { feature in
                            Text(feature.name).tag(Optional(feature.id))
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                }
            }
            if case .take(let take) = source, take.interrupted {
                Label("The recording stopped unexpectedly. This is what was saved.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if case .clip(let clip) = source, clip.original == nil {
                Text("Saved before monkeysee kept originals, so this edits the clip itself. What was trimmed off before can't come back.")
                    .foregroundStyle(.secondary)
            }
            if let message {
                Text(message).foregroundStyle(.red)
            } else {
                Text(hint).foregroundStyle(.secondary)
            }
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lineLimit(2)
    }

    private var hint: String {
        if capturingKeys {
            return "Press shortcuts to add them at the playhead, or play and press along. Editor shortcuts are off until you stop capturing."
        }
        if selectedCut != nil {
            return "Drag the white handles to set the part that's left out."
        }
        if selectedCaption != nil {
            return "Drag the keys to move them, or their white handles to change how long they show."
        }
        var text = "Drag the yellow handles to trim. Cut leaves out a part at the playhead."
        if case .take = source, let destination = destinationText { text += " " + destination }
        if keys.keyboardConnected {
            text += " Space plays, ← → step a frame."
        }
        return text
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            switch source {
            case .take:
                Button(role: .destructive) { confirmDiscard = true } label: {
                    Label("Discard take", systemImage: "trash")
                }
                .disabled(saving)
            case .clip(let clip):
                ShareLink(item: clip.url) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .disabled(saving)
                Menu {
                    Button { revert() } label: {
                        Label("Revert to saved", systemImage: "arrow.uturn.backward")
                    }
                    .disabled(!hasChanges)
                    Button(role: .destructive) { confirmDiscard = true } label: {
                        Label("Delete clip", systemImage: "trash")
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .disabled(saving)
            }
            if saving {
                ProgressView()
            } else {
                Button("Save") { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
                    .keyboardShortcut(shortcut("s", .command))
            }
        }
    }

    private var canSave: Bool {
        guard ready, saveFeatureName != nil, edit.keptDuration > 0 else { return false }
        if case .clip(let clip) = source, clip.original != nil { return hasChanges }
        return true
    }

    // MARK: Names

    private var title: String {
        switch source {
        case .take: return saveFeatureName ?? "New take"
        case .clip(let clip): return model.displayName(of: clip)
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

    private var destinationText: String? {
        guard case .take = source, let name = saveFeatureName else { return nil }
        let url = model.outputURL(featureName: name, projectName: takeProjectName)
        let file = url.lastPathComponent
        if FileManager.default.fileExists(atPath: url.path) {
            return "Saving replaces \(file)."
        }
        return "Saves as \(file) in Files."
    }

    private var discardTitle: String {
        if case .clip = source { return "Delete this clip?" }
        return "Discard this take?"
    }

    private var discardButton: String {
        if case .clip = source { return "Delete clip" }
        return "Discard take"
    }

    private var discardMessage: String {
        if case .clip = source { return "The clip and its original recording are deleted." }
        return "The recording is deleted."
    }

    // MARK: Keyboard

    /// An editor shortcut, or none while keys are being captured, so the
    /// keys go to the caption instead.
    private func shortcut(_ key: KeyEquivalent, _ modifiers: EventModifiers = []) -> KeyboardShortcut? {
        capturingKeys ? nil : KeyboardShortcut(key, modifiers: modifiers)
    }

    private func updateListening() {
        keys.paused = !capturingKeys || keyEntry != nil || saving
    }

    // MARK: Editing

    private func scrub(to seconds: Double) {
        playback.scrub(to: seconds.clamped(0, duration))
    }

    private func deselect() {
        selectedCut = nil
        selectedCaption = nil
    }

    private func removeSelection() {
        if let id = selectedCut {
            edit.cuts.removeAll { $0.id == id }
        }
        if let id = selectedCaption {
            edit.captions.removeAll { $0.id == id }
        }
        deselect()
    }

    /// Adds a one-second cut starting at the playhead, or picks the cut
    /// the playhead is already in.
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

    /// Adds a caption at the playhead (or where it's playing), or counts up
    /// the last one when a modifier is tapped again.
    private func addCaption(_ caps: [String], count: Int) {
        guard ready else { return }
        let now = playback.now
        if count > 1, let id = lastCaptionID,
           let i = edit.captions.firstIndex(where: { $0.id == id }), edit.captions[i].caps == caps {
            edit.captions[i].count = count
            edit.captions[i].end = max(edit.captions[i].end, min(duration, now + KeyCaption.defaultLength))
            return
        }
        let start = now.clamped(0, max(0, duration - CaptionTrack.minimumLength))
        let caption = KeyCaption(start: start, end: min(duration, start + KeyCaption.defaultLength),
                                 caps: caps, count: count)
        edit.captions.append(caption)
        lastCaptionID = caption.id
        if !playback.isPlaying { selectedCaption = caption.id }
    }

    private func editChanged(from old: ClipEdit, to new: ClipEdit) {
        playback.apply(new)
        if model.editorHasChanges != hasChanges { model.editorHasChanges = hasChanges }
        if let id = selectedCut, !new.cuts.contains(where: { $0.id == id }) { selectedCut = nil }
        if let id = selectedCaption, !new.captions.contains(where: { $0.id == id }) { selectedCaption = nil }

        if let target = historyTarget, target == new {
            historyTarget = nil
            return
        }
        let now = Date()
        if now.timeIntervalSince(lastChange) > Self.coalesceSeconds {
            undoStack.append(old)
            if undoStack.count > 200 { undoStack.removeFirst() }
            redoStack.removeAll()
        }
        lastChange = now
    }

    private func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(edit)
        historyTarget = previous
        lastChange = .distantPast
        edit = previous
    }

    private func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(edit)
        historyTarget = next
        lastChange = .distantPast
        edit = next
    }

    private func revert() {
        guard let saved = savedEdit, saved != edit else { return }
        undoStack.append(edit)
        redoStack.removeAll()
        historyTarget = saved
        lastChange = .distantPast
        edit = saved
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
        historyTarget = initial
        edit = initial
        savedEdit = initial
        playback.apply(initial)
        playback.scrub(to: initial.start)
        loading = false

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 200, height: 200)
        let count = 16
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
        guard canSave, let featureName = saveFeatureName else { return }
        capturingKeys = false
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
                    savedEdit = self.edit
                    model.editorHasChanges = hasChanges
                    playback.reload()
                }
            } catch {
                message = "Couldn't save the clip: \(error.localizedDescription)"
                playback.reload()
            }
            saving = false
        }
    }

    private func discard() {
        playback.release()
        switch source {
        case .take(let take): model.discard(take)
        case .clip(let clip): model.delete(clip)
        }
    }

    static func format(_ seconds: Double) -> String {
        let total = max(0, seconds)
        let whole = Int(total)
        let tenths = min(9, Int((total - Double(whole)) * 10))
        return String(format: "%d:%02d.%d", whole / 60, whole % 60, tenths)
    }
}

/// Lets a view pick its label style at run time.
struct AnyLabelStyle: LabelStyle {
    private let make: (Configuration) -> AnyView

    init<S: LabelStyle>(_ style: S) {
        make = { AnyView(style.makeBody(configuration: $0)) }
    }

    func makeBody(configuration: Configuration) -> some View {
        make(configuration)
    }
}
