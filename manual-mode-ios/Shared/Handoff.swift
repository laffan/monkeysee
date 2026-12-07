import Foundation

/// What the app and the broadcast extension share through their App Group.
///
/// The app writes a `PendingTake` (which feature is about to be recorded)
/// just before the user starts the broadcast. The extension picks it up,
/// records into `Takes/<id>.mov` in the group container and keeps a
/// `TakeManifest` beside it. While it records it writes a heartbeat to the
/// shared defaults, and both sides post Darwin notifications so the other
/// hears about a start, a finish or a stop request straight away.
enum Handoff {
    /// The App Group, from the MonkeySeeAppGroup Info.plist key, which is
    /// set from the MONKEYSEE_APP_GROUP build setting in both targets.
    static var appGroupID: String {
        (Bundle.main.object(forInfoDictionaryKey: "MonkeySeeAppGroup") as? String)
            ?? "group.com.natelaffan.monkeysee"
    }

    static var defaults: UserDefaults? { UserDefaults(suiteName: appGroupID) }

    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
    }

    /// Where takes wait until the app has reviewed them.
    static var takesFolder: URL? {
        guard let base = containerURL else { return nil }
        let url = base.appendingPathComponent("Takes", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static let defaultCountdown = 3

    // MARK: Keys and notification names

    private static let pendingKey = "monkeysee.pendingTake"
    private static let heartbeatKey = "monkeysee.heartbeat"
    private static let activeTakeKey = "monkeysee.activeTake"

    static var takeStarted: String { appGroupID + ".takeStarted" }
    static var takeFinished: String { appGroupID + ".takeFinished" }
    static var stopRequested: String { appGroupID + ".stopRequested" }

    // MARK: Pending take (app -> extension)

    static func setPendingTake(_ take: PendingTake?) {
        guard let defaults else { return }
        if let take, let data = try? JSONEncoder().encode(take) {
            defaults.set(data, forKey: pendingKey)
        } else {
            defaults.removeObject(forKey: pendingKey)
        }
    }

    /// Reads and clears the pending take. One older than ten minutes is
    /// ignored: the user most likely started this broadcast some other way.
    static func takePendingTake() -> PendingTake? {
        guard let defaults, let data = defaults.data(forKey: pendingKey) else { return nil }
        defaults.removeObject(forKey: pendingKey)
        guard let take = try? JSONDecoder().decode(PendingTake.self, from: data),
              Date().timeIntervalSince(take.requestedAt) < 600 else { return nil }
        return take
    }

    // MARK: Live state (extension -> app)

    static func beat(take id: UUID) {
        defaults?.set(Date().timeIntervalSince1970, forKey: heartbeatKey)
        defaults?.set(id.uuidString, forKey: activeTakeKey)
    }

    static func clearActiveTake() {
        defaults?.removeObject(forKey: heartbeatKey)
        defaults?.removeObject(forKey: activeTakeKey)
    }

    /// The take being recorded right now, if the extension has beaten in
    /// the last few seconds.
    static var liveTakeID: UUID? {
        guard let defaults,
              let raw = defaults.string(forKey: activeTakeKey),
              let id = UUID(uuidString: raw) else { return nil }
        let last = defaults.double(forKey: heartbeatKey)
        guard Date().timeIntervalSince1970 - last < 4 else { return nil }
        return id
    }

    // MARK: Darwin notifications

    static func post(_ name: String) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(name as CFString), nil, nil, true)
    }

    static func error(_ message: String) -> NSError {
        NSError(domain: "com.natelaffan.monkeysee", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }
}

/// Which feature the next broadcast is for. Written by the app.
struct PendingTake: Codable {
    var featureID: UUID?
    var featureName: String?
    var projectName: String?
    /// Seconds of the broadcast left out at the start, so there's time to
    /// switch to the app being filmed. The iOS version of the countdown.
    var countdown: Int
    var requestedAt = Date()
}

/// One recording in the shared folder. Written by the extension, read and
/// finally deleted by the app.
struct TakeManifest: Codable, Identifiable {
    enum State: String, Codable {
        case recording
        case finished
        case empty
        case failed
    }

    var id: UUID
    var featureID: UUID?
    var featureName: String?
    var projectName: String?
    var startedAt: Date
    var endedAt: Date?
    var state: State = .recording
    var message: String?

    var videoFileName: String { id.uuidString + ".mov" }
    var manifestFileName: String { id.uuidString + ".json" }

    func save(in folder: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(self) else { return }
        try? data.write(to: folder.appendingPathComponent(manifestFileName), options: .atomic)
    }

    static func load(_ url: URL) -> TakeManifest? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(TakeManifest.self, from: data)
    }
}

/// Calls `handler` on the main queue whenever the Darwin notification
/// `name` is posted, from this process or another. Keep the object alive.
final class DarwinObserver {
    private let handler: () -> Void

    init(_ name: String, handler: @escaping () -> Void) {
        self.handler = handler
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), observer, { _, observer, _, _, _ in
            guard let observer else { return }
            let me = Unmanaged<DarwinObserver>.fromOpaque(observer).takeUnretainedValue()
            DispatchQueue.main.async { me.handler() }
        }, name as CFString, nil, .deliverImmediately)
    }

    deinit {
        CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                                Unmanaged.passUnretained(self).toOpaque())
    }
}
