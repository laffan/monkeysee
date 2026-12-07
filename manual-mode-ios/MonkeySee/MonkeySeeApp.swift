import SwiftUI

@main
struct MonkeySeeApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            // The take usually finishes while another app is in front, so
            // look for it whenever monkeysee comes back.
            if phase == .active {
                model.becameActive()
            } else {
                model.resignedActive()
            }
        }
    }
}
