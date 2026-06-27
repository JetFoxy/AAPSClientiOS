import SwiftUI

@main
struct AAPSWatchApp: App {
    @StateObject private var store = WatchStore()

    var body: some Scene {
        WindowGroup {
            ContentView(store: store)
        }
    }
}
