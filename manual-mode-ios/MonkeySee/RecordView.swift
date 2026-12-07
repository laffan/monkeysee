import SwiftUI

/// Shown after tapping a feature: the broadcast button and what to do,
/// then the running time and Stop while the take records.
struct RecordView: View {
    @ObservedObject var model: AppModel
    let feature: Feature

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                Text(feature.name)
                    .font(.largeTitle.bold())
                    .lineLimit(2)
                if let start = model.liveSince {
                    recording(since: start)
                } else {
                    ready
                }
                Spacer(minLength: 0)
            }
            .padding(24)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.liveSince == nil ? "Cancel" : "Close") { model.cancelRecord() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(model.liveSince != nil)
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                step(1, "Tap Start broadcast, then Start Broadcast in the sheet iOS shows. It counts down 3, 2, 1.")
                step(2, "Switch to the app you're filming. The first \(model.countdownSeconds) s are left out of the take.")
                step(3, "Show the feature. Stop from the red indicator at the top of the screen, from Control Center, or back here.")
            }
            BroadcastButton()
            Text("The whole screen is recorded, including the status bar. Trim the start and end afterwards.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func recording(since start: Date) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            TimelineView(.periodic(from: start, by: 1)) { context in
                Label("Recording  \(elapsed(from: start, to: context.date))", systemImage: "record.circle.fill")
                    .font(.title2.monospacedDigit())
                    .foregroundStyle(.red)
            }
            Button(role: .destructive) {
                model.stopBroadcast()
            } label: {
                Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.large)
            Text("When the take is finished it opens here for trimming.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)")
                .font(.callout.bold())
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.secondary.opacity(0.2)))
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}
