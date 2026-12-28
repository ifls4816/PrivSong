import SwiftUI

@main
struct PrivSongTVApp: App {
    @State private var store = SharedAppEnvironment.shared.store
    @State private var player = SharedAppEnvironment.shared.player
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Artwork has its own disk cache; anything else is asked for again.
        URLCache.shared = URLCache(memoryCapacity: 8 * 1024 * 1024, diskCapacity: 0, diskPath: nil)
    }

    var body: some Scene {
        WindowGroup {
            TVRootView()
                .id(store.session?.account.id)
                .environment(store)
                .environment(player)
                .tint(.musicRed)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                store.refreshIfStale()
            case .background:
                player.savePlaybackStateNow()
                store.flushAudiobookProgress()
            default:
                break
            }
        }
    }
}
