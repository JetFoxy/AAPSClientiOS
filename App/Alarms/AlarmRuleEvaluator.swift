import Foundation

/// Decides which alarm rules are firing, from a reading and a forecast. Pure and static, so the whole
/// fire/retract/suppress state machine is testable without a store, a notifier or a clock.
///
/// Ported from `Trio/Sources/Services/Alerts/GlucoseAlertCoordinator.swift`. Three things are carried
/// over verbatim because they are the parts that keep the alert from being an annoyance:
///
/// 1. **A recovery margin** before a fired alert is retracted. Without it, a glucose sitting exactly
///    on the threshold re-arms and retracts every poll.
/// 2. **Priority suppression.** One glucose event must produce one alert: at 52 mg/dL an urgent-low
///    and a low are both breached, and two notifications for one event is how a user learns to mute
///    the app.
/// 3. **Independence of type.** Two `low` rules with different thresholds can both fire, which is the
///    whole reason this is a list and not a threshold set.
enum AlarmRuleEvaluator {
    /// Glucose recovered this far past the threshold before a fired alert is considered over.
    static let recoveryMarginMgdl = 5

    /// Which value a rule is judged against.
    enum Source {
        /// The newest CGM reading.
        case reading
        /// The master's own minimum-prediction trough (`LoopReason.minPredBg`).
        case prediction
    }

    static func source(for type: AlarmType) -> Source {
        type == .predictedLow ? .prediction : .reading
    }

    /// Low family breaches at or below its threshold; high family at or above.
    static func breached(_ rule: AlarmRule, valueMgdl: Int) -> Bool {
        switch rule.type {
        case .urgentLow, .low, .predictedLow: valueMgdl <= rule.thresholdMgdl
        case .high, .urgentHigh: valueMgdl >= rule.thresholdMgdl
        // Not a rule type; present for exhaustiveness so a future type cannot silently never fire.
        case .noData, .connectionLost: false
        }
    }

    /// Whether a rule that fired should now be considered recovered. Asymmetric on purpose: a low
    /// clears when glucose climbs `margin` above the threshold, a high when it falls `margin` below.
    static func recovered(_ rule: AlarmRule, valueMgdl: Int) -> Bool {
        switch rule.type {
        case .urgentLow, .low, .predictedLow: valueMgdl >= rule.thresholdMgdl + recoveryMarginMgdl
        case .high, .urgentHigh: valueMgdl <= rule.thresholdMgdl - recoveryMarginMgdl
        case .noData, .connectionLost: false
        }
    }

    /// The rules that should be firing right now, given the reading, the forecast and which ones
    /// already fired.
    ///
    /// `previouslyFiring` is what makes retraction possible: a rule stops being returned as soon as
    /// glucose recovers, and the caller retracts whatever disappeared from the set.
    ///
    /// Two passes, because suppression is not orderable. Trio can do it in one pass (urgent low is
    /// evaluated before low, and a fired urgent-low retracts the low on the way past) but it has no
    /// `urgentHigh`, and ours sits at the *other* end of the priority order: at 260 mg/dL the
    /// `high` rule is walked first, so a one-pass "has a more severe rule fired yet?" test never sees
    /// the urgent high in time and both notifications go out for one event. Deciding the raw breach
    /// set first and suppressing second is symmetric and order-independent.
    static func firingRuleIDs(
        rules: [AlarmRule],
        readingMgdl: Int?,
        predictionMgdl: Int?,
        schedule: AlarmSchedule,
        previouslyFiring: Set<UUID>,
        now: Date,
        calendar: Calendar = .current
    ) -> Set<UUID> {
        let eligible = rules.filter { rule in
            guard rule.isEnabled, !rule.isSnoozed(at: now) else { return false }
            switch rule.schedule {
            case .always: return true
            case .day: return !schedule.isNight(at: now, calendar: calendar)
            case .night: return schedule.isNight(at: now, calendar: calendar)
            }
        }

        // Pass 1: what is breached, per rule, with the value that rule is judged against.
        var breached: Set<UUID> = []
        for rule in eligible {
            let value: Int? = Self.source(for: rule.type) == .prediction ? predictionMgdl : readingMgdl
            guard let value else { continue }
            if Self.breached(rule, valueMgdl: value) { breached.insert(rule.id) }
        }

        // Pass 2: an urgent low swallows every ordinary low (and the forecast, which is the same event
        // arriving early); an urgent high swallows the ordinary high.
        let urgentLowFiring = eligible.contains { $0.type == .urgentLow && breached.contains($0.id) }
        let urgentHighFiring = eligible.contains { $0.type == .urgentHigh && breached.contains($0.id) }
        var suppressed: Set<UUID> = []
        if urgentLowFiring {
            suppressed.formUnion(eligible.filter { $0.type == .low || $0.type == .predictedLow }.map(\.id))
        }
        if urgentHighFiring {
            suppressed.formUnion(eligible.filter { $0.type == .high }.map(\.id))
        }

        var firing = breached.subtracting(suppressed)

        // A rule that was firing stays in the set until glucose clears the threshold by the recovery
        // margin, and stays there when the value simply went away. Retracting a hypo alarm the instant
        // a reading is missing would silence it at the worst possible moment — the `.noData` system
        // alarm is what says the feed died, not this.
        for rule in eligible where previouslyFiring.contains(rule.id) && !firing.contains(rule.id) {
            guard !suppressed.contains(rule.id) else { continue }
            let value: Int? = Self.source(for: rule.type) == .prediction ? predictionMgdl : readingMgdl
            // No value at all: the feed went away. Keep the alarm up — `.noData` is what reports the
            // missing data, and pulling the hypo alarm down at that moment is the one thing this must
            // never do.
            guard let value else {
                firing.insert(rule.id)
                continue
            }
            guard !Self.recovered(rule, valueMgdl: value) else { continue }
            firing.insert(rule.id)
        }
        return firing
    }
}
