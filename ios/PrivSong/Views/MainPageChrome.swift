import SwiftUI

/// A main tab page's navigation bar. The large title sits on the same row as the page's toolbar
/// button instead of on a row of its own below it.
struct MainPageToolbar: ViewModifier {
    let title: String

    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            .toolbarTitleDisplayMode(.inlineLarge)
            .background(Color.musicPageBackground)
    }
}

extension View {
    func mainPageToolbar(_ title: String) -> some View {
        modifier(MainPageToolbar(title: title))
    }
}

/// The icon of a main page's toolbar button (设置, 云音乐账号), larger than the default so it
/// fills more of the round button.
struct MainPageToolbarIcon: View {
    let title: String
    let systemImage: String

    var body: some View {
        Label(title, systemImage: systemImage)
            .labelStyle(.iconOnly)
            .font(.system(size: 20, weight: .semibold))
    }
}

/// A page shown as a sheet, laid out like the App Store account sheet: the title on the leading
/// side of the bar, a close button on the trailing side. Pages it opens push inside the sheet
/// with ordinary inline titles.
struct SheetPage<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        NavigationStack {
            content
                .toolbarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Text(title)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .fixedSize()
                            .accessibilityAddTraits(.isHeader)
                    }
                    .sharedBackgroundVisibility(.hidden)

                    ToolbarItem(placement: .topBarTrailing) {
                        Button(role: .close) {
                            dismiss()
                        }
                    }
                }
        }
    }
}

extension View {
    /// For a main page that draws its own header up under the status bar instead of showing a
    /// navigation bar (发现, 云音乐 when signed in): hides the bar. While `isActive` is false the
    /// page keeps the usual large-title bar. The title still names the page for the back button
    /// of the pages it opens.
    func headerPageChrome(title: String, isActive: Bool = true) -> some View {
        navigationTitle(title)
            .toolbarTitleDisplayMode(.inlineLarge)
            // The header supplies the color behind the status bar throughout a navigation pop.
            .scrollEdgeEffectHidden(isActive, for: .top)
            .toolbarBackgroundVisibility(isActive ? .hidden : .automatic, for: .navigationBar)
            .toolbarVisibility(isActive ? .hidden : .automatic, for: .navigationBar)
    }

    /// Makes a small control tappable over at least `minimum` points each way, the touch target
    /// Apple asks for, without moving it or anything around it. A clear frame that size sits
    /// centred behind the control and spills past its edges, so the control keeps its own layout
    /// size and only the tappable area grows. Put it on a button's label: taps on the frame then
    /// count as taps on the button.
    func minimumHitTarget(_ minimum: CGFloat = 44) -> some View {
        background {
            Color.clear
                .frame(minWidth: minimum, minHeight: minimum)
                .contentShape(Rectangle())
        }
    }

    /// Holds the place of a button that `overlayingButton(_:)` lays over the link around it.
    func overlaidButtonPlaceholder() -> some View {
        hidden()
            .anchorPreference(key: OverlaidButtonBoundsKey.self, value: .bounds) { $0 }
    }

    /// Lays `button` over the placeholder inside this view, a link, so a tap on it runs the
    /// button instead of following the link. The button is given the placeholder's size; a
    /// button smaller than a touch target widens its tappable area with `minimumHitTarget()`,
    /// which leaves this size, and so its place, alone.
    func overlayingButton<Overlay: View>(@ViewBuilder _ button: () -> Overlay) -> some View {
        let button = button()
        return overlayPreferenceValue(OverlaidButtonBoundsKey.self) { anchor in
            GeometryReader { proxy in
                if let anchor {
                    let bounds = proxy[anchor]
                    button
                        .frame(width: bounds.width, height: bounds.height)
                        .offset(x: bounds.minX, y: bounds.minY)
                }
            }
        }
    }
}

/// Where the placeholder of an overlaid button sits.
private struct OverlaidButtonBoundsKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

/// A card that presses in a little while it's touched and springs back when let go.
///
/// A card with a button laid over it (see `overlayingButton(_:)`) passes `isPressed` instead:
/// the style then only reports the press, and the card scales the link and its overlaid button
/// together, so the button moves with the card.
struct PressableCardButtonStyle: ButtonStyle {
    /// How far a card presses in.
    static let pressedScale: CGFloat = 0.97

    /// The spring a card presses in and springs back with.
    static var pressAnimation: Animation {
        .spring(response: 0.3, dampingFraction: 0.65)
    }

    private let isPressed: Binding<Bool>?

    init() {
        isPressed = nil
    }

    init(isPressed: Binding<Bool>) {
        self.isPressed = isPressed
    }

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        if let isPressed {
            configuration.label
                .onChange(of: configuration.isPressed) { _, pressed in
                    isPressed.wrappedValue = pressed
                }
                // A card removed mid-press would otherwise come back pressed in.
                .onDisappear {
                    isPressed.wrappedValue = false
                }
        } else {
            configuration.label
                .scaleEffect(configuration.isPressed ? Self.pressedScale : 1)
                .animation(Self.pressAnimation, value: configuration.isPressed)
        }
    }
}

extension ButtonStyle where Self == PressableCardButtonStyle {
    /// A card that presses in a little while it's touched (see `PressableCardButtonStyle`).
    static var pressableCard: PressableCardButtonStyle {
        PressableCardButtonStyle()
    }
}

/// A card that opens a page, with a play button laid over it: the 发现 每日推荐 header and the
/// 云音乐 每日推荐 and 私人雷达 cards. `content` marks the button's place with
/// `overlaidButtonPlaceholder()`; the card presses in with the button on it, so the button moves
/// with the card.
struct PlayableLinkCard<Content: View, PlayButton: View>: View {
    let route: HomeRoute
    let content: Content
    let playButton: PlayButton
    /// Whether the link is held down; the link and its overlaid button scale together.
    @State private var isPressed = false

    init(route: HomeRoute, @ViewBuilder content: () -> Content, @ViewBuilder playButton: () -> PlayButton) {
        self.route = route
        self.content = content()
        self.playButton = playButton()
    }

    var body: some View {
        NavigationLink(value: route) {
            content
        }
        .buttonStyle(PressableCardButtonStyle(isPressed: $isPressed))
        .overlayingButton {
            playButton
        }
        .scaleEffect(isPressed ? PressableCardButtonStyle.pressedScale : 1)
        .animation(PressableCardButtonStyle.pressAnimation, value: isPressed)
    }
}
