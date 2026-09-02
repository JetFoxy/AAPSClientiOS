import SwiftUI

struct ContentView: View {
    @ObservedObject var store: WatchStore

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                glucoseCard
                infoRow
                if store.minutesAgo > 5 {
                    staleWarning
                }
            }
            .padding(.horizontal, 4)
        }
        .navigationTitle("AAPS")
        .onAppear { store.refresh() }
    }

    private var glucoseCard: some View {
        VStack(spacing: 4) {
            HStack(alignment: .top) {
                Text(store.glucoseText)
                    .font(.system(size: 44, weight: .bold, design: .rounded))
                    .foregroundColor(store.color)
                Text(store.trendText)
                    .font(.system(size: 28))
                    .padding(.top, 6)
            }
            if let delta = store.deltaText {
                Text(delta)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(store.color.opacity(0.15))
        .cornerRadius(12)
    }

    private var infoRow: some View {
        HStack(spacing: 12) {
            if let iob = store.iobText {
                Label(iob, systemImage: "syringe")
                    .font(.caption2)
            }
            if let cob = store.cobText {
                Label(cob, systemImage: "takeoutbag.and.cup.and.straw")
                    .font(.caption2)
            }
        }
        .foregroundColor(.secondary)
    }

    private var staleWarning: some View {
        HStack(spacing: 4) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption2)
            Text("\(store.minutesAgo)m ago")
                .font(.caption2)
        }
        .foregroundColor(.orange)
    }
}
