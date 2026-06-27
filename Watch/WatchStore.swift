import Foundation
import Combine
import SwiftUI

final class WatchStore: ObservableObject {
    @Published var snapshot: GlucoseSnapshot?
    @Published var config: DisplayConfig

    private let sharedStore: SharedStore
    private var timer: Timer?

    init() {
        let store = SharedStore()
        self.sharedStore = store
        self.config = store.loadConfig()
        self.snapshot = store.loadSnapshot()
        startPolling()
    }

    private func startPolling() {
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    func refresh() {
        snapshot = sharedStore.loadSnapshot()
        config = sharedStore.loadConfig()
    }

    var units: GlucoseUnits { config.units }
    var thresholds: AlarmThresholds { config.thresholds }

    var classification: GlucoseClassification? {
        guard let snap = snapshot else { return nil }
        return Formatting.classify(mgdl: snap.mgdl, thresholds: thresholds)
    }

    var glucoseText: String {
        guard let snap = snapshot else { return "--" }
        return Formatting.format(snap.mgdl, units: units)
    }

    var trendText: String {
        guard let snap = snapshot else { return "" }
        return Formatting.trendSymbol(snap.trend)
    }

    var deltaText: String? {
        guard let snap = snapshot, let delta = snap.delta else { return nil }
        let sign = delta >= 0 ? "+" : ""
        return "\(sign)\(Formatting.format(delta, units: units))"
    }

    var minutesAgo: Int {
        guard let snap = snapshot else { return 0 }
        return max(0, Int(Date().timeIntervalSince(snap.date) / 60))
    }

    var iobText: String? {
        guard let snap = snapshot, let iob = snap.iob else { return nil }
        return String(format: "IOB %.1fU", iob)
    }

    var cobText: String? {
        guard let snap = snapshot, let cob = snap.cob else { return nil }
        return String(format: "COB %.0fg", cob)
    }

    var color: Color {
        switch classification {
        case .urgentLow, .urgentHigh: return .red
        case .low, .high: return .yellow
        case .inRange: return .green
        case .none: return .gray
        }
    }
}
