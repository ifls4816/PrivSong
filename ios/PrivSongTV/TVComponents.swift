import SwiftUI

/// Sizes for a 1920×1080 pt screen seen from across the room.
enum TVLayout {
    static let card: CGFloat = 260
    static let cardSpacing: CGFloat = 44
    static let grid = [GridItem(.adaptive(minimum: card, maximum: card), spacing: cardSpacing, alignment: .top)]
}

/// Cover art over a title and a line of detail. The cover lifts when it has the focus.
struct TVCardLabel: View {
    let title: String
    let detail: String
    let artwork: AuthenticatedURL?
    var isRound = false

    var body: some View {
        VStack(alignment: isRound ? .center : .leading, spacing: 10) {
            ArtworkView(url: artwork, cornerRadius: isRound ? TVLayout.card / 2 : 14)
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
}

extension View {
    /// For the button or link around a `TVCardLabel`: the cover alone lifts, in its own shape.
    func tvCard(isRound: Bool = false) -> some View {
        buttonStyle(.borderless).buttonBorderShape(isRound ? .circle : .roundedRectangle(radius: 14))
    }
}

/// A titled row of cards that scrolls sideways.
struct TVShelf<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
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
    let song: AudioItem
    var number: Int?
    var detail: String?
    let action: () -> Void

    var body: some View {
        let isCurrent = player.currentSong?.id == song.id
        Button(action: action) {
            HStack(spacing: 24) {
                if let number {
                    Text("\(number)").monospacedDigit().foregroundStyle(.secondary).frame(width: 56, alignment: .trailing)
                } else {
                    ArtworkView(url: store.imageURL(for: song, size: ArtworkPixelSize.thumbnail), cornerRadius: 8)
                        .frame(width: 72, height: 72)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.name).lineLimit(1).fontWeight(isCurrent ? .semibold : .regular)
                    Text(detail ?? song.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 24)
                if isCurrent {
                    Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "speaker.fill").foregroundStyle(Color.musicRed)
                        .accessibilityLabel("正在播放")
                }
                if store.isFavorite(song) {
                    Image(systemName: "star.fill").foregroundStyle(Color.musicRed).accessibilityLabel("喜欢")
                }
                Text(song.duration.playbackClockText).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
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

    var body: some View {
        // By place rather than ID: a playlist may hold a song twice.
        List(songs.indices, id: \.self) { index in
            let song = songs[index]
            TVSongRow(song: song, number: showsTrackNumbers ? song.indexNumber ?? index + 1 : nil) {
                store.play(song: song, in: songs, selectedQueueIndex: index)
                openPlayer()
            }
        }
        .listStyle(.plain)
    }
}

struct TVEmptyState: View {
    @Environment(AppStore.self) private var store
    let title: String
    let systemImage: String

    var body: some View {
        if store.isLoadingContent {
            ProgressView("正在载入资料库…")
        } else {
            ContentUnavailableView {
                Label(title, systemImage: systemImage)
            } description: {
                Text(store.errorMessage ?? store.libraryStatus)
            } actions: {
                Button("刷新资料库") { Task { await store.refreshLibrary() } }
            }
        }
    }
}
