import Foundation

/// When a rule is allowed to fire. Ported from Trio's `ActiveOption`
/// (`Trio/Sources/Models/GlucoseAlerts/DayNightOptions.swift`) — a carer's night is not a carer's day.
enum AlarmScheduleOption: String, Codable, CaseIterable, Identifiable {
    case always
    case day
    case night

    var id: String { rawValue }
    var title: String {
        switch self {
        case .always: String(localized: "alarm.schedule.always")
        case .day: String(localized: "alarm.schedule.day")
        case .night: String(localized: "alarm.schedule.night")
        }
    }
}

/// The user's day/night boundary. Ported from Trio's `GlucoseAlertConfiguration`, including its
/// wrap-around handling: the default (06:00 → 22:00) is a plain slice, but a user who sets
/// night = 03:00 and day = 11:00 gets a window that wraps midnight.
struct AlarmSchedule: Codable, Equatable {
    var dayStartMinutes: Int
    var nightStartMinutes: Int

    init(dayStartMinutes: Int = 6 * 60, nightStartMinutes: Int = 22 * 60) {
        self.dayStartMinutes = dayStartMinutes
        self.nightStartMinutes = nightStartMinutes
    }

    func isNight(at date: Date, calendar: Calendar = .current) -> Bool {
        let startOfDay = calendar.startOfDay(for: date)
        let minutes = calendar.dateComponents([.hour, .minute], from: date)
        let now = (minutes.hour ?? 0) * 60 + (minutes.minute ?? 0)
        let day = dayStartMinutes % 1440
        let night = nightStartMinutes % 1440
        // `night == day` is a degenerate schedule: neither window exists, so nothing is "night".
        if night == day { return false }
        if night > day {
            return now >= night || now < day
        }
        // night < day: the night window wraps midnight and the day window sits inside the day.
        return now >= night && now < day
    }
}

/// One configurable alarm, ported from Trio's `GlucoseAlert`
/// (`Trio/Sources/Models/GlucoseAlerts/GlucoseAlert.swift`).
///
/// The list, not a single threshold set, is the whole point: two "Low" rules — 80 mg/dL by day and
/// 70 mg/dL overnight — are the configuration a real user wants, and a follower has no other safety
/// net, so their alarm has to be as configurable as the loop's.
struct AlarmRule: Identifiable, Codable, Equatable {
    let id: UUID
    var type: AlarmType
    /// User-facing label, so "Low (night)" is distinguishable from "Low (day)" in the banner.
    var name: String
    var isEnabled: Bool
    /// Always mg/dl, like every other glucose number in this app; the UI converts for display.
    /// `carbsRequired` would be grams in Trio — not a rule type here, so this stays glucose-only.
    var thresholdMgdl: Int
    var schedule: AlarmScheduleOption
    /// Per-rule snooze, persisted with the rule. The engine keeps its own table for the *system*
    /// alarms (`.noData`, `.connectionLost`), which have no rule object to hang this on.
    var snoozedUntil: Date?

    init(
        id: UUID = UUID(),
        type: AlarmType,
        name: String? = nil,
        isEnabled: Bool = true,
        thresholdMgdl: Int? = nil,
        schedule: AlarmScheduleOption = .always,
        snoozedUntil: Date? = nil
    ) {
        self.id = id
        self.type = type
        self.name = name ?? type.defaultRuleName
        self.isEnabled = isEnabled
        self.thresholdMgdl = thresholdMgdl ?? type.defaultThresholdMgdl
        self.schedule = schedule
        self.snoozedUntil = snoozedUntil
    }

    func isSnoozed(at now: Date) -> Bool {
        guard let until = snoozedUntil else { return false }
        return now < until
    }

    /// Namespaced under `alarm.` so `AlarmInterruption` still promotes it to Time Sensitive.
    var identifier: String { "alarm.rule.\(id.uuidString)" }
}

extension AlarmRule {
    /// The rule set a user gets on first launch, derived from the thresholds they had already set.
    ///
    /// This is the migration: before rules existed, the only way to raise a hypo alarm was the fixed
    /// `AlarmThresholds` set, and a user who had carefully moved `low` to 65 must not silently get
    /// the default 70 back. `AlarmThresholds` itself is untouched — it still draws the chart bands and
    /// classifies the widget.
    static func migratedFrom(_ thresholds: AlarmThresholds) -> [AlarmRule] {
        [
            AlarmRule(type: .urgentLow, thresholdMgdl: thresholds.urgentLow),
            AlarmRule(type: .low, thresholdMgdl: thresholds.low),
            // A prediction alarm with no distinct threshold of its own: Trio defaults it to the same
            // value as `low`, and that is the right default here too — "will be low soon" and "is
            // low" mean the same number to the user.
            AlarmRule(type: .predictedLow, thresholdMgdl: thresholds.low),
            AlarmRule(type: .high, thresholdMgdl: thresholds.high),
            AlarmRule(type: .urgentHigh, thresholdMgdl: thresholds.urgentHigh),
        ]
    }
}
