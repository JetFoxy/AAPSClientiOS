import XCTest
@testable import AAPSClientiOS

/// The engine's scope narrowed when configurable alarm rules arrived: it now owns the alarms that
/// describe the APP's health (no data) and the snooze table, and nothing about glucose thresholds.
/// Every "urgentLowFires"-style test that used to live here now lives in `AlarmRuleTests`, against
/// `AlarmRuleEvaluator` — that is where the threshold logic moved, not where it disappeared.
final class AlarmEngineTests: XCTestCase {
    private let staleMinutes = 15

    private func noData(
        _ engine: AlarmEngineLive,
        latest: GlucoseReading?,
        lastUpdate: Date,
        now: Date = .now
    ) -> Bool {
        engine.isNoData(latest: latest, lastUpdate: lastUpdate, now: now, staleMinutes: staleMinutes)
    }

    // MARK: - No data

    /// In range and fresh: not our business. The glucose rules are evaluated elsewhere.
    func test_freshInRangeReadingIsNotNoData() {
        let engine = makeAlarmEngine()
        let reading = GlucoseReading(date: .now, mgdl: 120, trend: .flat)
        XCTAssertFalse(noData(engine, latest: reading, lastUpdate: .now))
    }

    func test_noDataWhenReadingIsStale() {
        let engine = makeAlarmEngine()
        let reading = GlucoseReading(date: Date().addingTimeInterval(-20 * 60), mgdl: 120, trend: .flat)
        XCTAssertTrue(noData(engine, latest: reading, lastUpdate: .now))
    }

    // The whole point of bg-stale-from-reading: a frozen CGM behind a perfectly
    // healthy Nightscout. Every fetch returns 200, so `lastUpdate` is now — and the
    // old engine happily alarmed on the 40-minute-old number as if it were current.
    func test_noDataWhenFetchIsHealthyButReadingIsFrozen() {
        let engine = makeAlarmEngine()
        let frozen = GlucoseReading(date: Date().addingTimeInterval(-40 * 60), mgdl: 45, trend: .flat)
        XCTAssertTrue(
            noData(engine, latest: frozen, lastUpdate: .now),
            "a stale reading must be reported as no data rather than alarmed on as if it were current"
        )
    }

    // Mirror image: the network has been down for an hour but the CGM value we hold
    // is 2 minutes old. That is a `.connectionLost` condition, which AppStore owns —
    // the engine must not call it No Data and mask the real glucose state.
    func test_staleFetchWithFreshReadingIsNotNoData() {
        let engine = makeAlarmEngine()
        let reading = GlucoseReading(date: Date().addingTimeInterval(-2 * 60), mgdl: 120, trend: .flat)
        XCTAssertFalse(
            noData(engine, latest: reading, lastUpdate: Date().addingTimeInterval(-60 * 60))
        )
    }

    func test_noDataWhenNilReading() {
        let engine = makeAlarmEngine()
        XCTAssertTrue(noData(engine, latest: nil, lastUpdate: .now))
    }

    // A follower that has never completed a fetch must raise, not sit silent.
    func test_noDataWhenNeverFetched() {
        let engine = makeAlarmEngine()
        let reading = GlucoseReading(date: .now, mgdl: 120, trend: .flat)
        XCTAssertTrue(noData(engine, latest: reading, lastUpdate: .distantPast))
    }

    func test_noDataWhenNeverFetchedAndNoReadings() {
        let engine = makeAlarmEngine()
        XCTAssertTrue(noData(engine, latest: nil, lastUpdate: .distantPast))
    }

    /// The staleness window is the user's own No-Data threshold, not a constant.
    func test_staleMinutesIsHonoured() {
        let engine = makeAlarmEngine()
        let reading = GlucoseReading(date: Date().addingTimeInterval(-10 * 60), mgdl: 120, trend: .flat)
        XCTAssertTrue(engine.isNoData(latest: reading, lastUpdate: .now, now: .now, staleMinutes: 5))
        XCTAssertFalse(engine.isNoData(latest: reading, lastUpdate: .now, now: .now, staleMinutes: 15))
    }

    // MARK: - Snooze

    func test_isSnoozedTrueBeforeExpiry() {
        let engine = makeAlarmEngine()
        engine.snooze(.low, until: Date().addingTimeInterval(900))
        XCTAssertTrue(engine.isSnoozed(.low, now: Date()))
    }

    func test_isSnoozedFalseAfterExpiry() {
        let engine = makeAlarmEngine()
        engine.snooze(.low, until: Date().addingTimeInterval(900))
        XCTAssertFalse(engine.isSnoozed(.low, now: Date().addingTimeInterval(901)))
    }

    func test_isSnoozedFalseWhenNeverSnoozed() {
        let engine = makeAlarmEngine()
        XCTAssertFalse(engine.isSnoozed(.noData, now: .now))
    }

    // MARK: - Snooze durability

    /// A snooze that does not survive the process is not a snooze. The BGProcessing resurrect path
    /// and an OOM relaunch both build a fresh engine mid-snooze; before this, the very next refresh
    /// re-raised the same Time-Sensitive Urgent Low against the same still-low reading, minutes
    /// after the user deliberately silenced it — and then on every poll for the rest of the window.
    func test_snoozeSurvivesANewEngineInTheSameDefaults() {
        let defaults = makeAlarmDefaults()

        let before = AlarmEngineLive(notifier: MockNotifier(), defaults: defaults)
        before.snooze(.noData, until: Date().addingTimeInterval(30 * 60))

        let afterRelaunch = AlarmEngineLive(notifier: MockNotifier(), defaults: defaults)

        XCTAssertTrue(afterRelaunch.isSnoozed(.noData, now: Date()))
    }

    /// The reload must not resurrect a snooze that has already run out — that would silence an alarm
    /// for a window the user never asked for.
    func test_anExpiredSnoozeIsNotReloaded() {
        let defaults = makeAlarmDefaults()

        let before = AlarmEngineLive(notifier: MockNotifier(), defaults: defaults)
        before.snooze(.noData, until: Date().addingTimeInterval(-1))

        let afterRelaunch = AlarmEngineLive(notifier: MockNotifier(), defaults: defaults)

        XCTAssertFalse(afterRelaunch.isSnoozed(.noData, now: Date()))
    }

    /// The persisted table is keyed by `AlarmType.rawValue`, so those raw values are a storage
    /// contract: renaming a case silently drops every live snooze on upgrade.
    func test_alarmTypeRawValuesAreTheStorageContract() {
        XCTAssertEqual(
            AlarmType.allCases.map(\.rawValue).sorted(),
            ["connectionLost", "high", "low", "noData", "predictedLow", "urgentHigh", "urgentLow"]
        )
    }
}
