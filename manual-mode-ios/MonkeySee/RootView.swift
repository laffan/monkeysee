import SwiftUI
import UIKit

/// The app's window: projects and features in a sidebar, like the Mac
/// app's, and the editor filling the rest. On iPhone the sidebar is the
/// first screen and the editor opens over it.
struct RootView: View {
    @ObservedObject var model: AppModel

    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @State private var newFeatureName = ""
    @State private var renamingFeature: Feature?
    @State private var projectPrompt: ProjectPrompt?
    @State private var promptText = ""
    @State private var confirmDeleteProject = false
    @State private var clipToDelete: SavedClip?
    /// Where the sidebar was going when the editor had unsaved changes.
    @State private var pendingSelection: SidebarItem?
    @State private var confirmLeave = false

    private enum ProjectPrompt: Identifiable {
        case new, rename
        var id: Int { self == .new ? 0 : 1 }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 250, ideal: 290, max: 360)
        } detail: {
            NavigationStack {
                detail
            }
            .overlay(alignment: .top) {
                toast.animation(.spring(duration: 0.3), value: model.toast)
            }
        }
        .sheet(item: $model.activeSheet) { sheet in
            switch sheet {
            case .record(let feature):
                RecordView(model: model, feature: feature)
            }
        }
        .alert(projectPrompt == .new ? "New project" : "Rename project",
               isPresented: Binding(get: { projectPrompt != nil }, set: { if !$0 { projectPrompt = nil } })) {
            TextField("Name", text: $promptText)
            Button("Cancel", role: .cancel) { projectPrompt = nil }
            Button(projectPrompt == .new ? "Add" : "Rename") {
                if projectPrompt == .new {
                    model.addProject(named: promptText)
                } else {
                    model.renameCurrentProject(to: promptText)
                }
                projectPrompt = nil
            }
        } message: {
            Text("One project per app you film, each with its own features.")
        }
        .alert("Rename feature", isPresented: Binding(get: { renamingFeature != nil },
                                                      set: { if !$0 { renamingFeature = nil } })) {
            TextField("Name", text: $promptText)
            Button("Cancel", role: .cancel) { renamingFeature = nil }
            Button("Rename") {
                if let feature = renamingFeature { model.renameFeature(feature.id, to: promptText) }
                renamingFeature = nil
            }
        } message: {
            Text("A saved clip keeps its old file name and moves to Other clips.")
        }
        .confirmationDialog("Delete “\(model.currentProject?.name ?? "")”?",
                            isPresented: $confirmDeleteProject, titleVisibility: .visible) {
            Button("Delete project", role: .destructive) { model.deleteCurrentProject() }
        } message: {
            Text("Its feature list is deleted. Clips already saved stay in Files.")
        }
        .confirmationDialog("Delete \(clipToDelete?.url.lastPathComponent ?? "this clip")?",
                            isPresented: Binding(get: { clipToDelete != nil }, set: { if !$0 { clipToDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete clip", role: .destructive) {
                if let clip = clipToDelete { model.delete(clip) }
                clipToDelete = nil
            }
        } message: {
            Text("The clip and its original recording are deleted.")
        }
        .confirmationDialog("Discard your changes?", isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive) {
                model.editorHasChanges = false
                model.selection = pendingSelection
            }
            Button("Keep editing", role: .cancel) {}
        } message: {
            Text("The trim, cuts and keys you changed aren't saved yet.")
        }
    }

    /// The sidebar's selection, asking first when the editor has unsaved
    /// changes.
    private var selection: Binding<SidebarItem?> {
        Binding(get: { model.selection }, set: { newValue in
            guard newValue != model.selection else { return }
            if model.editorHasChanges {
                pendingSelection = newValue
                confirmLeave = true
            } else {
                model.selection = newValue
            }
        })
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: selection) {
            statusSection
            featuresSection
            if !model.otherTakes.isEmpty { takesSection }
            if !model.otherClips.isEmpty { otherClipsSection }
            settingsSection
        }
        .listStyle(.sidebar)
        .navigationTitle(model.currentProject?.name ?? "monkeysee")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { projectMenu }
            ToolbarItem(placement: .topBarTrailing) { EditButton() }
        }
    }

    @ViewBuilder
    private var statusSection: some View {
        if !model.sharedFolderAvailable {
            Section {
                Label("monkeysee can't open its shared folder, so it can't record. The app and its broadcast extension need the same App Group (see the README).",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        }
        if let start = model.liveSince {
            Section {
                HStack {
                    Image(systemName: "record.circle.fill")
                        .foregroundStyle(.red)
                        .symbolEffect(.pulse)
                    TimelineView(.periodic(from: start, by: 1)) { context in
                        Text("Recording  \(elapsed(from: start, to: context.date))")
                            .monospacedDigit()
                    }
                    Spacer()
                    Button("Stop", role: .destructive) { model.stopBroadcast() }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                }
            }
        }
        if let status = model.status {
            Section {
                Text(status).foregroundStyle(.secondary)
            }
        }
    }

    private var featuresSection: some View {
        Section {
            ForEach(model.features) { feature in
                featureRow(feature)
                    .tag(SidebarItem.feature(feature.id))
            }
            .onMove { model.moveFeatures(from: $0, to: $1) }
            .onDelete { model.deleteFeatures(at: $0) }

            HStack {
                TextField("New feature", text: $newFeatureName)
                    .onSubmit(addFeature)
                    .submitLabel(.done)
                Button(action: addFeature) { Image(systemName: "plus.circle.fill") }
                    .buttonStyle(.borderless)
                    .disabled(newFeatureName.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityLabel("Add feature")
            }
        } header: {
            Text("Features")
        } footer: {
            if model.features.isEmpty {
                Text("Add the features you want clips of, then record each one with its red button.")
            }
        }
    }

    private func featureRow(_ feature: Feature) -> some View {
        let take = model.pendingTake(for: feature)
        let clip = model.savedClip(for: feature)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(feature.name).lineLimit(1)
                if take != nil {
                    Text("New take to trim")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if clip == nil {
                    Text("No clip yet")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            if take == nil, clip != nil {
                Image(systemName: "film")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Has a clip")
            }
            Button { model.record(feature) } label: {
                Image(systemName: "record.circle")
                    .font(.title3)
                    .foregroundStyle(model.liveSince == nil ? Color.red : Color.secondary)
            }
            .buttonStyle(.borderless)
            .disabled(model.liveSince != nil)
            .accessibilityLabel("Record \(feature.name)")
        }
        .contextMenu {
            Button { model.record(feature) } label: { Label("Record", systemImage: "record.circle") }
                .disabled(model.liveSince != nil)
            Button {
                promptText = feature.name
                renamingFeature = feature
            } label: { Label("Rename…", systemImage: "pencil") }
            if let clip {
                ShareLink(item: clip.url) { Label("Share clip", systemImage: "square.and.arrow.up") }
                Button(role: .destructive) { clipToDelete = clip } label: {
                    Label("Delete clip…", systemImage: "trash")
                }
            }
        }
    }

    private var takesSection: some View {
        Section("Takes to trim") {
            ForEach(model.otherTakes) { take in
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.featureName(of: take) ?? "Untitled take")
                    Text(takeCaption(take))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .tag(SidebarItem.take(take.id))
            }
        }
    }

    private var otherClipsSection: some View {
        Section {
            ForEach(model.otherClips) { clip in
                Label(model.displayName(of: clip), systemImage: "film")
                    .tag(SidebarItem.clip(clip.url))
                    .contextMenu {
                        ShareLink(item: clip.url) { Label("Share", systemImage: "square.and.arrow.up") }
                        Button(role: .destructive) { clipToDelete = clip } label: {
                            Label("Delete…", systemImage: "trash")
                        }
                    }
            }
        } header: {
            Text("Other clips")
        } footer: {
            Text("Clips in this project's folder that no feature has, for example after a rename.")
        }
    }

    private var settingsSection: some View {
        Section {
            Stepper(value: $model.countdownSeconds, in: 0...10) {
                Text("Countdown \(model.countdownSeconds) s")
            }
        } footer: {
            Text("The first \(model.countdownSeconds) s of each broadcast are left out of the take, so you can switch to the app you're filming. Clips go to Files › On My \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone") › monkeysee › \(slugify(model.currentProject?.name ?? "clips")).")
        }
    }

    private var projectMenu: some View {
        Menu {
            Picker("Project", selection: $model.selectedProjectID) {
                ForEach(model.projects) { project in
                    Text(project.name).tag(Optional(project.id))
                }
            }
            Divider()
            Button("New project…") {
                promptText = ""
                projectPrompt = .new
            }
            Button("Rename project…") {
                promptText = model.currentProject?.name ?? ""
                projectPrompt = .rename
            }
            Button("Delete project…", role: .destructive) { confirmDeleteProject = true }
        } label: {
            Label("Projects", systemImage: "folder")
        }
        .disabled(model.liveSince != nil || model.editorHasChanges)
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        switch model.detail {
        case .nothing:
            ContentUnavailableView {
                Label("No feature picked", systemImage: "film.stack")
            } description: {
                Text(model.features.isEmpty
                     ? "Add a feature in the sidebar, then record it."
                     : "Pick a feature in the sidebar to trim, cut and caption its clip.")
            }
        case .feature(let feature):
            ContentUnavailableView {
                Label(feature.name, systemImage: "record.circle")
            } description: {
                Text("No clip yet. Record it, and the take opens here to trim.")
            } actions: {
                Button { model.record(feature) } label: {
                    Label("Record", systemImage: "record.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.large)
                .disabled(model.liveSince != nil)
            }
            .navigationTitle(feature.name)
            .navigationBarTitleDisplayMode(.inline)
        case .editor(let source):
            EditorView(model: model, source: source)
                .id(source.key)
        }
    }

    @ViewBuilder
    private var toast: some View {
        if let text = model.toast {
            Text(text)
                .font(.callout.weight(.medium))
                .lineLimit(2)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .allowsHitTesting(false)
        }
    }

    // MARK: Helpers

    private func addFeature() {
        model.addFeature(named: newFeatureName)
        newFeatureName = ""
    }

    private func takeCaption(_ take: Take) -> String {
        let time = take.manifest.startedAt.formatted(date: .omitted, time: .shortened)
        let project = take.manifest.projectName.map { "\($0), " } ?? ""
        return take.interrupted ? "\(project)\(time), cut short" : "\(project)\(time)"
    }
}

func elapsed(from start: Date, to now: Date) -> String {
    let seconds = max(0, Int(now.timeIntervalSince(start)))
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
}
