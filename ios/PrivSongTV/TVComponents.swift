import SwiftUI

/// Sizes for a 1920×1080 pt screen seen from across the room.
enum TVLayout {
    static let card: CGFloat = 260
    /// Six cards fill the 1760 pt between the screen's margins.
    static let cardSpacing: CGFloat = 40
    static let grid = [GridItem(.adaptive(minimum: card, maximum: card), spacing: cardSpacing, alignment: .top)]
}

/// Stands in for a cover on a card that leads to a list rather than being one thing.
struct TVCardBadge {
    enum Content {
        case text(String)
        case symbol(String)
    }

    let content: Content
    let colors: [Color]
}

/// Cover art over a title and a line of detail. The cover lifts when it has the focus.
struct TVCardLabel: View {
    let title: String
    let detail: String
    let artwork: AuthenticatedURL?
    var isRound = false
    var badge: TVCardBadge?

    var body: some View {
        VStack(alignment: isRound ? .center : .leading, spacing: 10) {
            cover
                .frame(width: TVLayout.card, height: TVLayout.card)
                .hoverEffect(.highlight)
            VStack(alignment: isRound ? .center : .leading, spacing: 2) {
                Text(title).font(.callout.weight(.medium)).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.top, 12)
        }
        .frame(width: TVLayout.card)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var cover: some View {
        if let badge {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(LinearGradient(colors: badge.colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    Group {
                        switch badge.content {
                        case .text(let text): Text(text)
                        case .symbol(let name): Image(systemName: name)
                        }
                    }
                    .font(.system(size: 104, weight: .bold))
                    .foregroundStyle(.white)
                }
                .accessibilityHidden(true)
        } else {
            ArtworkView(url: artwork, cornerRadius: isRound ? TVLayout.card / 2 : 14)
        }
    }
}

extension View {
    /// For the button or link around a `TVCardLabel`: the cover alone lifts, in its own shape.
    func tvCard(isRound: Bool = false) -> some View {
        buttonStyle(.borderless).buttonBorderShape(isRound ? .circle : .roundedRectangle(radius: 14))
    }
}

/// Every button that stands on a ground of its own, which is plain color. The system's blurs what is behind it, and
/// where there is nothing, as in the picture tvOS keeps of an app that isn't on screen, it's a bright block.
struct TVFilledButtonStyle: ButtonStyle {
    enum Form { case tile, capsule, circle }

    let form: Form

    func makeBody(configuration: Configuration) -> some View {
        Filled(form: form, configuration: configuration)
    }

    private struct Filled: View {
        @Environment(\.isFocused) private var isFocused
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var colorScheme
        let form: Form
        let configuration: Configuration

        private var ground: Color {
            if isFocused { return .white }
            return colorScheme == .dark ? .white.opacity(0.12) : .black.opacity(0.08)
        }

        private var shape: AnyShape {
            switch form {
            case .tile: AnyShape(.rect(cornerRadius: 24, style: .continuous))
            case .capsule: AnyShape(.capsule)
            case .circle: AnyShape(.circle)
            }
        }

        /// A small button grows by more of its size, to stand out as much.
        private var focusedScale: CGFloat { form == .circle ? 1.14 : form == .capsule ? 1.08 : 1.06 }

        var body: some View {
            Group {
                switch form {
                case .tile: configuration.label.padding(.horizontal, 36).padding(.vertical, 28)
                case .capsule: configuration.label.lineLimit(1).padding(.horizontal, 34).frame(minHeight: 66)
                case .circle: configuration.label.frame(minWidth: 66, minHeight: 66)
                }
            }
            .foregroundStyle(isFocused ? .black : .primary)
            .background(ground, in: shape)
            .opacity(isEnabled ? 1 : 0.4)
            .shadow(color: .black.opacity(isFocused ? 0.3 : 0), radius: 20, y: 12)
            .scaleEffect(configuration.isPressed ? 1 : isFocused ? focusedScale : 1)
            .animation(.easeOut(duration: 0.18), value: isFocused)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}

extension ButtonStyle where Self == TVFilledButtonStyle {
    static var tvTile: Self { Self(form: .tile) }
    static var tvCapsule: Self { Self(form: .capsule) }
    static var tvCircle: Self { Self(form: .circle) }
}

/// A titled row of cards that scrolls sideways.
struct TVShelf<Content: View>: View {
    let title: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let title { Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader) }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: TVLayout.cardSpacing) { content }
                    .padding(.vertical, 20)
            }
            .scrollClipDisabled()
            .scrollIndicators(.hidden)
        }
        .focusSection()
    }
}

/// The first of `songs` as cards; the queue gets them all.
struct TVSongShelf: View {
    let title: String?
    let songs: [AudioItem]

    var body: some View {
        TVShelf(title: title) {
            ForEach(songs.prefix(30)) { TVSongCard(song: $0, songs: songs) }
        }
    }
}

struct TVSongCard: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openPlayer) private var openPlayer
    let song: AudioItem
    let songs: [AudioItem]

    var body: some View {
        Button {
            store.play(song: song, in: songs)
            openPlayer()
        } label: {
            TVCardLabel(title: song.name, detail: song.artistLine, artwork: store.imageURL(for: song))
        }
        .tvCard()
        .contextMenu { TVSongMenu(song: song) }
    }
}

struct TVSongRow: View {
    @Environment(AppStore.self) private var store
    @Environment(PlayerController.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let song: AudioItem
    var number: Int?
    var detail: String?
    /// A VIP song the library has no copy of.
    var isUnavailable = false
    /// Played from the library in place of a VIP song.
    var showsLibraryTag = false
    let action: () -> Void

    private var isMissing: Bool { song.isMissing == true }

    var body: some View {
        let isCurrent = player.currentSong?.id == song.id
        Button(action: action) {
            HStack(spacing: 24) {
                if let number {
                    ZStack(alignment: .trailing) {
                        if isCurrent {
                            NowPlayingBars(isPlaying: player.isPlaying, isAnimated: !reduceMotion, color: .musicRed).scaleEffect(1.6, anchor: .trailing)
                        } else {
                            Text("\(number)").monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 56, alignment: .trailing)
                } else {
                    ArtworkView(url: store.imageURL(for: song, size: ArtworkPixelSize.thumbnail), cornerRadius: 8)
                        .overlay {
                            if isCurrent {
                                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.black.opacity(0.4))
                                    .overlay { NowPlayingBars(isPlaying: player.isPlaying, isAnimated: !reduceMotion).scaleEffect(1.8) }
                                    .transition(.opacity)
                            }
                        }
                        .frame(width: 72, height: 72)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.name).lineLimit(1).fontWeight(isCurrent ? .semibold : .regular)
                    Text(detail ?? song.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 24)
                if isUnavailable || isMissing || showsLibraryTag {
                    Text(isMissing ? "文件不可用" : isUnavailable ? "VIP" : "资料库").font(.caption2).foregroundStyle(.secondary)
                }
                if store.isFavorite(song) {
                    Image(systemName: "star.fill").foregroundStyle(Color.musicRed).accessibilityLabel("喜欢")
                }
                Text(song.duration.playbackClockText).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .disabled(isUnavailable || isMissing)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .animation(.easeInOut(duration: 0.3), value: isCurrent)
        .contextMenu { TVSongMenu(song: song) }
    }
}

/// Shown by holding the clickpad on a song.
struct TVSongMenu: View {
    @Environment(AppStore.self) private var store
    let song: AudioItem

    var body: some View {
        Button("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward") { store.playNext(song) }
        Button("添加到队尾", systemImage: "text.append") { store.addToQueueEnd(song) }
        Button(store.isFavorite(song) ? "取消喜欢" : "喜欢", systemImage: store.isFavorite(song) ? "star.slash" : "star") {
            store.toggleFavorite(song)
        }
    }
}

/// Songs as a list, playing from the one that is picked.
struct TVSongList: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openPlayer) private var openPlayer
    let songs: [AudioItem]
    var showsTrackNumbers = false
    /// See `NeteaseSongList`.
    var unavailableIds: Set<String> = []
    var libraryIds: Set<String> = []

    var body: some View {
        // By place rather than ID: a playlist may hold a song twice.
        List(songs.indices, id: \.self) { index in
            let song = songs[index]
            TVSongRow(
                song: song, number: showsTrackNumbers ? song.indexNumber ?? index + 1 : nil,
                isUnavailable: unavailableIds.contains(song.id), showsLibraryTag: libraryIds.contains(song.id)
            ) {
                let isPlayable = { (song: AudioItem) in !unavailableIds.contains(song.id) }
                store.play(song: song, in: songs.filter(isPlayable), selectedQueueIndex: songs[..<index].filter(isPlayable).count)
                openPlayer()
            }
        }
        .listStyle(.plain)
    }
}

extension View {
    /// For what a page shows while there is nothing on it to press. With the focus nowhere, the back button is
    /// the system's, and leaves the app rather than the page. A tab's first page has the tab bar for that.
    func holdsFocus(_ isNeeded: Bool = true) -> some View { focusable(isNeeded) }
}

struct TVEmptyState: View {
    @Environment(AppStore.self) private var store
    @Environment(\.isPresented) private var isPresented
    let title: String
    let systemImage: String

    var body: some View {
        if store.isLoadingContent {
            TVShelvesSkeleton().accessibilityLabel("正在载入资料库").holdsFocus(isPresented)
        } else {
            ContentUnavailableView {
                Label(title, systemImage: systemImage)
            } description: {
                Text(store.errorMessage ?? store.libraryStatus)
            } actions: {
                Button("刷新资料库") { Task { await store.refreshLibrary() } }.buttonStyle(.tvCapsule)
            }
        }
    }
}

/// Two rows of cards while the library loads.
struct TVShelvesSkeleton: View {
    var rows = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 56) {
            ForEach(0..<rows, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 28) {
                    SkeletonBlock(cornerRadius: 8).frame(width: 240, height: 34)
                    TVCardsSkeleton()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .skeletonShimmer()
    }
}

struct TVCardsSkeleton: View {
    var body: some View {
        HStack(alignment: .top, spacing: TVLayout.cardSpacing) {
            ForEach(0..<6, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 12) {
                    SkeletonBlock(cornerRadius: 14).frame(width: TVLayout.card, height: TVLayout.card)
                    SkeletonBlock(cornerRadius: 6).frame(width: 180, height: 22)
                    SkeletonBlock(cornerRadius: 5).frame(width: 120, height: 16)
                }
            }
        }
    }
}

extension View {
    /// What has loaded fades in over what held its place, instead of replacing it at once.
    func fadesIn(when value: some Equatable) -> some View {
        animation(.easeInOut(duration: 0.3), value: value)
    }
}
