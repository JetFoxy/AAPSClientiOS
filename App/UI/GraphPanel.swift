import SwiftUI
import Charts

/// One AAPS-style secondary graph: a titled canvas with a single measure on its own axis, plus an
/// optional second measure rescaled onto that axis.
///
/// Swift Charts has one Y axis per chart, and AAPS gives each of its two series an independent one.
/// Rather than normalise away information, the overlay keeps its *own* axis and is drawn by mapping
/// its observed range onto the primary's — so the primary keeps readable numbers and the overlay is
/// reported as a min–max range in the caption rather than as a position on someone else's scale.
struct GraphPanel: View {
    let series: GraphSeries
    var overlay: GraphSeries?
    let store: AppStore
    let cutoff: Date
    let end: Date
    var height: CGFloat = 90

    // Every sample is extracted in `init` rather than through computed properties. `body` reads each of
    // these several times per frame, and `points` filters + sorts the devicestatus history and the
    // treatment list (up to 2000 records) on every access — with `rescaled` doing that once per
    // overlay point, a panel on a socket-push re-render was re-summing the whole history for each
    // sample drawn. `init` runs once per value, which is the same thing SwiftUI already does.
    private let points: [GraphPoint]
    private let overlayPoints: [GraphPoint]
    private let primaryDomain: ClosedRange<Double>
    private let overlayRange: ClosedRange<Double>?

    @MainActor
    init(
        series: GraphSeries,
        overlay: GraphSeries? = nil,
        store: AppStore,
        cutoff: Date,
        end: Date,
        height: CGFloat = 90
    ) {
        self.series = series
        self.overlay = overlay
        self.store = store
        self.cutoff = cutoff
        self.end = end
        self.height = height

        let points = series.points(store: store, cutoff: cutoff, end: end) ?? []
        let overlayPoints = overlay?.points(store: store, cutoff: cutoff, end: end) ?? []
        self.points = points
        self.overlayPoints = overlayPoints
        self.primaryDomain = Self.domain(for: points, signed: series.isSigned)
        let overlayValues = overlayPoints.map(\.value)
        if let lo = overlayValues.min(), let hi = overlayValues.max() {
            overlayRange = lo...hi
        } else {
            overlayRange = nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            caption
            if points.isEmpty {
                Text(String(localized: "graph.noData"))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, minHeight: height, alignment: .center)
            } else {
                chart
            }
        }
    }

    private var chart: some View {
        Chart {
            // Positional IDs, not `GraphPoint.id`: `basalRatePoints` emits the end of one segment and
            // the start of the next at the same instant, so keying by date repeats an ID inside one
            // ForEach and SwiftUI resolves the duplicates to undefined behaviour.
            ForEach(Array(points.enumerated()), id: \.offset) { _, p in
                mark(p, series: series)
            }
            if !overlayPoints.isEmpty, let overlay {
                ForEach(Array(overlayPoints.enumerated()), id: \.offset) { _, p in
                    mark(
                        GraphPoint(date: p.date, value: rescaled(p.value)),
                        series: overlay
                    )
                }
                .foregroundStyle(by: .value("series", overlay.shortTitle))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            if primaryDomain.lowerBound < 0 {
                RuleMark(y: .value("Zero", 0))
                    .foregroundStyle(Color.secondary.opacity(0.35))
                    .lineStyle(StrokeStyle(lineWidth: 0.5))
            }
        }
        .chartXScale(domain: cutoff...end)
        .chartYScale(domain: primaryDomain)
        .chartXAxis(.hidden)
        .chartYAxis {
            // Each tick prints ITS OWN value. The previous version printed the domain's upper bound on
            // every tick, so a signed panel showed "-1, 1, 1" — three labels for two numbers — and the
            // "hide the labels when the span is small" rule hid them exactly where they mattered most
            // (activity/basal IOB are hundredths).
            AxisMarks(values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(Color.primary.opacity(0.1))
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(v.formatted(.number.precision(.fractionLength(0...2))))
                    }
                }
            }
        }
        .chartForegroundStyleScale([
            series.shortTitle: series.color,
            (overlay?.shortTitle ?? ""): (overlay?.color ?? .clear)
        ])
        .frame(height: height)
    }

    @ChartContentBuilder
    private func mark(_ p: GraphPoint, series: GraphSeries) -> some ChartContent {
        switch series.style {
        case .area:
            AreaMark(
                x: .value("T", p.date),
                yStart: .value("base", 0),
                yEnd: .value("V", p.value)
            )
            .foregroundStyle(series.color.opacity(0.7))
            .interpolationMethod(.monotone)
        case .line:
            LineMark(x: .value("T", p.date), y: .value("V", p.value), series: .value("s", series.shortTitle))
                .foregroundStyle(series.color)
                .interpolationMethod(.monotone)
        case .step:
            LineMark(x: .value("T", p.date), y: .value("V", p.value), series: .value("s", series.shortTitle))
                .foregroundStyle(series.color)
                .interpolationMethod(.stepEnd)
        case .bar:
            BarMark(x: .value("T", p.date), y: .value("V", p.value), width: .fixed(4))
                .foregroundStyle(series.color.opacity(0.8))
        }
    }

    private var caption: some View {
        HStack(spacing: 6) {
            Text(series.title)
                .font(.caption2).bold()
                .foregroundColor(series.color)
            Text(series.unit(store: store))
                .font(.caption2)
                .foregroundColor(.secondary)
            if let overlay, !overlayPoints.isEmpty {
                Text(overlay.shortTitle)
                    .font(.caption2).bold()
                    .foregroundColor(overlay.color)
                Text(overlayRangeCaption)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 6)
        .padding(.top, 4)
    }

    private var overlayRangeCaption: String {
        guard let range = overlayRange else { return "" }
        let fmt: (Double) -> String = { String(format: "%.2g", $0) }
        return range.lowerBound == range.upperBound
            ? fmt(range.lowerBound)
            : "\(fmt(range.lowerBound))–\(fmt(range.upperBound))"
    }

    // MARK: - Scales

    private static func domain(for points: [GraphPoint], signed: Bool) -> ClosedRange<Double> {
        let values = points.map(\.value)
        guard let lo = values.min(), let hi = values.max() else { return 0...1 }
        if signed {
            // Signed series: keep zero centred so the sign is readable, and never let a flat line
            // (a master that reports exactly 1.0 for the ratio) collapse into a zero-height domain.
            let magnitude = max(abs(lo), abs(hi))
            let bound = magnitude < 0.001 ? 1 : magnitude * 1.2
            return -bound...bound
        }
        let pad = max((hi - lo) * 0.1, hi * 0.05, 0.01)
        return 0...(hi + pad)
    }

    private func rescaled(_ value: Double) -> Double {
        guard let range = overlayRange else { return value }
        let span = max(range.upperBound - range.lowerBound, 0.01)
        let height = primaryDomain.upperBound - primaryDomain.lowerBound
        let lower = primaryDomain.lowerBound + height * 0.15
        let upper = primaryDomain.upperBound - height * 0.15
        return lower + (value - range.lowerBound) / span * (upper - lower)
    }
}

/// A row of toggle chips, greyed out for any series the master is not publishing.
///
/// Data availability drives the state, not a saved preference: a toggle the user cannot see the
/// result of is a lie about what the app can show.
struct GraphSeriesToggles: View {
    let store: AppStore
    let cutoff: Date
    let end: Date
    @Binding var selection: [GraphSeries]
    var options: [GraphSeries] = GraphSeries.allCases

    var body: some View {
        // One `hasData` pass for the whole row, not one per chip: each of them filters and sorts the
        // devicestatus history, and `body` runs on every AppStore publish — a socket push re-rendered
        // the row a dozen times over.
        let available = Set(options.filter { $0.hasData(store: store, cutoff: cutoff, end: end) })
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(options) { series in
                    chip(series, enabled: available.contains(series))
                }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 2)
        }
    }

    private func chip(_ series: GraphSeries, enabled: Bool) -> some View {
        let active = selection.contains(series)
        return Button {
            if active { selection.removeAll { $0 == series } } else { selection.append(series) }
        } label: {
            Text(series.shortTitle)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(active ? series.color.opacity(enabled ? 1 : 0.35) : Color.primary.opacity(0.1))
                .foregroundColor(active ? .white : .primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        // A selected series can always be switched OFF, even with no data — otherwise a panel that only
        // says "no data" would be stuck on screen with no way to remove it. Only switching a data-less
        // series ON is blocked.
        .disabled(!enabled && !active)
        .opacity(enabled || active ? 1 : 0.4)
    }
}
