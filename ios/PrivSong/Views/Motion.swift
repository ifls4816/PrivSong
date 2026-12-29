import SwiftUI
import UIKit

// Animated pieces that the iOS app and the Apple TV app both draw.

extension EnvironmentValues {
    /// True while the full player covers the tabs completely. The tabs stay live under it (it's an
    /// overlay, and hiding them would break the mini player's measurements), so animations in them
    /// pause on this and pick up again as soon as the player starts to move off.
    @Entry var isCoveredByPlayer = false
}

/// The play button's glyph, which gives way to a loading indicator only once playback has been waiting
/// for a moment. A seek, a tap on a lyric line and the start of a track each buffer for a fraction
/// of a second; swapping the glyph out and back for that flickered on every tap. Shared by the
/// mini player and the player pages.
struct PlayButtonLabel<Glyph: View, Spinner: View>: View {
    private static var loadingDelay: Duration { .milliseconds(400) }

    @State private var hasWaitedLongEnough = false
    let isLoading: Bool
    let loadingAnimation: Animation?
    let glyph: Glyph
    let spinner: Spinner

    init(
        isLoading: Bool,
        loadingAnimation: Animation? = nil,
        @ViewBuilder glyph: () -> Glyph,
        @ViewBuilder spinner: () -> Spinner
    ) {
        self.isLoading = isLoading
        self.loadingAnimation = loadingAnimation
        self.glyph = glyph()
        self.spinner = spinner()
    }

    var body: some View {
        let showsLoading = isLoading && hasWaitedLongEnough

        ZStack {
            if showsLoading {
                spinner
            } else {
                glyph
            }
        }
        .animation(loadingAnimation, value: showsLoading)
        .task(id: isLoading) {
            hasWaitedLongEnough = false
            guard isLoading else { return }
            try? await Task.sleep(for: Self.loadingDelay)
            guard !Task.isCancelled else { return }
            hasWaitedLongEnough = true
        }
    }
}

struct PlaybackLoadingWave: View {
    @State private var startDate = Date()

    let reduceMotion: Bool

    private let barHeights: [CGFloat] = [21, 32, 25]
    private let cycleDuration: TimeInterval = 1.24
    private let barStagger: TimeInterval = 0.24

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(startDate))

            HStack(spacing: 5) {
                ForEach(barHeights.indices, id: \.self) { index in
                    Capsule()
                        .fill(.primary.opacity(index == 1 ? 1 : 0.7))
                        .frame(width: 6, height: barHeights[index])
                        .scaleEffect(x: 1, y: barScale(at: elapsed + Double(index) * barStagger))
                }
            }
        }
    }

    private func barScale(at elapsed: TimeInterval) -> CGFloat {
        guard !reduceMotion else { return 1 }
        let progress = elapsed.truncatingRemainder(dividingBy: cycleDuration) / cycleDuration
        let riseAndFall = 1 - abs(2 * progress - 1)
        let easedProgress = UnitCurve.easeInOut.value(at: riseAndFall)
        return CGFloat(0.45 + 0.55 * easedProgress)
    }
}

/// The player's backdrop: the cover, blurred to a vivid wash of its colors and dimmed toward the
/// bottom, so the white controls read on any cover. A new song's cover fades in over the last
/// one once it has loaded, instead of cutting to it.
struct PlayerPageBackground: View {
    let imageURL: AuthenticatedURL?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: ShownCover?

    private struct ShownCover {
        let url: AuthenticatedURL
        let image: UIImage
    }

    init(imageURL: AuthenticatedURL?) {
        self.imageURL = imageURL
        // A cover already in memory shows at once, without fading in.
        _shown = State(initialValue: imageURL.flatMap { url in
            ArtworkLoader.shared.cachedImage(for: url, allowsFallback: true).map { ShownCover(url: url, image: $0) }
        })
    }

    var body: some View {
        ZStack {
            // Behind the cover while it loads, and for songs without one.
            LinearGradient(
                colors: [Color(white: 0.2), Color(white: 0.06)],
                startPoint: .top,
                endPoint: .bottom
            )

            ZStack {
                if let shown {
                    Color.clear
                        .overlay {
                            Image(uiImage: shown.image)
                                .resizable()
                                .scaledToFill()
                        }
                        .clipped()
                        .id(shown.url)
                        .transition(.opacity)
                }
            }
            .scaleEffect(1.4)
            .blur(radius: 60, opaque: true)
            .saturation(1.6)

            LinearGradient(
                colors: [.black.opacity(0.12), .black.opacity(0.48)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        // Flattened into one layer, so the blur isn't worked out again while the controls and
        // lyrics animate above it.
        .drawingGroup()
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .task(id: imageURL) {
            await show(imageURL)
        }
    }

    private func show(_ url: AuthenticatedURL?) async {
        let fade: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.6)
        guard let url else {
            withAnimation(fade) { shown = nil }
            return
        }
        guard shown?.url != url else { return }
        guard let image = await ArtworkLoader.shared.image(for: url), !Task.isCancelled else { return }
        // The page's first cover (not yet in memory when the page opened, so read from disk)
        // appears at once: fading it in from the empty backdrop looked like a black page slowly
        // taking on colour. A new song's cover fades in over the one before.
        withAnimation(shown == nil ? nil : fade) {
            shown = ShownCover(url: url, image: image)
        }
    }
}

/// Covers the artwork of the song that's playing: a light scrim under four bars that rise and
/// fall while it plays and settle into short even pills when it pauses.
struct NowPlayingArtworkMarker: View {
    let isPlaying: Bool
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.black.opacity(0.36))
            .overlay {
                NowPlayingBars(isPlaying: isPlaying, isAnimated: !reduceMotion)
            }
            // The row says it's playing through its selected trait.
            .accessibilityHidden(true)
    }
}

/// The level meter on the playing song's artwork. Each bar mixes two slow waves of its own, so
/// the four never move in step and the motion doesn't read as a loop.
struct NowPlayingBars: View {
    let isPlaying: Bool
    /// Off under Reduce Motion: the bars hold still at uneven heights while playing.
    let isAnimated: Bool
    var color = Color.white
    /// The full player hides the bars completely, but the tabs under it stay live.
    @Environment(\.isCoveredByPlayer) private var isCoveredByPlayer

    private static let height: CGFloat = 16
    /// Each bar's speed (radians per second) and phase.
    private static let waves: [(speed: Double, phase: Double)] = [(5.2, 0.0), (6.9, 1.9), (4.4, 3.5), (6.1, 0.9)]
    private static let stillLevels: [CGFloat] = [0.45, 0.85, 0.6, 0.35]
    private static let pausedLevel: CGFloat = 0.2

    var body: some View {
        // 30 updates a second is plenty for bars 16 points tall; this sets only how often they
        // redraw, not the screen's rate. Paused while the full player covers them.
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !(isPlaying && isAnimated) || isCoveredByPlayer)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2.5) {
                ForEach(Self.waves.indices, id: \.self) { index in
                    Capsule()
                        .fill(color)
                        .frame(width: 3, height: Self.height * level(of: index, at: time))
                }
            }
            .frame(height: Self.height, alignment: .bottom)
            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        }
        // Eases between the moving bars and the paused pills; frame-to-frame motion is unanimated.
        .animation(.smooth(duration: 0.35), value: isPlaying)
    }

    private func level(of index: Int, at time: TimeInterval) -> CGFloat {
        guard isPlaying else { return Self.pausedLevel }
        guard isAnimated else { return Self.stillLevels[index] }
        let wave = Self.waves[index]
        let mixed = 0.65 * sin(time * wave.speed + wave.phase) + 0.35 * sin(time * wave.speed * 1.7 + wave.phase * 2)
        return 0.28 + 0.72 * CGFloat((mixed + 1) / 2)
    }
}

/// A placeholder shape while content loads. Its highlight is its share of the one band of light
/// that `skeletonShimmer()` sweeps across the screen (see `SkeletonShimmer`), so a skeleton has to
/// sit inside a view with that modifier to shimmer; outside one, and with Reduce Motion, it stays
/// still.
struct SkeletonBlock: View {
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.skeletonShimmerTime) private var shimmerTime

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        shape
            .fill(Color.secondary.opacity(0.13))
            .overlay {
                if let shimmerTime {
                    LinearGradient(
                        colors: [
                            .clear,
                            // A white sweep that reads well on light cards is glaring on dark ones.
                            Color.white.opacity(colorScheme == .dark ? 0.08 : 0.34),
                            .clear
                        ],
                        startPoint: SkeletonShimmer.gradientStart,
                        endPoint: SkeletonShimmer.gradientEnd
                    )
                    // The same band on every block, whatever its size: stretched past the block's
                    // top and bottom so the lean leaves no gaps there.
                    .frame(width: SkeletonShimmer.bandWidth)
                    .scaleEffect(x: 1, y: SkeletonShimmer.bandStretch)
                    .rotationEffect(SkeletonShimmer.tilt)
                    // Moved to where the band is on screen at this moment, measured without a
                    // GeometryReader for each block.
                    .visualEffect { effect, proxy in
                        effect.offset(x: SkeletonShimmer.bandOffset(at: shimmerTime, from: proxy.frame(in: .global)))
                    }
                }
            }
            .clipShape(shape)
            .accessibilityHidden(true)
    }
}

/// The skeleton's shimmer: one band of light sweeping left to right across the screen, of which
/// every `SkeletonBlock` draws the part that falls on it. Where the band is comes from the clock
/// and from where the block is on screen, not from an animation of each block's own, so every
/// block on screen shows the same band at the same speed, however wide the block and whenever it
/// appeared. (Each block once ran its own sweep across its own width, so a small tag crawled
/// while a wide bar raced, and they never lined up.)
enum SkeletonShimmer {
    #if os(tvOS)
    /// The phone's, for a screen of 1920 points.
    static let speed: CGFloat = 1300
    static let spacing: CGFloat = 2400
    static let bandWidth: CGFloat = 340
    /// Soft on both sides: at this size a band with edges looks like a pane of glass.
    static let gradientStart = UnitPoint.leading
    static let gradientEnd = UnitPoint.trailing
    #else
    /// How fast the band crosses the screen, in points a second.
    static let speed: CGFloat = 360
    /// The distance from one band to the next. Wider than a phone, so a band crosses on its own
    /// with a short pause before the next; a wider screen has two on it at once.
    static let spacing: CGFloat = 600
    static let bandWidth: CGFloat = 96
    static let gradientStart = UnitPoint.top
    static let gradientEnd = UnitPoint.bottom
    #endif
    /// How far the band leans, its top ahead of its foot.
    static let tilt = Angle.degrees(18)
    /// How much taller than its block the band is drawn, so that leaning it leaves no gaps.
    static let bandStretch: CGFloat = 2.4
    /// A soft sweep doesn't need the clock to tick more often than this.
    static let tickInterval: TimeInterval = 1.0 / 60

    /// How much further right the band's top runs for each point up the screen.
    private static let lean = CGFloat(tan(tilt.radians))

    /// Where the nearest band is at `time`, as an offset from the centre of a block whose frame
    /// on screen is `frame`.
    static func bandOffset(at time: TimeInterval, from frame: CGRect) -> CGFloat {
        let period = Double(spacing / speed)
        let travelled = CGFloat(time.truncatingRemainder(dividingBy: period)) * speed
        // Higher up the screen, the leaning band is further along.
        var offset = (travelled - frame.midX - frame.midY * lean).truncatingRemainder(dividingBy: spacing)
        // The nearest band: within half the spacing either side. The bands either side are
        // then too far off for any block to show.
        if offset < -spacing / 2 {
            offset += spacing
        } else if offset >= spacing / 2 {
            offset -= spacing
        }
        return offset
    }
}

extension EnvironmentValues {
    /// The clock the skeleton shimmer runs on, set by `skeletonShimmer()`; nil while it isn't
    /// running.
    @Entry var skeletonShimmerTime: TimeInterval? = nil
}

extension View {
    /// Runs the shimmer of the skeleton blocks inside: one clock for all of them, which only ticks
    /// while `isActive` and stops with Reduce Motion, leaving the blocks still. Every skeleton's
    /// clock reads the same time, so separate skeletons on one screen shimmer as one.
    func skeletonShimmer(isActive: Bool = true) -> some View {
        modifier(SkeletonShimmerClock(isActive: isActive))
    }
}

private struct SkeletonShimmerClock: ViewModifier {
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var runs: Bool {
        isActive && !reduceMotion
    }

    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval: SkeletonShimmer.tickInterval, paused: !runs)) { context in
            content
                .environment(\.skeletonShimmerTime, runs ? context.date.timeIntervalSinceReferenceDate : nil)
        }
    }
}
