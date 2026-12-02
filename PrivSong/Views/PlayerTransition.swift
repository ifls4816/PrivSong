import SwiftUI
import UIKit

/// The system hosts the bottom accessory separately from the tab content. Measure the
/// accessory in its window so both ends of the transition use the same coordinates.
struct MiniPlayerFrames {
    let bar: CGRect
    let artwork: CGRect
    let titles: CGRect
    let windowSize: CGSize
}

@MainActor
final class MiniPlayerSources {
    fileprivate let views = NSHashTable<MiniPlayerSourceView>.weakObjects()
    private weak var selected: MiniPlayerSourceView?
    private var openingFrames: MiniPlayerFrames?

    func select(_ id: Namespace.ID) {
        selected = views.allObjects.first { $0.sourceID == id }
        // Keep the tapped position if the system replaces the accessory during navigation.
        openingFrames = selected?.frames
    }

    func frames() -> MiniPlayerFrames? {
        selected?.frames ?? views.allObjects.lazy.compactMap { $0.frames }.first ?? openingFrames
    }
}

final class MiniPlayerSourceView: UIView {
    var sourceID: Namespace.ID?
    var artwork = CGRect.zero
    var titles = CGRect.zero

    var frames: MiniPlayerFrames? {
        guard let window, !bounds.isEmpty, !artwork.isEmpty, !titles.isEmpty else { return nil }
        var ancestor: UIView? = self
        while let view = ancestor {
            guard !view.isHidden, view.alpha > 0.01 else { return nil }
            ancestor = view.superview
        }
        let bar = convert(bounds, to: window)
        guard window.bounds.intersects(bar) else { return nil }
        return MiniPlayerFrames(
            bar: bar, artwork: convert(artwork, to: window), titles: convert(titles, to: window),
            windowSize: window.bounds.size
        )
    }
}

struct MiniPlayerSource: UIViewRepresentable {
    let sources: MiniPlayerSources
    let id: Namespace.ID
    let artwork: CGRect
    let titles: CGRect

    func makeUIView(context: Context) -> MiniPlayerSourceView {
        let view = MiniPlayerSourceView()
        view.isUserInteractionEnabled = false
        sources.views.add(view)
        return view
    }

    func updateUIView(_ uiView: MiniPlayerSourceView, context: Context) {
        uiView.sourceID = id
        uiView.artwork = artwork
        uiView.titles = titles
    }
}

enum PlayerPull {
    static func startsDismissal(_ translation: CGSize) -> Bool {
        translation.height > abs(translation.width)
    }

    static func expansion(from start: CGFloat = 1, distance: CGFloat, height: CGFloat) -> CGFloat {
        min(1, max(0, start - max(distance, 0) / max(height * 0.68, 1)))
    }

    static func shouldDismiss(from start: CGFloat = 1, distance: CGFloat, velocity: CGFloat, height: CGFloat) -> Bool {
        distance > 6 && (expansion(from: start, distance: distance, height: height) <= start * 0.59 || velocity > 550)
    }
}

private func smoothStep(_ progress: CGFloat) -> CGFloat {
    let p = min(max(progress, 0), 1)
    return p * p * (3 - 2 * p)
}

/// One progress value drives every layer. A drag can stop the display link and continue
/// from its last frame without an opening spring still contributing to the next frame.
@MainActor @Observable
final class PlayerPresentationProgress {
    // Match the quick pickup of the player spring, but arrive at full size with zero velocity.
    static let openingCurve = UnitCurve.bezier(
        startControlPoint: UnitPoint(x: 0.16, y: 0),
        endControlPoint: UnitPoint(x: 0.21, y: 1)
    )

    private(set) var visible: CGFloat = 0
    @ObservationIgnored private var displayLink: CADisplayLink?
    @ObservationIgnored private var tick: ((CFTimeInterval) -> Void)?

    func animate(to target: CGFloat, duration: TimeInterval, curve: UnitCurve, completion: @escaping () -> Void) {
        stop()
        let start = visible
        guard start != target else { completion(); return }
        let began = CACurrentMediaTime()
        tick = { [weak self] time in
            guard let self else { return }
            let elapsed = max(0, time - began)
            if elapsed >= duration {
                // Give SwiftUI a frame to draw the full panel before the completion changes
                // the window appearance. A drag in between still cancels that completion.
                if visible != target {
                    visible = target
                    if target == 1 { return }
                }
                stop()
                completion()
                return
            }
            let amount = curve.value(at: elapsed / duration)
            visible = start + (target - start) * min(max(amount, 0), 1)
        }
        let link = CADisplayLink(target: self, selector: #selector(advance(_:)))
        displayLink = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func advance(_ link: CADisplayLink) {
        tick?(link.targetTimestamp)
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        tick = nil
    }

    func track(_ progress: CGFloat) {
        stop()
        visible = progress
    }
}

/// Resolve the same semantic label at both ends, including its secondary opacity and contrast.
struct PlayerTitleInk: Animatable {
    let label: Color
    let sourceScheme: ColorScheme
    var progress: CGFloat
    @Environment(\.self) var environment

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    private var blend: CGFloat { smoothStep((progress - 0.20) / 0.58) }

    func color(in page: EnvironmentValues) -> Color {
        var bar = page
        bar.colorScheme = sourceScheme
        let start = Color(label.resolve(in: bar))
        let end = Color(label.resolve(in: page))
        // Complete the color handoff on the glass before the real mini label takes over.
        return start.mix(with: end, by: Double(blend))
    }
}

extension PlayerTitleInk: ViewModifier {
    func body(content: Content) -> some View {
        // Light and dark ink pass through the same gray as the glass. Define the glyph
        // edges just through that crossing, including when the user holds the drag still.
        let edge = sourceScheme == environment.colorScheme ? 0 : 4 * blend * (1 - blend)
        return content.foregroundStyle(color(in: environment))
            .shadow(color: .black.opacity(0.75 * Double(edge)), radius: 0.7, y: 0.6)
    }
}

/// Blend each layer over its own portion of the movement.
struct PlayerSurfaceFade: Animatable {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
}

extension PlayerSurfaceFade: ViewModifier {
    func body(content: Content) -> some View {
        content.opacity(Double(smoothStep(progress)))
    }
}

/// Controls appear in the second half of the expansion. Interpolating the progress also
/// runs that timing backwards on dismissal and keeps it tied to an interactive drag.
struct PlayerControlsReveal: Animatable {
    var start: CGFloat = 0.43
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
}

extension PlayerControlsReveal: ViewModifier {
    func body(content: Content) -> some View {
        let amount = smoothStep((progress - start) / (1 - start))
        content.opacity(Double(amount)).offset(y: 12 * (1 - amount))
    }
}

struct PlayerPanelMask: Animatable {
    let source: CGRect
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func panel(in rect: CGRect) -> CGRect {
        let p = min(max(progress, 0), 1)
        return CGRect(
            x: source.minX + (rect.minX - source.minX) * p,
            y: source.minY + (rect.minY - source.minY) * p,
            width: source.width + (rect.width - source.width) * p,
            height: source.height + (rect.height - source.height) * p
        )
    }
}

extension PlayerPanelMask: View {
    var body: some View {
        GeometryReader { proxy in
            let screen = CGRect(origin: .zero, size: proxy.size)
            let panel = panel(in: screen)
            // Keep the floating panel rounded. At the window edge the system supplies each
            // corner, including square corners on rectangular windows.
            let gap = max(panel.minY, screen.maxY - panel.maxY)
            let minimum = min(source.height * (1 + progress) / 2, max(0, gap))
            ConcentricRectangle(corners: .concentric(minimum: .fixed(minimum)))
                .frame(width: panel.width, height: panel.height)
                .position(x: panel.midX, y: panel.midY)
        }
    }
}
