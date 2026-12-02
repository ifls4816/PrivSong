import SwiftUI
import UIKit

/// The bottom accessory and the full-screen player have separate hosting views. Measure the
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
        // Capture on the tap. UIKit may detach the presenting view once the cover is up.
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
    static func expansion(distance: CGFloat, height: CGFloat) -> CGFloat {
        1 - min(max(distance / max(height * 0.68, 1), 0), 1)
    }

    static func shouldDismiss(distance: CGFloat, velocity: CGFloat, height: CGFloat) -> Bool {
        expansion(distance: distance, height: height) < 0.59 || (distance > 6 && velocity > 550)
    }
}

/// Briefly blend with the real mini player at the handoff, including its system glass and
/// transport buttons. Reduce Motion crossfades the whole presentation in place instead.
struct PlayerSurfaceFade: Animatable {
    var progress: CGFloat
    let crossfade: Bool
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
}

extension PlayerSurfaceFade: ViewModifier {
    func body(content: Content) -> some View {
        content.opacity(Double(min(max(progress / (crossfade ? 1 : 0.10), 0), 1)))
    }
}

/// Controls appear in the second half of the expansion. Interpolating the progress also
/// runs that timing backwards on dismissal and keeps it tied to an interactive drag.
struct PlayerControlsReveal: Animatable {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
}

extension PlayerControlsReveal: ViewModifier {
    func body(content: Content) -> some View {
        let amount = min(max((progress - 0.43) / 0.57, 0), 1)
        content.opacity(Double(amount)).offset(y: 12 * (1 - amount))
    }
}

struct PlayerPanelMask: Shape {
    let source: CGRect
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let p = min(max(progress, 0), 1)
        let panel = CGRect(
            x: source.minX + (rect.minX - source.minX) * p,
            y: source.minY + (rect.minY - source.minY) * p,
            width: source.width + (rect.width - source.width) * p,
            height: source.height + (rect.height - source.height) * p
        )
        return RoundedRectangle(cornerRadius: source.height / 2 * (1 - p), style: .continuous).path(in: panel)
    }
}
