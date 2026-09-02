import Foundation
import WatchConnectivity

/// Relays the latest glucose snapshot between the iPhone app and the Watch app.
///
/// The iPhone and Watch are separate physical devices with separate storage — unlike the
/// (same-device) Widget extension, the Watch app cannot read `SharedStore`'s App Group container;
/// nothing on the phone's filesystem is visible to a process running on the watch. This uses
/// `WCSession.updateApplicationContext`, which keeps only the latest payload and delivers it to
/// the other side whenever it next connects, including across launches — so the watch is never
/// more stale than the phone's last successful refresh, without either side needing to be
/// reachable at the moment the data changed.
final class WatchConnectivityBridge: NSObject {
    static let shared = WatchConnectivityBridge()

    /// Set by the watch app to receive pushed snapshots.
    var onUpdate: ((GlucoseSnapshot, DisplayConfig) -> Void)?

    private static let snapshotKey = "snapshot"
    private static let configKey = "config"

    private override init() {
        super.init()
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    #if os(iOS)
    /// Called by the iPhone app whenever it refreshes the shared snapshot.
    func push(snapshot: GlucoseSnapshot, config: DisplayConfig) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        guard let snapshotData = try? JSONEncoder().encode(snapshot),
              let configData = try? JSONEncoder().encode(config)
        else { return }
        try? WCSession.default.updateApplicationContext([
            Self.snapshotKey: snapshotData,
            Self.configKey: configData,
        ])
    }
    #endif
}

extension WatchConnectivityBridge: WCSessionDelegate {
    func session(
        _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {}

    #if os(iOS)
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    #endif

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let snapshotData = applicationContext[Self.snapshotKey] as? Data,
              let configData = applicationContext[Self.configKey] as? Data,
              let snapshot = try? JSONDecoder().decode(GlucoseSnapshot.self, from: snapshotData),
              let config = try? JSONDecoder().decode(DisplayConfig.self, from: configData)
        else { return }
        let handler = onUpdate
        DispatchQueue.main.async {
            handler?(snapshot, config)
        }
    }
}
