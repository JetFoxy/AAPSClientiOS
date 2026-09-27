import XCTest
@testable import AAPSClientiOS

/// The fire/retract/suppress state machine, tested as pure functions. It is the part of the alarm
/// system that decides whether the user gets woken up, so it gets the same treatment Trio's
/// coordinator gets: breach and retract predicates, suppression, schedules, and the "no data" edge.
final class AlarmRuleTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_770_000_000)

    // MARK: - Breach / recovery

    func test_lowFamilyBreachesAtOrBelowThreshold() {
        let low = AlarmRule(type: .low, thresholdMgdl: 70)
        XCTAssertTrue(AlarmRuleEvaluator.breached(low, valueMgdl: 70))
        XCTAssertTrue(AlarmRuleEvaluator.breached(low, valueMgdl: 52))
        XCTAssertFalse(AlarmRuleEvaluator.breached(low, valueMgdl: 71))
    }

    func test_highFamilyBreachesAtOrAboveThreshold() {
        let high = AlarmRule(type: .high, thresholdMgdl: 180)
        XCTAssertTrue(AlarmRuleEvaluator.breached(high, valueMgdl: 180))
        XCTAssertTrue(AlarmRuleEvaluator.breached(high, valueMgdl: 260))
        XCTAssertFalse(AlarmRuleEvaluator.breached(high, valueMgdl: 179))
    }

    /// The margin is what stops an alert flapping on and off while glucose hovers at the threshold.
    func test_recoveryRequiresCrossingTheMargin() {
        let low = AlarmRule(type: .low, thresholdMgdl: 70)
        XCTAssertFalse(
            AlarmRuleEvaluator.recovered(low, valueMgdl: 70 + AlarmRuleEvaluator.recoveryMarginMgdl - 1),
            "still the same event"
        )
        XCTAssertTrue(AlarmRuleEvaluator.recovered(low, valueMgdl: 70 + AlarmRuleEvaluator.recoveryMarginMgdl))
    }

    func test_highRecoveryIsSymmetricAndDownward() {
        let high = AlarmRule(type: .high, thresholdMgdl: 180)
        XCTAssertFalse(AlarmRuleEvaluator.recovered(high, valueMgdl: 180 - AlarmRuleEvaluator.recoveryMarginMgdl + 1))
        XCTAssertTrue(AlarmRuleEvaluator.recovered(high, valueMgdl: 180 - AlarmRuleEvaluator.recoveryMarginMgdl))
        XCTAssertFalse(AlarmRuleEvaluator.recovered(high, valueMgdl: 250), "a higher value is not a recovery")
    }

    // MARK: - Firing set

    private func firing(
        rules: [AlarmRule],
        reading: Int? = 120,
        prediction: Int? = nil,
        schedule: AlarmSchedule = AlarmSchedule(),
        previously: Set<UUID> = []
    ) -> Set<UUID> {
        AlarmRuleEvaluator.firingRuleIDs(
            rules: rules,
            readingMgdl: reading,
            predictionMgdl: prediction,
            schedule: schedule,
            previouslyFiring: previously,
            now: now
        )
    }

    func test_onlyBreachedRulesFire() {
        let urgentLow = AlarmRule(type: .urgentLow, thresholdMgdl: 55)
        let low = AlarmRule(type: .low, thresholdMgdl: 70)
        let high = AlarmRule(type: .high, thresholdMgdl: 180)

        let ids = firing(rules: [urgentLow, low, high], reading: 120)
        XCTAssertTrue(ids.isEmpty)

        XCTAssertEqual(firing(rules: [urgentLow, low, high], reading: 68), [low.id])
        XCTAssertEqual(firing(rules: [urgentLow, low, high], reading: 200), [high.id])
    }

    /// One glucose event, one alert. At 52 mg/dL both the urgent-low and the low rule are breached.
    func test_urgentLowSuppressesLow() {
        let urgentLow = AlarmRule(type: .urgentLow, thresholdMgdl: 55)
        let low = AlarmRule(type: .low, thresholdMgdl: 70)

        XCTAssertEqual(firing(rules: [low, urgentLow], reading: 52), [urgentLow.id])
    }

    func test_urgentHighSuppressesHigh() {
        let high = AlarmRule(type: .high, thresholdMgdl: 180)
        let urgentHigh = AlarmRule(type: .urgentHigh, thresholdMgdl: 250)

        XCTAssertEqual(firing(rules: [high, urgentHigh], reading: 260), [urgentHigh.id])
    }

    /// A suppressed rule that WAS firing must be retracted, not left on screen: the same event is now
    /// reported by the more severe alarm.
    func test_aSuppressedRuleIsRetracted() {
        let urgentLow = AlarmRule(type: .urgentLow, thresholdMgdl: 55)
        let low = AlarmRule(type: .low, thresholdMgdl: 70)

        XCTAssertEqual(
            firing(rules: [low, urgentLow], reading: 60, previously: [low.id]),
            [low.id],
            "still low, still not urgent: it keeps firing"
        )
        XCTAssertEqual(
            firing(rules: [low, urgentLow], reading: 50, previously: [low.id]),
            [urgentLow.id],
            "the ordinary low is gone from the set, so the caller retracts its notification"
        )
    }

    /// The point of the list: two rules of the same type, both live, both independent.
    func test_twoRulesOfTheSameTypeAreIndependent() {
        let day = AlarmRule(type: .low, thresholdMgdl: 80)
        let night = AlarmRule(type: .low, thresholdMgdl: 70)
        let rules = [day, night]

        XCTAssertEqual(
            firing(rules: rules, reading: 75),
            [day.id],
            "only the 80 rule is breached at 75"
        )
        XCTAssertEqual(
            firing(rules: rules, reading: 65),
            Set([day.id, night.id]),
            "both rules are breached at 65 — two independent notifications"
        )
    }

    func test_disabledAndSnoozedRulesNeverFire() {
        let disabled = AlarmRule(type: .low, isEnabled: false, thresholdMgdl: 70)
        let snoozed = AlarmRule(type: .low, thresholdMgdl: 70, snoozedUntil: now.addingTimeInterval(600))
        let expiredSnooze = AlarmRule(type: .high, thresholdMgdl: 180, snoozedUntil: now.addingTimeInterval(-1))

        XCTAssertTrue(firing(rules: [disabled], reading: 40).isEmpty)
        XCTAssertTrue(firing(rules: [snoozed], reading: 40).isEmpty)
        XCTAssertEqual(firing(rules: [expiredSnooze], reading: 200), [expiredSnooze.id])
    }

    /// A rule outside its day/night window must not fire — and one that WAS firing in that window has
    /// to be retracted when the window closes, or a "Low (night)" alert would greet the user at 06:00.
    func test_scheduleWindowsGateAndRetract() {
        let night = AlarmRule(type: .low, thresholdMgdl: 70, schedule: .night)
        // Night = 00:00–06:00, day = 06:00–24:00.
        let schedule = AlarmSchedule(dayStartMinutes: 6 * 60, nightStartMinutes: 0)
        let day = Date(timeIntervalSince1970: 1_770_000_000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        let threeAM = calendar.date(bySettingHour: 3, minute: 0, second: 0, of: day)!
        let tenAM = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: day)!

        func ids(now: Date, previously: Set<UUID> = []) -> Set<UUID> {
            AlarmRuleEvaluator.firingRuleIDs(
                rules: [night], readingMgdl: 40, predictionMgdl: nil, schedule: schedule,
                previouslyFiring: previously, now: now, calendar: calendar
            )
        }

        XCTAssertEqual(ids(now: threeAM), [night.id], "a low at 03:00 with a night-only rule fires")
        XCTAssertTrue(ids(now: tenAM).isEmpty, "the same low at 10:00 is outside the night window")
        XCTAssertTrue(
            ids(now: tenAM, previously: [night.id]).isEmpty,
            "and it is retracted once the window closes"
        )
    }

    /// A follower whose master publishes no `minPredBG` has no forecast. The prediction rule must
    /// stay quiet — and must not retract a hypo alarm just because the reading is missing.
    func test_missingReadingKeepsAFiredRuleAndSilencesTheForecastRule() {
        let low = AlarmRule(type: .low, thresholdMgdl: 70)
        let predicted = AlarmRule(type: .predictedLow, thresholdMgdl: 70)

        XCTAssertEqual(
            firing(rules: [low, predicted], reading: nil, prediction: nil, previously: [low.id]),
            [low.id],
            "no data does not clear an alarm that is already up — the .noData alarm says the feed died"
        )
    }

    func test_predictionRuleReadsTheForecastNotTheReading() {
        let predicted = AlarmRule(type: .predictedLow, thresholdMgdl: 70)
        XCTAssertEqual(AlarmRuleEvaluator.source(for: .predictedLow), .prediction)
        XCTAssertEqual(AlarmRuleEvaluator.source(for: .low), .reading)

        XCTAssertTrue(
            firing(rules: [predicted], reading: 120, prediction: 75).isEmpty,
            "a forecast above the threshold stays quiet even if the current reading is lower"
        )
        XCTAssertEqual(
            firing(rules: [predicted], reading: 120, prediction: 60),
            [predicted.id],
            "the forecast is judged on its own, not on the current reading"
        )
    }

    // MARK: - Schedule arithmetic

    func test_nightWindowHandlesBothLayouts() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let day = Date(timeIntervalSince1970: 1_770_000_000)
        func at(_ hour: Int) -> Date { calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)! }

        // Normal layout: day 06:00–22:00.
        let normal = AlarmSchedule(dayStartMinutes: 6 * 60, nightStartMinutes: 22 * 60)
        XCTAssertTrue(normal.isNight(at: at(23), calendar: calendar))
        XCTAssertTrue(normal.isNight(at: at(3), calendar: calendar))
        XCTAssertFalse(normal.isNight(at: at(12), calendar: calendar))
        XCTAssertFalse(normal.isNight(at: at(21), calendar: calendar))

        // Wrapped layout: night starts at 03:00, day at 11:00, so the night spans 03:00–11:00.
        let wrapped = AlarmSchedule(dayStartMinutes: 11 * 60, nightStartMinutes: 3 * 60)
        XCTAssertTrue(wrapped.isNight(at: at(2), calendar: calendar) == false)
        XCTAssertTrue(wrapped.isNight(at: at(4), calendar: calendar))
        XCTAssertTrue(wrapped.isNight(at: at(10), calendar: calendar))
        XCTAssertFalse(wrapped.isNight(at: at(12), calendar: calendar))

        // Degenerate: day == night means no night exists at all.
        let degenerate = AlarmSchedule(dayStartMinutes: 6 * 60, nightStartMinutes: 6 * 60)
        XCTAssertFalse(degenerate.isNight(at: at(3), calendar: calendar))
    }

    // MARK: - Migration

    /// The user's already-configured thresholds must survive the arrival of rules.
    func test_migrationCarriesExistingThresholds() {
        let thresholds = AlarmThresholds(urgentLow: 60, low: 75, high: 190, urgentHigh: 260, staleMinutes: 15)

        let rules = AlarmRule.migratedFrom(thresholds)

        XCTAssertEqual(rules.count, 5)
        XCTAssertEqual(rules.first { $0.type == .urgentLow }?.thresholdMgdl, 60)
        XCTAssertEqual(rules.first { $0.type == .low }?.thresholdMgdl, 75)
        XCTAssertEqual(rules.first { $0.type == .predictedLow }?.thresholdMgdl, 75)
        XCTAssertEqual(rules.first { $0.type == .high }?.thresholdMgdl, 190)
        XCTAssertEqual(rules.first { $0.type == .urgentHigh }?.thresholdMgdl, 260)
        XCTAssertTrue(rules.allSatisfy { $0.isEnabled })
        XCTAssertEqual(Set(rules.map(\.id)).count, 5, "each rule needs its own identity")
    }

    func test_onlyConfigurableTypesAreOffered() {
        XCTAssertEqual(AlarmType.allCases.filter(\.isConfigurable).count, 5)
        XCTAssertFalse(AlarmType.noData.isConfigurable)
        XCTAssertFalse(AlarmType.connectionLost.isConfigurable)
    }
}
