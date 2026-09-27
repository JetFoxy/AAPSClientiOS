import XCTest
@testable import AAPSClientiOS

final class CountingNightscoutClient: FreshEntriesFixtureClient {
    var entriesCalls = 0
    var deviceStatusCalls = 0
    var treatmentsCalls = 0
    var profileCalls = 0

    override func fetchEntries(limit: Int) async throws -> [GlucoseReading] {
        entriesCalls += 1
        return try await super.fetchEntries(limit: limit)
    }

    override func fetchDeviceStatus() async throws -> LoopStatus? {
        deviceStatusCalls += 1
        return try await super.fetchDeviceStatus()
    }

    override func fetchTreatments(since: Date?) async throws -> [Treatment] {
        treatmentsCalls += 1
        return try await super.fetchTreatments(since: since)
    }

    override func fetchProfile() async throws -> NsProfile {
        profileCalls += 1
        return try await super.fetchProfile()
    }
}

final class RefreshScopeTests: XCTestCase {
    // A light refresh proves the connection is alive, so it must count as a
    // successful update for alarm staleness. Otherwise the stale check in
    // AlarmEngineLive.evaluate short-circuits to .noData and returns before it
    // ever compares glucose against the thresholds — spurious "No Data" alarms
    // every few minutes, and real low/high alarms silently never fire in the
    // background.
    @MainActor
    func test_lightRefresh_doesNotFireStaleNoDataAlarm() async throws {
        let notifier = MockNotifier()
        let store = AppStore(
            client: FreshEntriesFixtureClient(),
            alarmEngine: makeAlarmEngine(notifier: notifier)
        )

        try await store.refresh(scope: .light)

        XCTAssertFalse(
            notifier.posted.contains { $0.identifier == "alarm.noData" },
            "light refresh just fetched fresh data; it must not report it as stale"
        )
    }

    @MainActor
    func test_lightRefresh_stillEvaluatesGlucoseThresholds() async throws {
        let notifier = MockNotifier()
        let store = AppStore(
            client: FreshEntriesFixtureClient(),
            alarmEngine: makeAlarmEngine(notifier: notifier)
        )
        // Assign directly rather than via updateThresholds(_:), which persists to
        // UserDefaults and would leak these thresholds into every later test.
        store.thresholds = AlarmThresholds(
            urgentLow: 55, low: 70, high: 80, urgentHigh: 250, staleMinutes: 15
        )

        try await store.refresh(scope: .light)

        XCTAssertTrue(
            notifier.posted.contains { $0.identifier.hasPrefix("alarm.") && $0.identifier != "alarm.noData" },
            "a glucose alarm must still be reachable from the light path"
        )
    }

    /// The light path stays cheap: entries + devicestatus, plus one bounded `srvModified`-filtered
    /// treatments page for the Announcement relay (bg-light-announcements — every background wake
    /// path is `.light`, so relaying only from `.full` meant a pocketed phone never saw one).
    /// It must NOT pull profile, profileStore, careEvents, deviceStatusHistory or the config docs.
    @MainActor
    func test_lightRefresh_fetchesEntriesDeviceStatusAndTheAnnouncementProbeOnly() async throws {
        let client = CountingNightscoutClient()
        let store = AppStore(client: client, alarmEngine: makeAlarmEngine())

        try await store.refresh(scope: .light)

        XCTAssertEqual(client.entriesCalls, 1)
        XCTAssertEqual(client.deviceStatusCalls, 1)
        XCTAssertEqual(client.treatmentsCalls, 1)
        XCTAssertEqual(client.profileCalls, 0)
    }

    /// bg-light-announcements: the relay used to be reachable only from the full path.
    @MainActor
    func test_lightRefresh_relaysAnnouncements() async throws {
        // The "already relayed" marker is persisted now (it has to survive a relaunch), so it also
        // survives between test cases.
        UserDefaults.standard.removeObject(forKey: "announce.lastNotifiedDate")
        let client = CountingNightscoutClient()
        client.treatmentsOverride = [
            Treatment(
                id: "ann-light", eventType: "Announcement", date: Date(),
                insulin: nil, carbs: nil, durationMin: nil, enteredBy: nil, notes: "Pump paused",
                targetBottom: nil, targetTop: nil, profileName: nil, percentage: nil,
                absolute: nil, tempBasalPercent: nil
            )
        ]
        let notifier = MockNotifier()
        let store = AppStore(client: client, alarmEngine: makeAlarmEngine(), notifier: notifier)

        try await store.refresh(scope: .light)

        XCTAssertEqual(notifier.posted.map(\.body), ["Pump paused"])
    }

    /// bg-snooze-durability: `refreshLight` had no `isSnoozed` guard and never appended to
    /// `activeAlarms`, so a snoozed Connection Lost re-posted a notification on every background
    /// tick while the in-app banner said nothing.
    @MainActor
    func test_lightRefresh_respectsConnectionLostSnooze_andTracksActiveAlarms() async throws {
        let client = FreshEntriesFixtureClient()
        let notifier = MockNotifier()
        let engine = makeAlarmEngine(notifier: notifier)
        let store = AppStore(client: client, alarmEngine: engine, notifier: MockNotifier())
        // Pinned so leaked thresholds from another test cannot add a glucose alarm to the array.
        store.thresholds = AlarmThresholds(urgentLow: 55, low: 70, high: 180, urgentHigh: 250, staleMinutes: 15)

        try await store.refresh(scope: .light)
        client.shouldThrow = NsError.noNetwork

        do {
            try await store.refresh(scope: .light)
            XCTFail("Expected error")
        } catch {}

        XCTAssertEqual(store.activeAlarms, [.connectionLost])

        store.snoozeAlarms([.connectionLost], minutes: 15)
        notifier.posted.removeAll()

        do {
            try await store.refresh(scope: .light)
            XCTFail("Expected error")
        } catch {}

        XCTAssertFalse(notifier.posted.contains { $0.identifier == "alarm.connectionLost" })
        XCTAssertTrue(store.activeAlarms.isEmpty)
    }

    /// bg-foreground-full-refresh: the 60 s foreground tick used to take the ~28-request full pass
    /// every single time, because `isStale` is keyed to `lastRefresh` which only the full path moves.
    @MainActor
    func test_foregroundTick_takesTheLightPathBetweenFullRefreshes() async throws {
        let client = CountingNightscoutClient()
        let store = AppStore(client: client, alarmEngine: makeAlarmEngine())

        // Cold: nothing has been fetched, so the first tick must be the full pass.
        await store.refreshForeground()
        XCTAssertEqual(client.profileCalls, 1)
        XCTAssertEqual(client.entriesCalls, 1)

        // 90 s later: light only.
        await store.refreshForeground(now: Date().addingTimeInterval(90))
        XCTAssertEqual(client.profileCalls, 1, "the heavy pass must not repeat inside the interval")
        XCTAssertEqual(client.entriesCalls, 2)

        // Past the five-minute cadence the heavy pass runs again.
        await store.refreshForeground(now: Date().addingTimeInterval(6 * 60))
        XCTAssertEqual(client.profileCalls, 2)
    }

    @MainActor
    func test_fullRefresh_stillFetchesEverything() async throws {
        let client = CountingNightscoutClient()
        let store = AppStore(client: client, alarmEngine: makeAlarmEngine())

        try await store.refresh(scope: .full)

        XCTAssertEqual(client.entriesCalls, 1)
        XCTAssertEqual(client.deviceStatusCalls, 1)
        // One, not two: the fixture used to leave `fetchCareEvents` on the protocol default, which is
        // `fetchTreatments(since: nil)` — so this counter was measuring a second full sweep of
        // `/treatments` that the real client never makes (it filters by `eventType$in` server-side).
        XCTAssertEqual(client.treatmentsCalls, 1)
        XCTAssertEqual(client.profileCalls, 1)
    }

    @MainActor
    func test_lightRefresh_mergesIntoExistingReadings_withoutTruncating() async throws {
        let store = AppStore(client: FreshEntriesFixtureClient(), alarmEngine: makeAlarmEngine())
        let old = (1...200).map { i in
            GlucoseReading(
                date: Date(timeIntervalSince1970: 1_700_000_000 - Double(i) * 300),
                mgdl: 100,
                trend: .flat
            )
        }
        store.readings = old

        try await store.refresh(scope: .light)

        XCTAssertGreaterThanOrEqual(store.readings.count, old.count)
    }

    @MainActor
    func test_lightRefresh_deduplicatesByDate() async throws {
        let store = AppStore(client: FreshEntriesFixtureClient(), alarmEngine: makeAlarmEngine())

        try await store.refresh(scope: .light)
        let afterFirst = store.readings.count
        try await store.refresh(scope: .light)

        XCTAssertEqual(store.readings.count, afterFirst)
    }

    @MainActor
    func test_lightRefresh_capsReadingsAt288() async throws {
        let store = AppStore(client: FreshEntriesFixtureClient(), alarmEngine: makeAlarmEngine())
        let old = (1...400).map { i in
            GlucoseReading(
                date: Date(timeIntervalSince1970: 1_700_000_000 - Double(i) * 300),
                mgdl: 100,
                trend: .flat
            )
        }
        store.readings = old

        try await store.refresh(scope: .light)

        XCTAssertEqual(store.readings.count, 288)
    }

    @MainActor
    func test_lightRefresh_doesNotSuppressTheNextForegroundFullRefresh() async throws {
        let store = AppStore(client: FreshEntriesFixtureClient(), alarmEngine: makeAlarmEngine())

        try await store.refresh(scope: .light)

        XCTAssertTrue(store.isStale)
    }

    @MainActor
    func test_fullRefresh_clearsStaleness() async throws {
        let store = AppStore(client: FreshEntriesFixtureClient(), alarmEngine: makeAlarmEngine())

        try await store.refresh(scope: .full)

        XCTAssertFalse(store.isStale)
    }
}

/// Fails every read while `fails` is set, so the throwing path can be left again afterwards.
/// Subclasses `FreshEntriesFixtureClient` directly because `CountingNightscoutClient` is final.
final class ToggleFailingClient: FreshEntriesFixtureClient {
    var fails = true

    override func fetchEntries(limit: Int) async throws -> [GlucoseReading] {
        if fails { throw NsError.noNetwork }
        return try await super.fetchEntries(limit: limit)
    }
}

/// A server that 500s only on the treatments read, so the sweep's failure path is reachable without
/// taking the whole feed down.
final class TreatmentsFailingClient: FreshEntriesFixtureClient {
    var fetchAttemptedSinceFailStarted = 0
    var treatmentsCalls = 0

    override func fetchTreatments(since: Date?) async throws -> [Treatment] {
        treatmentsCalls += 1
        if since == nil {
            fetchAttemptedSinceFailStarted += 1
            throw NsError.noNetwork
        }
        return try await super.fetchTreatments(since: since)
    }
}

/// Entries 500 while treatments work — the treatments sync point must still advance.
final class EntriesFailingClient: FreshEntriesFixtureClient {
    var treatmentsSinceArgs: [Date?] = []

    override func fetchEntries(limit: Int) async throws -> [GlucoseReading] {
        throw NsError.noNetwork
    }

    override func fetchTreatments(since: Date?) async throws -> [Treatment] {
        treatmentsSinceArgs.append(since)
        return try await super.fetchTreatments(since: since)
    }
}

final class RefreshCoalescingTests: XCTestCase {
    /// A failing entries stage used to veto the treatments sync point, and with no sync point the
    /// next pass inside the reconcile window skipped treatments entirely.
    @MainActor
    func test_treatmentsSyncPointAdvancesEvenWhenEntriesFail() async throws {
        let client = EntriesFailingClient()
        let store = AppStore(client: client, alarmEngine: makeAlarmEngine())

        try? await store.refresh(scope: .full)
        try? await store.refresh(scope: .full)

        XCTAssertEqual(client.treatmentsSinceArgs.count, 2, "the second pass must still read treatments")
        XCTAssertNil(client.treatmentsSinceArgs[0], "first pass is the full sweep")
        XCTAssertNotNil(client.treatmentsSinceArgs[1], "second pass is the cheap incremental read")
    }

    /// Callers that score the outcome (the background tick) need to know the pass was skipped, or a
    /// skip is miscounted as a missed CGM reading.
    @MainActor
    func test_refreshReportsWhetherItActuallyRan() async throws {
        let client = CountingNightscoutClient()
        let store = AppStore(client: client, alarmEngine: makeAlarmEngine())

        async let a = store.refresh(scope: .light)
        async let b = store.refresh(scope: .light)
        async let c = store.refresh(scope: .light)
        let ran = try await [a, b, c]

        XCTAssertEqual(ran.filter { $0 }.count, 1, "exactly one of three concurrent calls runs")
        XCTAssertEqual(client.entriesCalls, 1)
    }

    /// Five sources — foreground timer, audio tick, both BGTask kinds, the socket — can land inside
    /// the same second. Because `NightscoutClientLive` is an actor, overlapping passes queue rather
    /// than collapse, so without the guard a burst of three costs nine requests instead of three.
    @MainActor
    func test_overlappingRefreshesCollapseIntoOnePass() async throws {
        let client = CountingNightscoutClient()
        let store = AppStore(client: client, alarmEngine: makeAlarmEngine())

        async let first: Bool = store.refresh(scope: .light)
        async let second: Bool = store.refresh(scope: .light)
        async let third: Bool = store.refresh(scope: .light)
        _ = try await (first, second, third)

        XCTAssertEqual(client.entriesCalls, 1, "three concurrent light refreshes must cost one fetch")
    }

    @MainActor
    func test_refreshStillRunsAgainAfterThePreviousOneFinished() async throws {
        let client = CountingNightscoutClient()
        let store = AppStore(client: client, alarmEngine: makeAlarmEngine())

        try await store.refresh(scope: .light)
        try await store.refresh(scope: .light)

        XCTAssertEqual(client.entriesCalls, 2, "the guard must not become a one-shot latch")
    }

    @MainActor
    func test_failedRefreshStillReleasesTheGuard() async throws {
        let client = ToggleFailingClient()
        let store = AppStore(client: client, alarmEngine: makeAlarmEngine())

        try? await store.refresh(scope: .light)
        client.fails = false
        try await store.refresh(scope: .light)

        XCTAssertEqual(store.readings.count, 2, "the second pass ran instead of being skipped")
    }

    /// A master whose treatments paging is broken used to re-issue the whole 20-page sweep on every
    /// refresh, forever, because `lastTreatmentSweep` only advanced on success.
    @MainActor
    func test_brokenTreatmentSweepIsAttemptedOncePerReconcileWindow() async throws {
        let client = TreatmentsFailingClient()
        let store = AppStore(client: client, alarmEngine: makeAlarmEngine())

        try? await store.refresh(scope: .full)
        XCTAssertEqual(client.fetchAttemptedSinceFailStarted, 1)

        // A second full pass inside the reconcile window must not re-sweep, and must not fall back to
        // a "fetch everything" read either — there is no sync point to make an incremental read cheap.
        try? await store.refresh(scope: .full)
        XCTAssertEqual(client.fetchAttemptedSinceFailStarted, 1, "the unpaged sweep must not repeat")
        XCTAssertEqual(client.treatmentsCalls, 1, "with no sync point the stage is skipped, not retried")
    }
}

final class TreatmentRetentionTests: XCTestCase {
    private func treatment(_ id: String, at offset: TimeInterval) -> Treatment {
        Treatment(
            id: id,
            eventType: "Site Change",
            date: Date(timeIntervalSince1970: 1_700_000_000 + offset),
            insulin: nil, carbs: nil, durationMin: nil, enteredBy: nil, notes: nil,
            targetBottom: nil, targetTop: nil, profileName: nil, percentage: nil, absolute: nil,
            tempBasalPercent: nil
        )
    }

    /// `treatments` was the only unbounded collection in the store. The cap is deliberately larger
    /// than one full sweep (20 pages of 100) so a healthy master can never reach it.
    func test_capsTheRetentionWindowAtOneFullSweepsWorth() {
        let all = (0..<AppStore.maxRetainedTreatments + 500).map {
            treatment("t\($0)", at: Double($0))
        }

        let capped = AppStore.cappedTreatments(all)

        XCTAssertEqual(capped.count, AppStore.maxRetainedTreatments)
        XCTAssertEqual(capped.first?.id, "t0", "newest-first order is preserved")
    }

    func test_doesNotReorderOrCopyAHealthyWindow() {
        let all = (0..<50).map { treatment("t\($0)", at: Double($0)) }

        let capped = AppStore.cappedTreatments(all)

        XCTAssertEqual(capped.map(\.id), all.map(\.id))
    }
}
