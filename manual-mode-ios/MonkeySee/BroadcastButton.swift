import ReplayKit
import SwiftUI

/// A large "Start broadcast" button. iOS only lets the system broadcast
/// picker start a broadcast, so this keeps an invisible picker set to
/// monkeysee's extension and passes the tap on to it. iOS then shows its
/// own sheet with Start Broadcast and a 3, 2, 1 countdown.
struct BroadcastButton: View {
    var title = "Start broadcast"
    @State private var holder = PickerHolder()

    var body: some View {
        Button {
            holder.tap()
        } label: {
            Label(title, systemImage: "record.circle")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(.red)
        .controlSize(.large)
        .background(
            BroadcastPicker(holder: holder)
                .frame(width: 44, height: 44)
                .opacity(0.02)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        )
    }
}

/// The extension's bundle ID, from the app's Info.plist (set from the
/// MONKEYSEE_BUNDLE_ID build setting).
enum BroadcastExtension {
    static var bundleID: String? {
        Bundle.main.object(forInfoDictionaryKey: "MonkeySeeBroadcastExtension") as? String
    }
}

final class PickerHolder {
    weak var picker: RPSystemBroadcastPickerView?

    func tap() {
        guard let picker else { return }
        for case let button as UIButton in picker.subviews {
            button.sendActions(for: .allTouchEvents)
            return
        }
    }
}

private struct BroadcastPicker: UIViewRepresentable {
    let holder: PickerHolder

    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        picker.preferredExtension = BroadcastExtension.bundleID
        picker.showsMicrophoneButton = false
        holder.picker = picker
        return picker
    }

    func updateUIView(_ picker: RPSystemBroadcastPickerView, context: Context) {
        holder.picker = picker
    }
}
