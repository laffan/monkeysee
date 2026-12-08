import SwiftUI
import UIKit

/// The iOS counterpart of the Mac app's sidebar: projects, features,
/// the countdown, the takes waiting to be trimmed and the saved clips.
struct RootView: View {
    @ObservedObject var model: AppModel

    @State private var newFeatureName = ""
    @State private var renamingFeature: Feature?
    @State private var projectPrompt: ProjectPrompt?
    @State private var promptText = ""
    @State private var confirmDeleteProject = false

    private enum ProjectPrompt: Identifiable {
        case new, rename
        var id: Int { self == .new ? 0 : 1 }
    }

    var body: some View {
        NavigationStack {
            List {
                statusSection
                if !model.takes.isEmpty { takesSection }
                featuresSection
                if !model.savedClips.isEmpty { clipsSection }
                settingsSection
            }
            .navigationTitle(model.currentProject?.name ?? "monkeysee")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { projectMenu }
                ToolbarItem(placement: .topBarTrailing) { EditButton() }
            }
        }
        .sheet(item: $model.activeSheet) { sheet in
            switch sheet {
            case .record(let feature):
                RecordView(model: model, feature: feature)
            case .review(let take):
                EditorView(model: model, source: .take(take))
            case .edit(let clip):
                EditorView(model: model, source: .clip(clip))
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
        }
        .confirmationDialog("Delete “\(model.currentProject?.name ?? "")”?",
                            isPresented: $confirmDeleteProject, titleVisibility: .visible) {
            Button("Delete project", role: .destructive) { model.deleteCurrentProject() }
        } message: {
            Text("Its feature list is deleted. Clips already saved stay in Files, but they can no longer be edited in monkeysee.")
        }
    }

    // MARK: Sections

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
                    Image(systemName: "record.circle.fill").foregroundStyle(.red)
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
        if model.status != nil || model.lastSaved != nil {
            Section {
                if let status = model.status {
                    Text(status).foregroundStyle(.secondary)
                }
                if let saved = model.lastSaved {
                    HStack {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text("Saved \(saved.lastPathComponent)")
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        ShareLink(item: saved) { Image(systemName: "square.and.arrow.up") }
                    }
                }
            }
        }
    }

    private var takesSection: some View {
        Section("Takes to trim") {
            ForEach(model.takes) { take in
                Button { model.review(take) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.featureName(of: take) ?? "Untitled take")
                        Text(takeCaption(take))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var featuresSection: some View {
        Section {
            ForEach(model.features) { feature in
                featureRow(feature)
            }
            .onMove { model.moveFeatures(from: $0, to: $1) }
            .onDelete { model.deleteFeatures(at: $0) }

            HStack {
                TextField("New feature", text: $newFeatureName)
                    .onSubmit(addFeature)
                    .submitLabel(.done)
                Button(action: addFeature) { Image(systemName: "plus.circle.fill") }
                    .disabled(newFeatureName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: {
            Text("Features")
        } footer: {
            if model.features.isEmpty {
                Text("Add the features you want clips of, then tap one to record it.")
            }
        }
    }

    private func featureRow(_ feature: Feature) -> some View {
        let clip = model.savedClip(for: feature)
        return HStack {
            Button { model.record(feature) } label: {
                HStack {
                    Image(systemName: "record.circle").foregroundStyle(.red)
                    Text(feature.name).foregroundStyle(.primary)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(model.liveSince != nil)
            if let clip {
                Button { model.edit(clip) } label: {
                    Image(systemName: "film")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Edit the clip of \(feature.name)")
            }
        }
        .contextMenu {
            Button("Rename…") {
                promptText = feature.name
                renamingFeature = feature
            }
            if let clip {
                Button { model.edit(clip) } label: { Label("Edit clip", systemImage: "film") }
                ShareLink(item: clip.url) { Label("Share clip", systemImage: "square.and.arrow.up") }
            }
        }
    }

    private var clipsSection: some View {
        Section {
            ForEach(model.savedClips) { clip in
                Button { model.edit(clip) } label: {
                    HStack {
                        Image(systemName: "film").foregroundStyle(.secondary)
                        Text(model.displayName(of: clip)).foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .disabled(model.liveSince != nil)
                .contextMenu {
                    Button { model.edit(clip) } label: { Label("Edit", systemImage: "scissors") }
                    ShareLink(item: clip.url) { Label("Share", systemImage: "square.and.arrow.up") }
                    Button(role: .destructive) { model.delete(clip) } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
        } header: {
            Text("Clips")
        } footer: {
            Text("Tap a clip to watch it and change its trim or cuts.")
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
            Image(systemName: "folder")
        }
        .disabled(model.liveSince != nil)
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
