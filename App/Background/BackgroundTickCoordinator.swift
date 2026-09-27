import Foundation
import UIKit

/// Owns the background poll cadence and keeps each refresh alive across an
/// audio-session drop.
@MainActor final class BackgroundTickCoordinator {
    private var consecutiveMisses = 0
    private var lastSeenReadingDate: Date?

    /// How long until the next background poll.
    ///
    /// `lowPowerMode` demotes `aggressive` to the CGM-aligned cadence. The audio keep-alive itself
    /// cannot be given up — it is the only sub-5-minute path to data without an APNs server — so what
    /// Low Power Mode buys is the *request* rate: no 60-second poll train, just the one fetch after
    /// each CGM reading. iOS does not stop `UIBackgroundModes: ["audio"]` for the user, so without
    /// this the setting would be quietly ignored by the one part of the app that costs the most.
    ///
    /// Read per call rather than cached: the mode can flip while the app is backgrounded, and the
    /// next delay must reflect it without the chain being re-armed.
    func nextDelay(
        mode: KeepAliveMode,
        lastReadingDate: Date?,
        lowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    ) -> TimeInterval {
        if mode == .aggressive, !lowPowerMode {
            return BackgroundPollSchedule.aggressiveInterval
        }
        let next = BackgroundPollSchedule.nextPollDate(
            lastReadingDate: lastReadingDate,
            consecutiveMisses: consecutiveMisses,
            now: Date()
        )
        return max(1, next.timeIntervalSinceNow)
    }

    func tick(store: AppStore) async {
        let application = UIApplication.shared
        var taskId = UIBackgroundTaskIdentifier.invalid
        taskId = application.beginBackgroundTask(withName: "ns-background-refresh") {
            if taskId != .invalid {
                application.endBackgroundTask(taskId)
                taskId = .invalid
            }
        }

        // A pass skipped because another was in flight is not a missed reading: scoring it as one
        // would put the next tick on the short retry for nothing. An error still counts (`?? true`).
        let ran = (try? await store.refresh(scope: .light)) ?? true
        if ran {
            recordOutcome(latestReadingDate: store.readings.first?.date)
        }

        if taskId != .invalid {
            application.endBackgroundTask(taskId)
            taskId = .invalid
        }
    }

    /// Internal rather than private so the miss/reset bookkeeping is testable
    /// without standing up a UIApplication background task.
    func recordOutcome(latestReadingDate: Date?) {
        guard let latestReadingDate else {
            consecutiveMisses += 1
            return
        }
        if latestReadingDate == lastSeenReadingDate {
            consecutiveMisses += 1
        } else {
            consecutiveMisses = 0
            lastSeenReadingDate = latestReadingDate
        }
    }

    /// Forget everything learned about the poll cadence.
    ///
    /// `lastSeenReadingDate` has to go too: leaving it behind means a short
    /// foreground visit during which no new reading arrived is scored as a miss on
    /// the very next background tick, costing one pointless 30 s retry poll every
    /// time the user glances at the app.
    func reset() {
        consecutiveMisses = 0
        lastSeenReadingDate = nil
    }

    /// Old name, kept only so `App/App.swift` (owned elsewhere) keeps compiling.
    /// Delete once both call sites there move to `reset()`.
    func resetMisses() {
        reset()
    }
}
