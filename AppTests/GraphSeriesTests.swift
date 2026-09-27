import XCTest
@testable import AAPSClientiOS

/// The graph series are the part of this app that draws *derived* numbers on a medical chart, so they
/// are tested as data, not as pixels: which samples each series produces, and — the case that matters
/// most — that a series the master does not publish reports "no data" instead of zeros.
@MainActor
final class GraphSeriesTests: XCTestCase {
    private func makeStore() async throws -> AppStore {
        let store = AppStore(client: FixtureNightscoutClient(), alarmEngine: makeAlarmEngine())
        try await store.refresh()
        return store
    }

    /// The fixture devicestatus history is dated 2024-06-17, so the window is anchored on the data
    /// rather than on `Date()`.
    private let windowStart = Date(timeIntervalSince1970: 1_718_581_000)
    private let windowEnd = Date(timeIntervalSince1970: 1_718_583_000)

    func test_deviceStatusSeriesReadTheHistoryInWindow() async throws {
        let store = try await makeStore()
        XCTAssertFalse(store.deviceStatusHistory.isEmpty)

        let iob = try XCTUnwrap(GraphSeries.iob.points(store: store, cutoff: windowStart, end: windowEnd))
        XCTAssertFalse(iob.isEmpty)
        let expected = store.deviceStatusHistory
            .filter { $0.date >= windowStart && $0.date <= windowEnd }
            .sorted { $0.date < $1.date }
            .map(\.iob)
        XCTAssertEqual(iob.map(\.value), expected)
        // Ascending, so the charts draw left to right in time.
        XCTAssertEqual(iob.map(\.date), iob.map(\.date).sorted())

        let absIOB = try XCTUnwrap(GraphSeries.absIob.points(store: store, cutoff: windowStart, end: windowEnd))
        XCTAssertEqual(absIOB.map(\.value), iob.map { abs($0.value) })

        let cob = try XCTUnwrap(GraphSeries.cob.points(store: store, cutoff: windowStart, end: windowEnd))
        // Ascending in time: 01:40, 01:45, 01:50, 01:55, 02:00.
        XCTAssertEqual(cob.map(\.value), [0.0, 45.0, 35.0, 22.5, 10.0])
        XCTAssertTrue(cob.contains { $0.value == 0 }, "a zero COB is real data and must be plotted")
    }

    func test_treatmentSeriesOnlyTakeTheirOwnMeasure() async throws {
        let store = try await makeStore()
        let start = Date(timeIntervalSince1970: 1_525_380_000)
        let end = Date(timeIntervalSince1970: 1_525_384_000)

        let insulin = try XCTUnwrap(GraphSeries.insulin.points(store: store, cutoff: start, end: end))
        XCTAssertEqual(insulin.count, 1, "only the Meal Bolus carries insulin in the fixture")
        XCTAssertEqual(insulin.first?.value ?? 0, 2.5, accuracy: 0.001)

        let carbs = try XCTUnwrap(GraphSeries.carbs.points(store: store, cutoff: start, end: end))
        XCTAssertEqual(carbs.count, 2, "Meal Bolus (30 g) and Carb Correction (15 g)")
        XCTAssertEqual(Set(carbs.map(\.value)), Set([30.0, 15.0]))
    }

    func test_basalRateIsAStepFunctionOverTheDeliveredSegments() async throws {
        let store = try await makeStore()
        guard let basal = store.profile?.basal, !basal.isEmpty else {
            return XCTFail("fixture profile has no basal schedule")
        }
        let start = Date(timeIntervalSince1970: 1_525_380_000)
        let end = start.addingTimeInterval(6 * 3600)
        let points = try XCTUnwrap(GraphSeries.basalRate.points(store: store, cutoff: start, end: end))
        let segments = actualBasalSegments(profile: store.profile, tempBasals: [], windowStart: start, windowEnd: end)
        XCTAssertEqual(points.count, segments.count * 2, "two samples per segment: start and end")
        XCTAssertTrue(points.allSatisfy { $0.value >= 0 })
    }

    /// A series the master never published must grey its toggle out, not draw a flat zero line. The
    /// `devicestatus_history` fixture carries no `reason` sentence, so BGI/DEV have nothing to read.
    func test_seriesWithoutDataReportNoDataRatherThanZeros() async throws {
        let store = try await makeStore()
        for series in [GraphSeries.bgi, .deviation, .sensitivity, .dynamicISF, .basalIob, .activityIob] {
            XCTAssertNil(
                series.points(store: store, cutoff: windowStart, end: windowEnd),
                "\(series.shortTitle) has no source in this fixture and must not be plotted"
            )
            XCTAssertFalse(series.hasData(store: store, cutoff: windowStart, end: windowEnd))
        }
        // The ones that do have data must not be swept up in that.
        XCTAssertTrue(GraphSeries.iob.hasData(store: store, cutoff: windowStart, end: windowEnd))
        XCTAssertTrue(GraphSeries.cob.hasData(store: store, cutoff: windowStart, end: windowEnd))
    }

    func test_windowExcludesSamplesOutsideIt() async throws {
        let store = try await makeStore()
        // A one-minute window around the newest fixture record.
        guard let newest = store.deviceStatusHistory.map(\.date).max() else { return XCTFail("no history") }
        let inside = try XCTUnwrap(GraphSeries.iob.points(store: store, cutoff: newest, end: newest))
        XCTAssertEqual(inside.count, 1)
        XCTAssertFalse(
            GraphSeries.iob.hasData(store: store, cutoff: newest.addingTimeInterval(60), end: newest.addingTimeInterval(120)),
            "a window after the newest record must be empty, not a stale carry-over"
        )
    }

    func test_selectionCodecDistinguishesNeverSetFromEmpty() {
        // The fallback is the caller's: Home and the Graphs screen default to different sets.
        let fallback: [GraphSeries] = [.iob, .cob]
        XCTAssertEqual(GraphSelectionCodec.decode("", default: fallback), fallback)
        XCTAssertEqual(GraphSelectionCodec.decode(GraphSelectionCodec.encode([]), default: fallback), [])
        XCTAssertEqual(
            GraphSelectionCodec.decode(GraphSelectionCodec.encode([.cob, .iob]), default: fallback),
            [.cob, .iob]
        )
        // A series removed in a later version is dropped, not rendered as a gap.
        XCTAssertEqual(GraphSelectionCodec.decode("iob,gone", default: fallback), [.iob])
    }

    func test_onlyISFPairsWithSensitivity() {
        // AAPS allows two series per secondary graph; the ISF + ratio pairing is the one where the two
        // measures genuinely share a canvas, and the panel's rescaling assumes exactly that pairing.
        XCTAssertEqual(GraphSeries.dynamicISF.suggestedOverlay, .sensitivity)
        for series in GraphSeries.allCases where series != .dynamicISF {
            XCTAssertNil(series.suggestedOverlay, "\(series.shortTitle) has no overlay")
        }
    }
}
