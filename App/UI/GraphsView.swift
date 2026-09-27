import SwiftUI
import Charts

/// The full AAPS graph set, one panel per measure.
///
/// AAPS splits its overview into a fixed BG graph, a fixed IOB graph and up to five *user-configured*
/// secondary graphs. This screen is the same idea in one list: the glucose chart stays on Home where
/// it is watched live, and everything else is here, each series toggleable and each panel keeping its
/// own axis.
struct GraphsView: View {
    @ObservedObject var store: AppStore

    @AppStorage("graphs.rangeHours") private var rangeHours = 6
    @AppStorage("graphs.series") private var seriesRaw = ""
    @AppStorage("graphs.showGlucose") private var showGlucose = true

    /// `@AppStorage` is a `nonmutating` setter, so this can rebind from inside the escaping closure
    /// even though `GraphsView` is a struct.
    private var selectionBinding: Binding<[GraphSeries]> {
        Binding(
            get: { selection },
            set: { seriesRaw = GraphSelectionCodec.encode($0) }
        )
    }

    private var cutoff: Date { Date().addingTimeInterval(-Double(rangeHours) * 3600) }
    private var end: Date { Date() }

    /// A stale entry naming a series that no longer exists is dropped by the decoder rather than
    /// rendered as a gap.
    private var selection: [GraphSeries] {
        GraphSelectionCodec.decode(seriesRaw, default: Self.defaultSelection)
    }

    /// IOB and the deviation curve are what a follower actually reads; a series the master does not
    /// publish greys its own chip out, so the default does not have to be defensive about BGI.
    private static let defaultSelection: [GraphSeries] = [.iob, .deviation, .sensitivity]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Picker(String(localized: "graphs.range"), selection: $rangeHours) {
                    ForEach([3, 6, 12, 24], id: \.self) { Text("\($0)h").tag($0) }
                }
                .pickerStyle(.segmented)

                // Say so instead of drawing a silently half-empty 24 h chart. Raising the document
                // limits is not the answer — devicestatus documents are kilobytes each and the request
                // is on every full pass.
                if let start = coverageStart, start > cutoff.addingTimeInterval(15 * 60) {
                    Text(String(format: String(localized: "graphs.coverage"),
                                start.formatted(date: .omitted, time: .shortened)))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                GraphSeriesToggles(store: store, cutoff: cutoff, end: end, selection: selectionBinding)

                if showGlucose {
                    glucoseChart
                }
                ForEach(selection) { series in
                    GraphPanel(
                        series: series,
                        overlay: series.suggestedOverlay,
                        store: store,
                        cutoff: cutoff,
                        end: end,
                        height: 110
                    )
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 16)
        }
        .background(Color(.systemBackground))
        .navigationTitle("graphs.title")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Toggle(isOn: $showGlucose) {
                    Label("graphs.glucose", systemImage: "waveform.path.ecg")
                }
                .toggleStyle(.button)
            }
        }
    }

    /// The same glucose curve as Home, minus its treatment popover: on this screen the panels are the
    /// subject, and a second copy of the BG chart with its own taps would be a second thing to keep in
    /// sync.
    private var glucoseChart: some View {
        GlucoseCurve(readings: windowReadings, store: store, cutoff: cutoff, end: end)
            .frame(height: 180)
    }

    /// The tighter of the two windows the store actually holds. Both are fetched with a 288-document
    /// limit, so a 24 h range can be only partly covered (1-minute CGMs, chatty devicestatus uploaders).
    private var coverageStart: Date? {
        let oldestReading = store.readings.map(\.date).min()
        let oldestStatus = store.deviceStatusHistory.map(\.date).min()
        return [oldestReading, oldestStatus].compactMap { $0 }.max()
    }

    private var windowReadings: [GlucoseReading] {
        store.readings.filter { $0.date >= cutoff }
    }
}

/// Glucose line + coloured dots over an explicit window. Split out of `GraphsView` because the same
/// marks inlined there pushed the type-checker past its limit.
private struct GlucoseCurve: View {
    let readings: [GlucoseReading]
    @ObservedObject var store: AppStore
    let cutoff: Date
    let end: Date

    private func y(_ mgdl: Int) -> Double {
        store.displayUnits == .mmol ? Double(mgdl) / glucoseMmolFactor : Double(mgdl)
    }

    private var domain: ClosedRange<Double> {
        store.displayUnits == .mmol ? (30 / glucoseMmolFactor)...(300 / glucoseMmolFactor) : 30...300
    }

    var body: some View {
        Chart {
            ForEach(readings) { r in
                LineMark(x: .value("T", r.date), y: .value("G", y(r.mgdl)))
            }
            .foregroundStyle(Color.primary.opacity(0.4))
            ForEach(readings) { r in
                PointMark(x: .value("T", r.date), y: .value("G", y(r.mgdl)))
                    .foregroundStyle(Formatting.color(for: Formatting.classify(mgdl: r.mgdl, thresholds: store.thresholds)))
            }
        }
        .chartXScale(domain: cutoff...end)
        .chartYScale(domain: domain)
        .chartYAxisLabel(store.displayUnits == .mmol ? "mmol/l" : "mg/dl")
    }
}
