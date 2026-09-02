import Foundation
import Combine
import SwiftUI

final class WatchStore: NSObject, ObservableObject {
    @Published private(set) var snapshot: GlucoseSnapshot?
    @Published private(set) var config: DisplayConfig

    // The watch is its own device — there is no App Group container shared with the phone here,
    // this is just a local cache (backed by `.standard`, not the App Group suite) so the last
    // known reading survives a relaunch until WatchConnectivity delivers a fresh one.
    private let cache: SharedStore
    // Fresh data arrives push-style via WatchConnectivityBridge, not on a cadence — this timer only
    // ticks the UI (`minutesAgo` / stale warning) forward between pushes.
    private var uiTickTimer: Timer?

    override init() {
        let store = SharedStore(defaults: .standard)
        self.cache = store
        self.config = store.loadConfig()
        self.snapshot = store.loadSnapshot()
        super.init()
        WatchConnectivityBridge.shared.onUpdate = { [weak self] snapshot, config in
            self?.apply(snapshot: snapshot, config: config)
        }
        startUiTick()
    }

    private func apply(snapshot: GlucoseSnapshot, config: DisplayConfig) {
        self.snapshot = snapshot
        self.config = config
        cache.saveSnapshot(snapshot)
        cache.saveConfig(config)
    }

    private func startUiTick() {
        uiTickTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.objectWillChange.send()
        }
        RunLoop.main.add(uiTickTimer!, forMode: .common)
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
