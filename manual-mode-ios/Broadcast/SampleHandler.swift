import AVFoundation
import ReplayKit

/// The broadcast upload extension. iOS runs it in its own process while
/// the screen is being broadcast and hands it every frame. It records them
/// into the App Group's Takes folder, where the app picks the take up for
/// review and trimming.
///
/// Extensions like this have a small memory limit (about 50 MB), so frames
/// go straight to the hardware encoder and nothing is kept around.
final class SampleHandler: RPBroadcastSampleHandler {
    private let queue = DispatchQueue(label: "com.natelaffan.monkeysee.broadcast")
    private var writer: TakeWriter?
    private var manifest: TakeManifest?
    private var folder: URL?
    private var heartbeat: DispatchSourceTimer?
    private var stopObserver: DarwinObserver?
    private var finished = false

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        guard let folder = Handoff.takesFolder else {
            finishBroadcastWithError(Handoff.error(
                "monkeysee can't open its shared folder. Check that the app and its broadcast extension use the same App Group."))
            return
        }
        let pending = Handoff.takePendingTake()
        let manifest = TakeManifest(id: UUID(),
                                    featureID: pending?.featureID,
                                    featureName: pending?.featureName,
                                    projectName: pending?.projectName,
                                    startedAt: Date())
        let countdown = pending?.countdown ?? Handoff.defaultCountdown

        queue.sync {
            self.folder = folder
            self.manifest = manifest
            self.writer = TakeWriter(url: folder.appendingPathComponent(manifest.videoFileName),
                                     skipSeconds: Double(countdown))
            manifest.save(in: folder)
        }
        Handoff.beat(take: manifest.id)
        startHeartbeat(for: manifest.id)
        stopObserver = DarwinObserver(Handoff.stopRequested) { [weak self] in
            self?.stopFromApp()
        }
        Handoff.post(Handoff.takeStarted)
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        // Video only, like the Mac app: no app or microphone audio.
        guard sampleBufferType == .video else { return }
        queue.sync {
            guard !finished else { return }
            writer?.append(sampleBuffer)
        }
    }

    override func broadcastFinished() {
        // Stopped from the status bar, Control Center or the picker.
        // iOS waits for this to return, so finish the file before returning.
        queue.sync { self.finishTake() }
    }

    /// The app's Stop button. Finishes the file, then ends the broadcast;
    /// iOS shows the message in an alert.
    private func stopFromApp() {
        queue.async {
            self.finishTake()
            DispatchQueue.main.async {
                self.finishBroadcastWithError(Handoff.error("Recording stopped. The take is waiting in monkeysee."))
            }
        }
    }

    /// Runs on `queue`. Safe to call more than once.
    private func finishTake() {
        guard !finished else { return }
        finished = true
        heartbeat?.cancel()
        heartbeat = nil

        guard var manifest, let folder, let writer else {
            Handoff.clearActiveTake()
            return
        }
        switch writer.finish() {
        case .saved:
            manifest.state = .finished
        case .empty:
            manifest.state = .empty
            manifest.message = "Nothing was recorded. Is the countdown longer than the broadcast?"
        case .failed(let message):
            manifest.state = .failed
            manifest.message = message
        }
        manifest.endedAt = Date()
        manifest.save(in: folder)
        self.manifest = manifest
        Handoff.clearActiveTake()
        Handoff.post(Handoff.takeFinished)
    }

    private func startHeartbeat(for id: UUID) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            guard let self, !self.finished else { return }
            Handoff.beat(take: id)
        }
        heartbeat = timer
        timer.resume()
    }
}
