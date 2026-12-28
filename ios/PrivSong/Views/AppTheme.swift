import SwiftUI
import UIKit

// Shared by the iPhone and Apple TV apps.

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
}

#if os(iOS)
extension Color {
    /// System grouped colors keep their elevated and increased-contrast variants.
    static let musicPageBackground = Color(uiColor: .systemGroupedBackground)
    static let musicCardBackground = Color(uiColor: .secondarySystemGroupedBackground)
}
#endif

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

/// The app's corner radii, so covers and cards round the same way everywhere.
enum CornerRadius {
    /// Page-level cards: the daily banner, song list cards, category tiles, context-menu
    /// previews. The largest covers use the same radius, so a banner and an album cover beside
    /// it match.
    static let card: CGFloat = 22

    /// Covers and symbol tiles round like the 发现 banner: the card radius on anything from about
    /// 80 pt up (playlist and 最近添加 covers, the player), and in proportion below that, so a
    /// 44 pt thumbnail or icon gets 12 pt and stays a rounded square instead of turning round.
    static func artwork(_ edge: CGFloat) -> CGFloat {
        min((edge * 0.27).rounded(), card)
    }

    /// A colored symbol tile (设置 rows, the 主页 categories), rounded like a cover of its size.
    static func iconTile(_ edge: CGFloat) -> CGFloat {
        artwork(edge)
    }
}

/// The pixel sizes covers are asked for. A cover is downloaded and cached once for every size it
/// is asked for, so views share three sizes instead of each picking its own; each size covers
/// the views up to its point size on a 3× screen.
enum ArtworkPixelSize {
    /// Thumbnails up to about 64 pt: song, queue and list rows, the mini player.
    static let thumbnail = 200
    /// Covers and cards up to about 200 pt: the 主页 shelf, 最近添加, the 发现 header.
    static let cover = 600
    /// The player's cover and backdrop, and the headers of album, artist and audiobook pages,
    /// which then share the player's copy.
    static let large = 1000
}

/// The reds used besides `Color.musicRed`, named here once instead of written out as literals on
/// each page.
enum ThemeRed {
    /// `Color.musicRed` in the light appearance, as components, for code that mixes colors itself
    /// (the 发现 header's cover colors).
    static let musicRedComponents = (red: 0.84, green: 0.05, blue: 0.14)

    /// NetEase's red, brighter than the app's: the top of the 云音乐 header and its icon in 设置.
    static let netease = Color(red: 0.93, green: 0.14, blue: 0.24)

    /// The deeper red the 云音乐 header fades through.
    static let neteaseDeep = Color(red: 0.80, green: 0.04, blue: 0.13)

    /// A warm coral beside the app's red in the sign-in page's gradients.
    static let coral = Color(red: 1.0, green: 0.42, blue: 0.34)

    /// The 发现 header before its cover's colors arrive: the red deepening into a dark plum.
    static let heroFallback: [Color] = [
        Color(red: 0.96, green: 0.10, blue: 0.18),
        Color(red: 0.40, green: 0.09, blue: 0.20),
        Color(red: 0.11, green: 0.10, blue: 0.14)
    ]

    /// Behind the note of a cover that hasn't loaded or doesn't exist.
    static let artworkPlaceholder: [Color] = [.musicRed.opacity(0.9), .pink.opacity(0.65), .orange.opacity(0.55)]
}
