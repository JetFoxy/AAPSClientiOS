import SwiftUI

/// One plotted sample. Deliberately uniform across every series so a single chart body can draw
/// IOB, COB, BGI, basal rate and bolus doses without a branch per series.
struct GraphPoint: Identifiable, Equatable {
    let date: Date
    let value: Double
    var id: Date { date }
}

/// The AAPS overview graph series, narrowed to the ones a follower can actually fill.
///
/// AAPS defines nineteen (`SeriesType` in
/// `AndroidAPS/ui/src/commonMain/kotlin/app/aaps/ui/compose/overview/graphs/GraphConfiguration.kt`).
/// Twelve of them are reproduced here; the rest are missing because *no follower can read them*, not
/// because they were skipped:
///
/// - `HEART_RATE`, `STEPS`, `ACTIVITY` — AAPSClient gets these from a paired phone app over a local
///   broadcast. Nothing publishes them to Nightscout, so there is no request that could return them.
/// - `ACCE_ISF`, `BG_ISF`, `PP_ISF`, `DRIFT_ISF`, `DURA_ISF`, `FINAL_ISF`, `IOB_TH_EFFECTIVE` —
///   AutoISF's internal decomposition. AAPS computes and displays them locally and does not upload
///   them to `devicestatus`.
///
/// `DEV_SLOPE` is likewise a local derivation of two consecutive DEV values and buys nothing here:
/// the DEV curve next to it carries the same information visually.
///
/// `PREDICTIONS` is not a panel either — the four prediction curves are already drawn on the glucose
/// chart, which is the only place they are meaningful (they are glucose, not a second measure).
enum GraphSeries: String, CaseIterable, Identifiable, Codable {
    case iob
    case absIob
    case cob
    case bgi
    case deviation
    case basalIob
    case activityIob
    case sensitivity
    case dynamicISF
    case basalRate
    case insulin
    case carbs

    var id: String { rawValue }

    /// Industry-standard short label. These are the same acronyms AAPS, Nightscout and the loop
    /// documentation use, so they stay untranslated — a caregiver reads "IOB", not a translated word.
    var shortTitle: String {
        switch self {
        case .iob: "IOB"
        case .absIob: "Abs IOB"
        case .cob: "COB"
        case .bgi: "BGI"
        case .deviation: "Dev"
        case .basalIob: "Basal IOB"
        case .activityIob: "Activity"
        case .sensitivity: "Sens"
        case .dynamicISF: "ISF"
        case .basalRate: "Basal"
        case .insulin: "Insulin"
        case .carbs: "Carbs"
        }
    }

    /// Panel heading in the user's own language. Localized, unlike `shortTitle`.
    var title: String {
        switch self {
        case .iob: String(localized: "graph.iob")
        case .absIob: String(localized: "graph.absIob")
        case .cob: String(localized: "graph.cob")
        case .bgi: String(localized: "graph.bgi")
        case .deviation: String(localized: "graph.deviation")
        case .basalIob: String(localized: "graph.basalIob")
        case .activityIob: String(localized: "graph.activityIob")
        case .sensitivity: String(localized: "graph.sensitivity")
        case .dynamicISF: String(localized: "graph.dynamicISF")
        case .basalRate: String(localized: "graph.basalRate")
        case .insulin: String(localized: "graph.insulin")
        case .carbs: String(localized: "graph.carbs")
        }
    }

    var color: Color {
        switch self {
        case .iob: .blue
        case .absIob: .blue.opacity(0.6)
        case .cob: .orange
        case .bgi: .pink
        case .deviation: .purple
        case .basalIob: .teal
        case .activityIob: .green
        case .sensitivity: .mint
        case .dynamicISF: .pink
        case .basalRate: Color(red: 0.118, green: 0.588, blue: 0.988)
        case .insulin: .indigo
        case .carbs: .orange
        }
    }

    /// Unit label in the *display's* units, which is what the axis carries.
    @MainActor
    func unit(store: AppStore) -> String {
        switch self {
        case .iob, .absIob, .basalIob, .activityIob, .insulin: "U"
        case .cob, .carbs: "g"
        case .sensitivity: "%"
        case .basalRate: "U/h"
        case .bgi, .deviation, .dynamicISF: store.displayUnits == .mmol ? "mmol/l" : "mg/dl"
        }
    }

    /// How the samples are drawn.
    enum Style { case area, line, step, bar }

    var style: Style {
        switch self {
        case .iob, .absIob, .cob: .area
        case .bgi, .deviation, .basalIob, .activityIob, .sensitivity, .dynamicISF: .line
        case .basalRate: .step
        case .insulin, .carbs: .bar
        }
    }

    /// Whether zero is in the middle of the axis. IOB/BGI/DEV are signed quantities whose sign is the
    /// whole point, so a zero-based axis would flatten half of them against the floor.
    var isSigned: Bool {
        switch self {
        case .iob, .bgi, .deviation, .basalIob, .activityIob: true
        case .absIob, .cob, .sensitivity, .dynamicISF, .basalRate, .insulin, .carbs: false
        }
    }

    /// Whether a second series shares this panel's axis. AAPS allows up to two series per secondary
    /// graph; the pairing it ships by default (ISF + sensitivity ratio) is the only one where the two
    /// genuinely belong on the same canvas, so it is the only pairing offered.
    var suggestedOverlay: GraphSeries? {
        self == .dynamicISF ? .sensitivity : nil
    }

    // MARK: - Data

    /// Glucose-unit series are published in the *profile's* units; everything else is unitless or in
    /// insulin/carb units.
    @MainActor
    private func glucoseVal(_ mgdl: Double, store: AppStore) -> Double {
        guard let profileUnits = store.profile?.units else { return mgdl }
        return convertUnit(value: mgdl, from: profileUnits, to: store.displayUnits)
    }

    /// Samples for this series over `[cutoff, end]`, or `nil` when the master published nothing that
    /// could fill it. `nil` is what greys a toggle out: a panel that silently draws an empty axis is
    /// worse than one that is visibly unavailable.
    @MainActor
    func points(store: AppStore, cutoff: Date, end: Date) -> [GraphPoint]? {
        switch self {
        case .iob:
            return map(status(store, cutoff)) { $0.iob }
        case .absIob:
            return map(status(store, cutoff)) { abs($0.iob) }
        case .cob:
            return map(status(store, cutoff)) { $0.cob }
        case .bgi:
            return map(status(store, cutoff)) { $0.bgi.map { glucoseVal($0, store: store) } }
        case .deviation:
            return map(status(store, cutoff)) { $0.deviation.map { glucoseVal($0, store: store) } }
        case .basalIob:
            return map(status(store, cutoff)) { $0.basalIob }
        case .activityIob:
            return map(status(store, cutoff)) { $0.activityIob }
        case .sensitivity:
            return map(status(store, cutoff)) { $0.sensitivityRatio.map { $0 * 100 } }
        case .dynamicISF:
            return map(status(store, cutoff)) { $0.variableSens.map { glucoseVal($0, store: store) } }
        case .basalRate:
            return basalRatePoints(store: store, cutoff: cutoff, end: end)
        case .insulin:
            return treatmentPoints(store: store, cutoff: cutoff, end: end) { ($0.insulin ?? 0) > 0 ? $0.insulin : nil }
        case .carbs:
            return treatmentPoints(store: store, cutoff: cutoff, end: end) { ($0.carbs ?? 0) > 0 ? $0.carbs : nil }
        }
    }

    @MainActor
    func hasData(store: AppStore, cutoff: Date, end: Date) -> Bool {
        points(store: store, cutoff: cutoff, end: end)?.isEmpty == false
    }

    /// `DeviceStatusEntry` already drops records the master published without an APS result, so every
    /// device-status series draws from the same filtered, ascending list.
    @MainActor
    private func status(_ store: AppStore, _ cutoff: Date) -> [DeviceStatusEntry] {
        store.deviceStatusHistory
            .filter { $0.date >= cutoff && $0.date <= Date() }
            .sorted { $0.date < $1.date }
    }

    private func map(_ entries: [DeviceStatusEntry], _ value: (DeviceStatusEntry) -> Double?) -> [GraphPoint]? {
        let points = entries.compactMap { e in value(e).map { GraphPoint(date: e.date, value: $0) } }
        return points.isEmpty ? nil : points
    }

    @MainActor
    private func treatmentPoints(
        store: AppStore,
        cutoff: Date,
        end: Date,
        _ value: (Treatment) -> Double?
    ) -> [GraphPoint]? {
        let points = store.treatments
            .filter { $0.date >= cutoff && $0.date <= end }
            .sorted { $0.date < $1.date }
            .compactMap { t in value(t).map { GraphPoint(date: t.date, value: $0) } }
        return points.isEmpty ? nil : points
    }

    /// The rate the pump actually delivered, as a step function: two samples per segment, the second
    /// at its end, so the line is flat across the segment and vertical at the change.
    @MainActor
    private func basalRatePoints(store: AppStore, cutoff: Date, end: Date) -> [GraphPoint]? {
        var points: [GraphPoint] = []
        for segment in actualBasalSegments(
            profile: store.profile,
            tempBasals: store.treatments.filter { $0.eventType == "Temp Basal" },
            windowStart: cutoff,
            windowEnd: end
        ) {
            points.append(GraphPoint(date: segment.start, value: segment.rate))
            points.append(GraphPoint(date: segment.end, value: segment.rate))
        }
        return points.isEmpty ? nil : points
    }
}

/// `@AppStorage` has no array support, so graph selections (the Graphs screen and Home) are persisted
/// as a raw string. `""` means "never configured" and yields the caller's default; an explicit empty
/// selection is stored as `none`, so switching every panel off survives a relaunch instead of snapping
/// back to the default.
enum GraphSelectionCodec {
    private static let emptyMarker = "none"

    static func encode(_ selection: [GraphSeries]) -> String {
        selection.isEmpty ? emptyMarker : selection.map(\.rawValue).joined(separator: ",")
    }

    static func decode(_ raw: String, default fallback: [GraphSeries]) -> [GraphSeries] {
        if raw.isEmpty { return fallback }
        if raw == emptyMarker { return [] }
        return raw.split(separator: ",").compactMap { GraphSeries(rawValue: String($0)) }
    }
}
