import SwiftUI
import UIKit

@main
struct PrivSongApp: App {
    @State private var store = SharedAppEnvironment.shared.store
    @State private var player = SharedAppEnvironment.shared.player
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Artwork has its own disk cache (and its own URLSession that bypasses this one), and the
        // library is kept in its own snapshot, so the shared HTTP cache stays in memory only.
        // Writing it to disk just duplicated data that was already stored elsewhere.
        URLCache.shared = URLCache(
            memoryCapacity: 8 * 1024 * 1024,
            diskCapacity: 0,
            diskPath: nil
        )
        // One-time cleanup of the up-to-64 MB the earlier disk-backed cache left behind.
        let purgedKey = "SharedURLCacheDiskPurged"
        if !UserDefaults.standard.bool(forKey: purgedKey) {
            URLCache.shared.removeAllCachedResponses()
            UserDefaults.standard.set(true, forKey: purgedKey)
        }
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .id(store.session?.account.id)
                .environment(store)
                .environment(player)
                .tint(.musicRed)
                .background { WindowRefreshRatePreference().allowsHitTesting(false) }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                // Back from the background, possibly on another day: 每日推荐 moves on, and a
                // library cache that has grown old is refreshed.
                store.refreshIfStale()
            case .background:
                // Writes are batched while active; persist what's pending before the app may be suspended.
                player.savePlaybackStateNow()
                store.flushAudiobookProgress()
            default:
                break
            }
        }
    }
}

extension CAFrameRateRange {
    static let appPreferred = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
}

private struct WindowRefreshRatePreference: UIViewRepresentable {
    final class Anchor: UIView {
        private var updateLink: UIUpdateLink?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            updateLink?.isEnabled = false
            updateLink = window?.windowScene.map { UIUpdateLink(windowScene: $0) }
            updateLink?.preferredFrameRateRange = .appPreferred
            // A passive link expresses the preference without waking a static screen.
            updateLink?.isEnabled = true
        }
    }

    func makeUIView(context: Context) -> Anchor { Anchor() }
    func updateUIView(_ uiView: Anchor, context: Context) {}
}

@MainActor
final class SharedAppEnvironment {
    static let shared = SharedAppEnvironment()

    let store: AppStore
    let player: PlayerController

    private init() {
        store = AppStore()
        player = PlayerController()
        // The only place the store gets its player; the app scene and CarPlay share both.
        store.player = player
    }
}

extension Color {
    static let musicRed = Color(uiColor: .musicRed)
    /// System grouped colors keep their elevated and increased-contrast variants.
    static let musicPageBackground = Color(uiColor: .systemGroupedBackground)
    static let musicCardBackground = Color(uiColor: .secondarySystemGroupedBackground)
}

extension UIColor {
    /// The app's red, tuned per appearance so small text on it meets the 4.5:1 contrast
    /// guideline, with stronger variants when Increase Contrast is on.
    static let musicRed = UIColor { traits in
        let isDark = traits.userInterfaceStyle == .dark
        let isHighContrast = traits.accessibilityContrast == .high
        switch (isDark, isHighContrast) {
        case (false, false):
            return UIColor(red: 0.84, green: 0.05, blue: 0.14, alpha: 1)
        case (false, true):
            return UIColor(red: 0.70, green: 0.02, blue: 0.10, alpha: 1)
        case (true, false):
            return UIColor(red: 1.0, green: 0.27, blue: 0.33, alpha: 1)
        case (true, true):
            return UIColor(red: 1.0, green: 0.45, blue: 0.49, alpha: 1)
        }
    }
}
