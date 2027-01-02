import SwiftUI

@main
struct PrivSongTVApp: App {
    @State private var store = SharedAppEnvironment.shared.store
    @State private var player = SharedAppEnvironment.shared.player
    @State private var topShelf = TopShelfPublisher(store: SharedAppEnvironment.shared.store)
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Artwork has its own disk cache; anything else is asked for again.
        URLCache.shared = URLCache(memoryCapacity: 8 * 1024 * 1024, diskCapacity: 0, diskPath: nil)
        #if DEBUG
        // A UI test starts from the sign-in page, whatever the last one left behind.
        if ProcessInfo.processInfo.environment["PRIVSONG_TEST_SERVER"] != nil,
           ProcessInfo.processInfo.environment["PRIVSONG_TEST_KIND"] != nil {
            SharedAppEnvironment.shared.store.signOut()
            SharedAppEnvironment.shared.store.netease.signOut()
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                TVRootView()
                    .id(store.session?.account.id)
                    .transition(.opacity)
            }
                .animation(.easeInOut(duration: 0.35), value: store.session?.account.id)
                .environment(store)
                .environment(player)
                // No tint: tvOS 26 fills every button without the focus with it, over its label.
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
