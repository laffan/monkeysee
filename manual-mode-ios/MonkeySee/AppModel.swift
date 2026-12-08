import AVFoundation
import SwiftUI

// Projects and features are the same as in the Mac app (manual-mode-macos),
// stored the same way, so the two can be brought together later.

struct Feature: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
}

/// One app being filmed, with its own list of features.
struct Project: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var features: [Feature] = []
}

/// A recording from the broadcast extension, waiting in the shared folder
/// to be reviewed, trimmed and saved.
struct Take: Identifiable, Equatable {
    var manifest: TakeManifest
    var videoURL: URL
    /// The extension stopped without finishing the file (iOS ended it, or
    /// it ran out of memory). What was recorded up to then is kept.
    var interrupted: Bool

    var id: UUID { manifest.id }

    static func == (a: Take, b: Take) -> Bool {
        a.id == b.id && a.interrupted == b.interrupted && a.manifest.state == b.manifest.state
    }
}

/// What's shown over everything: the record sheet.
enum ActiveSheet: Identifiable, Equatable {
    case record(Feature)

    var id: String {
        switch self {
        case .record(let feature): return "record-\(feature.id)"
        }
    }
}

/// A row picked in the sidebar.
enum SidebarItem: Hashable {
    case feature(UUID)
    case take(UUID)
    case clip(URL)
}

/// What the editor opens: a new take to trim and save for the first
/// time, or a saved clip to change.
enum EditorSource: Equatable {
    case take(Take)
    case clip(SavedClip)

    /// Changes when the editor has to start over, for example when a clip
    /// saved before originals were kept gets its original.
    var key: String {
        switch self {
        case .take(let take): return "take-\(take.id)-\(take.interrupted)"
        case .clip(let clip): return "clip-\(clip.url.path)-\(clip.original != nil)"
        }
    }
}

/// What the main area shows for the sidebar's selection.
enum Detail: Equatable {
    /// Nothing picked.
    case nothing
    /// A feature with no take or clip yet.
    case feature(Feature)
    case editor(EditorSource)
}

final class AppModel: ObservableObject {
    @Published var projects: [Project] { didSet { save() } }
    @Published var selectedProjectID: UUID? {
        didSet {
            save()
            if selectedProjectID != oldValue { selection = nil }
            refreshClips()
        }
    }
    /// Seconds left out at the start of each take, to switch apps.
    @Published var countdownSeconds: Int { didSet { save() } }

    @Published var activeSheet: ActiveSheet?
    /// The sidebar row being edited or looked at.
    @Published var selection: SidebarItem?
    /// The editor has a trim, cut or caption that isn't saved. The sidebar
    /// asks before switching away.
    @Published var editorHasChanges = false
    /// A short note shown over the editor, like "Saved".
    @Published var toast: String?
    /// When the broadcast being recorded now started, if one is.
    @Published var liveSince: Date?
    @Published var takes: [Take] = []
    /// The current project's saved clips.
    @Published var savedClips: [SavedClip] = []
    @Published var status: String?
    @Published var lastSaved: URL?
    private var toastWork: DispatchWorkItem?

    var sharedFolderAvailable: Bool { Handoff.takesFolder != nil }

    private var seenTakeIDs: Set<UUID> = []
    private var scannedOnce = false
    private var poll: Timer?
    private var observers: [DarwinObserver] = []

    private struct Stored: Codable {
        var projects: [Project]
        var selectedProjectID: UUID?
        var countdownSeconds: Int
    }

    private static let defaultsKey = "monkeysee.state.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let stored = try? JSONDecoder().decode(Stored.self, from: data),
           !stored.projects.isEmpty {
            projects = stored.projects
            selectedProjectID = stored.selectedProjectID ?? stored.projects.first?.id
            countdownSeconds = stored.countdownSeconds
        } else {
            let first = Project(name: "My app")
            projects = [first]
            selectedProjectID = first.id
            countdownSeconds = Handoff.defaultCountdown
        }
        observers = [
            DarwinObserver(Handoff.takeStarted) { [weak self] in self?.refresh() },
            DarwinObserver(Handoff.takeFinished) { [weak self] in self?.refresh() },
        ]
        refresh()
    }

    private func save() {
        let stored = Stored(projects: projects,
                            selectedProjectID: selectedProjectID,
                            countdownSeconds: countdownSeconds)
        if let data = try? JSONEncoder().encode(stored) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }

    // MARK: App life

    func becameActive() {
        refresh()
        poll?.invalidate()
        // Darwin notifications cover most changes; the poll keeps the
        // recording state right if the extension stops without one.
        poll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func resignedActive() {
        poll?.invalidate()
        poll = nil
    }

    // MARK: Projects

    private var selectedIndex: Int? {
        projects.firstIndex { $0.id == selectedProjectID }
    }

    var currentProject: Project? {
        selectedIndex.map { projects[$0] }
    }

    func addProject(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let project = Project(name: trimmed)
        projects.append(project)
        selectedProjectID = project.id
    }

    func renameCurrentProject(to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = selectedIndex else { return }
        projects[i].name = trimmed
    }

    func deleteCurrentProject() {
        guard let i = selectedIndex else { return }
        projects.remove(at: i)
        if projects.isEmpty { projects = [Project(name: "My app")] }
        selectedProjectID = projects[min(i, projects.count - 1)].id
    }

    // MARK: Features

    var features: [Feature] { currentProject?.features ?? [] }

    func feature(_ id: UUID) -> Feature? {
        for project in projects {
            if let f = project.features.first(where: { $0.id == id }) { return f }
        }
        return nil
    }

    func addFeature(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = selectedIndex else { return }
        projects[i].features.append(Feature(name: trimmed))
    }

    func renameFeature(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = selectedIndex,
              let j = projects[i].features.firstIndex(where: { $0.id == id }) else { return }
        projects[i].features[j].name = trimmed
    }

    func deleteFeatures(at offsets: IndexSet) {
        guard let i = selectedIndex else { return }
        projects[i].features.remove(atOffsets: offsets)
    }

    func moveFeatures(from source: IndexSet, to destination: Int) {
        guard let i = selectedIndex else { return }
        projects[i].features.move(fromOffsets: source, toOffset: destination)
    }

    // MARK: Clips

    /// Documents/<project>/<feature>.mp4, which the Files app shows under
    /// On My iPhone (or iPad) > monkeysee.
    func outputURL(featureName: String, projectName: String) -> URL {
        ClipLibrary.documents
            .appendingPathComponent(slugify(projectName), isDirectory: true)
            .appendingPathComponent(slugify(featureName) + ".mp4")
    }

    /// The saved clip for a feature of the current project, if there is one.
    func savedClip(for feature: Feature) -> SavedClip? {
        clip(at: outputURL(featureName: feature.name, projectName: currentProject?.name ?? "clips"))
    }

    func clip(at url: URL) -> SavedClip? {
        let path = url.standardizedFileURL.path
        return savedClips.first { $0.url.standardizedFileURL.path == path }
    }

    /// Saved clips of this project that no feature has (renamed or deleted
    /// features, or ones made on another device).
    var otherClips: [SavedClip] {
        let names = Set(features.map { slugify($0.name) })
        return savedClips.filter { !names.contains($0.name) }
    }

    /// A clip's feature name as typed, if a feature of this project has it.
    func displayName(of clip: SavedClip) -> String {
        features.first { slugify($0.name) == clip.name }?.name ?? clip.name
    }

    func refreshClips() {
        let clips = ClipLibrary.clips(inProject: currentProject?.name ?? "clips")
        if clips != savedClips { savedClips = clips }
    }

    func edit(_ clip: SavedClip) {
        selection = .clip(clip.url)
    }

    // MARK: Selection

    /// The newest take waiting for a feature, if any.
    func pendingTake(for feature: Feature) -> Take? {
        takes.last { $0.manifest.featureID == feature.id }
    }

    /// Takes that no feature of this project shows: untitled ones, older
    /// takes of a feature, and takes of other projects.
    var otherTakes: [Take] {
        let shown = Set(features.compactMap { pendingTake(for: $0)?.id })
        return takes.filter { !shown.contains($0.id) }
    }

    /// What the main area shows for the selection. A feature shows its
    /// newest waiting take first, then its saved clip.
    var detail: Detail {
        switch selection {
        case nil:
            return .nothing
        case .feature(let id):
            guard let feature = features.first(where: { $0.id == id }) else { return .nothing }
            if let take = pendingTake(for: feature) { return .editor(.take(take)) }
            if let clip = savedClip(for: feature) { return .editor(.clip(clip)) }
            return .feature(feature)
        case .take(let id):
            guard let take = takes.first(where: { $0.id == id }) else { return .nothing }
            return .editor(.take(take))
        case .clip(let url):
            guard let clip = clip(at: url) else { return .nothing }
            return .editor(.clip(clip))
        }
    }

    /// The sidebar row that shows a take: its feature, when this project
    /// has it and it's the feature's newest take, or the take itself.
    func sidebarItem(for take: Take) -> SidebarItem {
        if let id = take.manifest.featureID,
           let feature = features.first(where: { $0.id == id }),
           pendingTake(for: feature)?.id == take.id {
            return .feature(id)
        }
        return .take(take.id)
    }

    func showToast(_ text: String) {
        toastWork?.cancel()
        toast = text
        let work = DispatchWorkItem { [weak self] in self?.toast = nil }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    // MARK: Recording

    /// Tells the extension which feature the next broadcast is for, and
    /// opens the record sheet with the broadcast button.
    func record(_ feature: Feature) {
        guard sharedFolderAvailable else {
            status = "monkeysee can't open its shared folder, so it can't record. Check the App Group setup (see the README)."
            return
        }
        status = nil
        Handoff.setPendingTake(PendingTake(featureID: feature.id,
                                           featureName: feature.name,
                                           projectName: currentProject?.name ?? "clips",
                                           countdown: countdownSeconds))
        activeSheet = .record(feature)
    }

    /// Closes the record sheet before a broadcast was started.
    func cancelRecord() {
        if liveSince == nil { Handoff.setPendingTake(nil) }
        activeSheet = nil
    }

    /// Asks the extension to finish the take and end the broadcast.
    func stopBroadcast() {
        Handoff.post(Handoff.stopRequested)
    }

    // MARK: Takes

    func review(_ take: Take) {
        selection = sidebarItem(for: take)
    }

    /// Reads the broadcast state and the takes in the shared folder. A take
    /// that appears while the app is open (or since it was last open) is
    /// opened in the editor, like the Mac app's trim window, unless the
    /// editor has unsaved changes.
    func refresh() {
        refreshClips()
        let live = Handoff.liveTakeID
        guard let folder = Handoff.takesFolder else {
            liveSince = nil
            takes = []
            return
        }
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var found: [Take] = []
        var liveStart: Date?

        for file in files where file.pathExtension == "json" {
            guard let manifest = TakeManifest.load(file) else { continue }
            let video = folder.appendingPathComponent(manifest.videoFileName)
            let hasVideo = fm.fileExists(atPath: video.path)
            switch manifest.state {
            case .recording:
                if manifest.id == live {
                    liveStart = manifest.startedAt
                } else if Date().timeIntervalSince(manifest.startedAt) < 10 {
                    // Just started; the first heartbeat hasn't landed yet.
                    continue
                } else if hasVideo {
                    found.append(Take(manifest: manifest, videoURL: video, interrupted: true))
                } else {
                    try? fm.removeItem(at: file)
                }
            case .finished, .failed:
                if hasVideo {
                    found.append(Take(manifest: manifest, videoURL: video, interrupted: manifest.state == .failed))
                } else {
                    if let message = manifest.message { status = "Recording failed: \(message)" }
                    try? fm.removeItem(at: file)
                }
            case .empty:
                status = manifest.message ?? "Nothing was recorded."
                try? fm.removeItem(at: file)
                try? fm.removeItem(at: video)
                if case .record = activeSheet { activeSheet = nil }
            }
        }
        found.sort { $0.manifest.startedAt < $1.manifest.startedAt }

        if liveSince != liveStart { liveSince = liveStart }
        if takes != found { takes = found }

        let fresh = found.filter { !seenTakeIDs.contains($0.id) }
        seenTakeIDs.formUnion(found.map(\.id))
        defer { scannedOnce = true }
        guard scannedOnce, let newest = fresh.last else { return }
        if case .record = activeSheet { activeSheet = nil }
        if editorHasChanges {
            showToast("New take of “\(featureName(of: newest) ?? "untitled")” is waiting in the sidebar.")
        } else {
            selection = sidebarItem(for: newest)
        }
    }

    /// Exports the kept parts of a new take as the feature's clip. The take
    /// becomes the clip's original, so the edit can be changed later. An
    /// older clip with the same name is replaced, original and all.
    @MainActor
    func save(_ take: Take, edit: ClipEdit, featureName: String, projectName: String, scale: CGFloat) async throws {
        let destination = outputURL(featureName: featureName, projectName: projectName)
        try await ClipLibrary.make(destination, from: take.videoURL, edit: edit, scale: scale)
        removeFiles(of: take)
        editorHasChanges = false
        if let id = take.manifest.featureID, features.contains(where: { $0.id == id }) {
            selection = .feature(id)
        } else {
            selection = .clip(destination)
        }
        finishedSaving(destination)
    }

    /// Exports a saved clip again from its original with a changed edit.
    /// `scale` is the screen's pixels per point, for the key captions.
    @MainActor
    func save(_ clip: SavedClip, edit: ClipEdit, scale: CGFloat) async throws {
        try await ClipLibrary.make(clip.url, from: clip.sourceURL, edit: edit, scale: scale)
        editorHasChanges = false
        finishedSaving(clip.url)
    }

    func delete(_ clip: SavedClip) {
        ClipLibrary.delete(clip)
        if case .clip(let url) = selection, url.standardizedFileURL.path == clip.url.standardizedFileURL.path {
            selection = nil
        }
        editorHasChanges = false
        if lastSaved == clip.url { lastSaved = nil }
        showToast("Deleted \(clip.url.lastPathComponent)")
        refreshClips()
    }

    private func finishedSaving(_ url: URL) {
        lastSaved = url
        status = nil
        refresh()
        showToast("Saved \(url.lastPathComponent) to Files")
    }

    func discard(_ take: Take) {
        removeFiles(of: take)
        if selection == .take(take.id) { selection = nil }
        editorHasChanges = false
        showToast("Take discarded")
        refresh()
    }

    private func removeFiles(of take: Take) {
        guard let folder = Handoff.takesFolder else { return }
        try? FileManager.default.removeItem(at: take.videoURL)
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(take.manifest.manifestFileName))
    }

    /// The name a take will be saved under: its feature's current name.
    func featureName(of take: Take) -> String? {
        if let id = take.manifest.featureID, let feature = feature(id) { return feature.name }
        return take.manifest.featureName
    }
}
