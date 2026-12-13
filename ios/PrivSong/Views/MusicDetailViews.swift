import SwiftUI

private enum SongRowLayout {
    /// The side inset of a song row. Each row carries it, not the card around the rows, so a row
    /// lifted for its context menu keeps it (see `SongRow.playableRow`).
    static let horizontalInset: CGFloat = 12
    static let artworkSize: CGFloat = 44
    static let artworkSpacing: CGFloat = 12
}

struct SongRow: View {
    @Environment(AppStore.self) private var store
    @Environment(PlayerController.self) private var player

    let song: EmbyAudioItem
    let imageURL: AuthenticatedURL?
    var songs: [EmbyAudioItem]?
    var selectedQueueIndex: Int?
    /// A NetEase VIP song the Emby library doesn't have (see `NeteaseSongList`): shown dimmed and
    /// can't be played.
    var isUnavailable = false
    /// A library song playing in place of a NetEase VIP song: tagged 「Emby」.
    var showsEmbyTag = false
    /// The list's delete dialog and menu haptics, shared by all its rows (see `SongRowActions`).
    let actions: SongRowActions

    private var extraTags: [String] {
        showsEmbyTag ? ["Emby"] : []
    }

    var body: some View {
        if isUnavailable {
            SongRowContent(song: song, imageURL: imageURL)
                .opacity(0.38)
                .accessibilityHint("Emby 资料库里没有这首歌，无法播放")
        } else {
            playableRow
        }
    }

    private var playableRow: some View {
        // `isPlaying` is read only for the current song's row, so play/pause redraws that row
        // alone; a track change redraws every row, which is rare.
        let isCurrent = player.currentSong?.id == song.id
        let isPlaying = isCurrent && player.isPlaying
        let cardShape = RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous)

        return Button {
            play(song)
        } label: {
            SongRowContent(song: song, imageURL: imageURL, extraTags: extraTags, isCurrent: isCurrent, isPlaying: isPlaying)
        }
        .buttonStyle(.plain)
        // The system lifts this row itself for the context menu. A separate, wider preview was
        // scaled to the row's frame as it rose, which squashed the cover until it settled. With
        // its own inset and the card's color the lifted row still reads as a card row; in the
        // list that color sits on the same card and doesn't show.
        .background(Color.musicCardBackground, in: cardShape)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .contentShape(.interaction, Rectangle())
        .contentShape(.contextMenuPreview, cardShape)
        .contextMenu {
            SongRowMenu(song: song, actions: actions)
        }
    }

    private func play(_ song: EmbyAudioItem) {
        store.play(song: song, in: songs ?? store.songs, selectedQueueIndex: selectedQueueIndex)
    }
}

/// A song row's menu. A view of its own, so only the menu reads the favorites for 喜欢:
/// toggling a favorite then doesn't redraw every row on screen.
private struct SongRowMenu: View {
    @Environment(AppStore.self) private var store
    let song: EmbyAudioItem
    let actions: SongRowActions

    var body: some View {
        Button {
            store.playNext(song)
            actions.didQueue()
        } label: {
            Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
        }

        Button {
            store.addToQueueEnd(song)
            actions.didQueue()
        } label: {
            Label("加入队列末尾", systemImage: "text.badge.plus")
        }

        let isFavorite = store.isFavorite(song)
        Button {
            store.toggleFavorite(song)
            actions.didToggleFavorite()
        } label: {
            Label(isFavorite ? "取消喜欢" : "喜欢", systemImage: isFavorite ? "star.slash" : "star")
        }

        // NetEase songs aren't files on the Emby server.
        if song.netease == nil {
            Divider()

            Button(role: .destructive) {
                actions.confirmDelete(song)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }
}

/// What a song row's menu leaves behind once the menu has closed: the delete dialog, its error
/// alert and the haptics of the menu's actions. A list keeps one for all its rows and shows them
/// with `songRowActions(_:)`, rather than each row carrying a dialog, an alert and three haptics
/// of its own.
@MainActor
@Observable
final class SongRowActions {
    /// The song the delete dialog asks about. Kept once the dialog closes, so its title doesn't
    /// blank out while it goes.
    private(set) var songPendingDelete: EmbyAudioItem?
    var isConfirmingDelete = false
    var deleteErrorMessage: String?
    /// Bumped by the menu's actions, to play their haptics once the menu has closed.
    private(set) var queuedCount = 0
    private(set) var favoriteToggleCount = 0

    func confirmDelete(_ song: EmbyAudioItem) {
        songPendingDelete = song
        isConfirmingDelete = true
    }

    func didQueue() {
        queuedCount += 1
    }

    func didToggleFavorite() {
        favoriteToggleCount += 1
    }
}

extension View {
    /// The delete dialog, its error alert and the haptics behind the menus of the rows sharing
    /// `actions`. Applied once to the list that holds them.
    func songRowActions(_ actions: SongRowActions) -> some View {
        modifier(SongRowActionsPresenter(actions: actions))
    }
}

private struct SongRowActionsPresenter: ViewModifier {
    @Environment(AppStore.self) private var store
    @Bindable var actions: SongRowActions

    private var deleteErrorBinding: Binding<Bool> {
        Binding {
            actions.deleteErrorMessage != nil
        } set: { isPresented in
            if !isPresented {
                actions.deleteErrorMessage = nil
            }
        }
    }

    func body(content: Content) -> some View {
        content
            .sensoryFeedback(.success, trigger: actions.queuedCount)
            .sensoryFeedback(.impact(weight: .light), trigger: actions.favoriteToggleCount)
            .sensoryFeedback(.error, trigger: actions.deleteErrorMessage) { _, message in message != nil }
            // A centred alert: the confirmation dialog rose from the bottom of the card.
            .alert(
                "删除「\(actions.songPendingDelete?.name ?? "")」？",
                isPresented: $actions.isConfirmingDelete
            ) {
                Button("删除歌曲文件", role: .destructive) {
                    guard let song = actions.songPendingDelete else { return }
                    Task { await delete(song) }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将在 Emby 服务器上删除这首歌的音频文件，无法恢复。")
            }
            .alert("删除失败", isPresented: deleteErrorBinding) {
                Button("好", role: .cancel) {}
            } message: {
                Text(actions.deleteErrorMessage ?? "")
            }
    }

    private func delete(_ song: EmbyAudioItem) async {
        do {
            try await store.deleteSong(song)
        } catch {
            actions.deleteErrorMessage = error.localizedDescription
        }
    }
}

/// A song's row: cover, title and artist, the time with the quality tag under it. Also the rows
/// of the folder page's multi-select list.
struct SongRowContent: View {
    let song: EmbyAudioItem
    let imageURL: AuthenticatedURL?
    /// Shown after the song's own status tags, in the same style.
    var extraTags: [String] = []
    /// The player's current song: marked on the cover, with its title in red.
    var isCurrent = false
    /// Whether the marker moves; it stays still while paused.
    var isPlaying = false
    /// Off in a system list, whose rows bring their own insets.
    var includesRowPadding = true
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let isLargeText = dynamicTypeSize.isAccessibilitySize
        let statusTags = song.statusTags + extraTags
        // At accessibility sizes the tags would leave the title and artist no room.
        let qualityTag = isLargeText ? nil : song.qualityTag

        HStack(spacing: SongRowLayout.artworkSpacing) {
            ArtworkView(url: imageURL, cornerRadius: CornerRadius.artwork(SongRowLayout.artworkSize))
                .frame(width: SongRowLayout.artworkSize, height: SongRowLayout.artworkSize)
                .overlay {
                    if isCurrent {
                        NowPlayingArtworkMarker(
                            isPlaying: isPlaying,
                            cornerRadius: CornerRadius.artwork(SongRowLayout.artworkSize)
                        )
                    }
                }

            VStack(alignment: .leading, spacing: 2) {
                Text(song.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(isLargeText ? 2 : 1)
                    .foregroundStyle(isCurrent ? Color.musicRed : Color.primary)
                HStack(spacing: 6) {
                    // The artist tells songs apart, so it keeps its room and the tags give way.
                    Text(song.artistLine)
                        .font(.caption)
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                        .layoutPriority(1)

                    if !statusTags.isEmpty, !isLargeText {
                        ViewThatFits(in: .horizontal) {
                            SongTagRow(tags: statusTags)
                            SongTagRow(tags: [])
                        }
                    }
                }
            }

            Spacer(minLength: 8)

            // The quality is detail about the file, so it sits under the time, out of the way.
            VStack(alignment: .trailing, spacing: 3) {
                Text(song.duration.musicDurationText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if let qualityTag {
                    SongTag(text: qualityTag)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, includesRowPadding ? 8 : 0)
        .padding(.horizontal, includesRowPadding ? SongRowLayout.horizontalInset : 0)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The separator between two song rows: from under the title to the far side's inset, where it
/// ran when the card carried the inset.
struct SongRowDivider: View {
    var body: some View {
        Divider()
            .padding(.leading, SongRowLayout.horizontalInset + SongRowLayout.artworkSize + SongRowLayout.artworkSpacing)
            .padding(.trailing, SongRowLayout.horizontalInset)
    }
}

/// A song's status tags (VIP, Emby) in a row after the artist.
private struct SongTagRow: View {
    let tags: [String]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(tags, id: \.self) { tagText in
                SongTag(text: tagText)
            }
        }
    }
}

/// A small gray label. Gray, not the app's red, which is kept for things that can be tapped.
private struct SongTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

/// Covers the artwork of the song that's playing: a light scrim under four bars that rise and
/// fall while it plays and settle into short even pills when it pauses.
private struct NowPlayingArtworkMarker: View {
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
private struct NowPlayingBars: View {
    let isPlaying: Bool
    /// Off under Reduce Motion: the bars hold still at uneven heights while playing.
    let isAnimated: Bool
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
                        .fill(.white)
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

/// A pushed page listing songs, with play and shuffle buttons. Long lists show their rows a page
/// at a time (see `ListPager`).
struct SongListView: View {
    @Environment(AppStore.self) private var store
    let title: String
    let songs: [EmbyAudioItem]
    /// Whether an empty list explains the library's state; off for lists that are empty by
    /// choice, like 我喜欢的.
    let showsEmptyStatus: Bool

    @State private var pager: ListPager

    init(title: String, songs: [EmbyAudioItem], showsEmptyStatus: Bool = true, pageSize: Int = 80) {
        self.title = title
        self.songs = songs
        self.showsEmptyStatus = showsEmptyStatus
        _pager = State(initialValue: ListPager(pageSize: pageSize))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if songs.isEmpty {
                    emptyState
                } else {
                    SongListPlaybackControls(songs: songs)
                    SongRowsCard(songs: pager.visibleItems(of: songs), playbackSongs: songs) { index in
                        pager.rowAppeared(at: index, of: songs.count)
                    }

                    if pager.visibleCount < songs.count {
                        ProgressView()
                            .controlSize(.small)
                            .padding(.vertical, 10)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 16)
        }
        .scrollContentBackground(.hidden)
        .background(Color.musicPageBackground.ignoresSafeArea())
        .navigationTitle(title)
        .toolbarTitleDisplayMode(.inline)
        .onChange(of: songs.count) { _, count in
            pager.clamp(to: count)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if showsEmptyStatus {
            ContentUnavailableView("暂无内容", systemImage: "tray", description: Text(store.libraryStatus))
                .frame(maxWidth: .infinity)
                .padding(.top, 90)
        } else {
            ContentUnavailableView("暂无内容", systemImage: "tray")
                .frame(maxWidth: .infinity)
                .padding(.top, 90)
        }
    }
}

/// Shows a long list a page of rows at a time, adding the next page as the last rows shown scroll
/// into view, so a list of thousands of songs doesn't build every row at once.
@MainActor
@Observable
final class ListPager {
    let pageSize: Int
    /// How close to the last row shown a row has to be, when it appears, to add the next page.
    private let preloadMargin: Int
    private(set) var visibleCount: Int
    /// Set for a moment after a page is added, so the rows of that page appearing together don't
    /// each add another page.
    @ObservationIgnored private var isAddingPage = false

    init(pageSize: Int, preloadMargin: Int = 12) {
        self.pageSize = pageSize
        self.preloadMargin = preloadMargin
        visibleCount = pageSize
    }

    func visibleItems<Item>(of items: [Item]) -> [Item] {
        Array(items.prefix(visibleCount))
    }

    /// Follows a change in the list's length (a song deleted, more loaded) without snapping a
    /// scrolled list back to its first page: only rows past the new end are dropped.
    func clamp(to count: Int) {
        visibleCount = min(max(visibleCount, pageSize), count)
    }

    func rowAppeared(at index: Int, of count: Int) {
        let shownCount = min(visibleCount, count)
        guard index >= max(shownCount - preloadMargin, 0),
              visibleCount < count,
              !isAddingPage else { return }

        isAddingPage = true
        visibleCount = min(visibleCount + pageSize, count)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            self?.isAddingPage = false
        }
    }
}

struct AlbumDetailView: View {
    @Environment(AppStore.self) private var store
    let album: MusicAlbum

    var body: some View {
        MusicCollectionDetailView(
            title: album.title,
            subtitle: album.artist,
            // Matched by name, as the artist routes are; an artist line naming several artists
            // matches none and stays plain text.
            subtitleArtist: store.artists.first(where: { $0.name == album.artist }),
            artworkURL: album.representativeSong.flatMap { store.imageURL(for: $0, size: ArtworkPixelSize.large) },
            songs: album.songs
        )
        .navigationTitle(album.title)
        .toolbarTitleDisplayMode(.inline)
    }
}

struct ArtistDetailView: View {
    @Environment(AppStore.self) private var store
    let artist: MusicArtist

    var body: some View {
        MusicCollectionDetailView(
            title: artist.name,
            subtitle: "\(artist.songs.count) 首歌曲",
            isArtworkCircular: true,
            artworkURL: artist.representativeSong.flatMap { store.imageURL(for: $0, size: ArtworkPixelSize.large) },
            songs: artist.songs
        )
        .navigationTitle(artist.name)
        .toolbarTitleDisplayMode(.inline)
    }
}

struct AudiobookDetailView: View {
    @Environment(AppStore.self) private var store
    /// Observed here (not through the store) so the "now playing" marker and the current-episode
    /// line update as soon as the track changes.
    @Environment(PlayerController.self) private var player

    let audiobook: Audiobook

    @State private var pager = ListPager(pageSize: 32)

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                header
                episodeList

                if pager.visibleCount < audiobook.episodes.count {
                    ProgressView()
                        .controlSize(.small)
                        .padding(.vertical, 8)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 16)
        }
        .scrollContentBackground(.hidden)
        .background(Color.musicPageBackground.ignoresSafeArea())
        .navigationTitle(audiobook.title)
        .toolbarTitleDisplayMode(.inline)
        .task(id: audiobook.id) {
            await store.refreshAudiobookProgress(for: audiobook)
        }
        .onChange(of: audiobook.episodes.count) { _, count in
            pager.clamp(to: count)
        }
    }

    private var header: some View {
        VStack(spacing: 14) {
            ArtworkView(
                url: audiobook.representativeEpisode.flatMap { store.imageURL(for: $0, size: ArtworkPixelSize.large) },
                cornerRadius: CornerRadius.artwork(218)
            )
            .frame(width: 218, height: 218)
            .shadow(color: .black.opacity(0.18), radius: 18, y: 10)

            VStack(spacing: 5) {
                Text(audiobook.title)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                // Not tappable, so not red.
                Text("\(audiobook.author) · \(audiobook.episodeCount) 集")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let currentIndex = store.currentEpisodeIndex(for: audiobook) {
                    Text("听到第 \(currentIndex + 1) 集")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }

            CollectionPlaybackButtons(
                isDisabled: audiobook.episodes.isEmpty,
                leading: .init(title: "从头播放", systemImage: "gobackward") {
                    store.restartAudiobook(audiobook)
                },
                trailing: .init(title: "继续播放", systemImage: "play.fill") {
                    store.playAudiobook(audiobook)
                }
            )
        }
        .frame(maxWidth: .infinity)
    }

    private var episodeList: some View {
        // Computed once per render; reading the visible episodes inside the loop rebuilt them per row.
        let episodes = pager.visibleItems(of: audiobook.episodes)
        let episodeCount = audiobook.episodes.count
        let currentEpisodeId = player.currentSong?.id

        return LazyVStack(spacing: 0) {
            ForEach(Array(episodes.enumerated()), id: \.element.id) { index, episode in
                AudiobookEpisodeRow(
                    episode: episode,
                    episodeNumber: index + 1,
                    audiobook: audiobook,
                    isCurrent: episode.id == currentEpisodeId
                )
                .onAppear {
                    pager.rowAppeared(at: index, of: episodeCount)
                }

                if index < episodes.count - 1 {
                    Divider()
                        .padding(.leading, 56)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.musicCardBackground, in: RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous))
    }
}

private struct MusicCollectionDetailView: View {
    let title: String
    let subtitle: String
    /// The artist the subtitle names, when the library has them: the subtitle then links to
    /// their page, in red. Otherwise it's plain gray text.
    var subtitleArtist: MusicArtist?
    /// Artist pages show their artwork round, like the artist rows.
    var isArtworkCircular = false
    let artworkURL: AuthenticatedURL?
    let songs: [EmbyAudioItem]

    @State private var pager = ListPager(pageSize: 32)

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                header
                SongRowsCard(songs: pager.visibleItems(of: songs), playbackSongs: songs) { index in
                    pager.rowAppeared(at: index, of: songs.count)
                }

                if pager.visibleCount < songs.count {
                    ProgressView()
                        .controlSize(.small)
                        .padding(.vertical, 8)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 16)
        }
        .scrollContentBackground(.hidden)
        .background(Color.musicPageBackground.ignoresSafeArea())
        .onChange(of: songs.count) { _, count in
            pager.clamp(to: count)
        }
    }

    private var header: some View {
        VStack(spacing: 14) {
            artwork
                .frame(width: 218, height: 218)
                .shadow(color: .black.opacity(0.18), radius: 18, y: 10)

            VStack(spacing: 5) {
                Text(title)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                subtitleLine
            }

            SongListPlaybackControls(songs: songs)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var artwork: some View {
        if isArtworkCircular {
            ArtworkView(url: artworkURL, cornerRadius: 0)
                .clipShape(Circle())
        } else {
            ArtworkView(url: artworkURL, cornerRadius: CornerRadius.artwork(218))
        }
    }

    /// Red only when it can be tapped: an album's artist opens the artist's page.
    @ViewBuilder
    private var subtitleLine: some View {
        if let subtitleArtist {
            RouteLink(route: .artist(subtitleArtist.id)) {
                HStack(spacing: 4) {
                    Text(subtitle)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.musicRed)
            }
            .accessibilityHint("打开艺术家页面")
        } else {
            Text(subtitle)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

struct SongListPlaybackControls: View {
    @Environment(AppStore.self) private var store
    let songs: [EmbyAudioItem]

    var body: some View {
        CollectionPlaybackButtons(
            isDisabled: songs.isEmpty,
            leading: .init(title: "播放", systemImage: "play.fill") {
                guard let firstSong = songs.first else { return }
                store.play(song: firstSong, in: songs, shuffle: false)
            },
            trailing: .init(title: "随机", systemImage: "shuffle") {
                guard let randomSong = songs.randomElement() else { return }
                store.play(song: randomSong, in: songs, shuffle: true)
            }
        )
    }
}

/// The two full-width buttons under a song list's or an audiobook's header; the trailing one is
/// the prominent one.
private struct CollectionPlaybackButtons: View {
    struct Action {
        let title: String
        let systemImage: String
        let perform: () -> Void
    }

    let isDisabled: Bool
    let leading: Action
    let trailing: Action

    var body: some View {
        HStack(spacing: 12) {
            button(leading)
                .buttonStyle(.bordered)
            button(trailing)
                .buttonStyle(.borderedProminent)
        }
        .disabled(isDisabled)
    }

    private func button(_ action: Action) -> some View {
        Button(action: action.perform) {
            HStack(spacing: 7) {
                Image(systemName: action.systemImage)
                Text(action.title)
            }
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity)
        }
    }
}

private struct AudiobookEpisodeRow: View {
    @Environment(AppStore.self) private var store
    let episode: EmbyAudioItem
    let episodeNumber: Int
    let audiobook: Audiobook
    let isCurrent: Bool

    var body: some View {
        Button {
            store.playAudiobookEpisode(episode, in: audiobook)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    // Rounds like the 44 pt covers of song rows, whose place it takes.
                    RoundedRectangle(cornerRadius: CornerRadius.artwork(SongRowLayout.artworkSize), style: .continuous)
                        .fill(Color.musicRed.opacity(isCurrent ? 0.18 : 0.10))
                    Image(systemName: isCurrent ? "waveform" : "book.pages")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.musicRed)
                }
                .frame(width: SongRowLayout.artworkSize, height: SongRowLayout.artworkSize)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(episode.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .foregroundStyle(.primary)

                    HStack(spacing: 7) {
                        Text("第 \(episodeNumber) 集")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let progressText = store.audiobookProgressText(for: episode) {
                            Text(progressText)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color.musicRed)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 8)

                Text(episode.duration.musicDurationText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

struct SongRowsCard: View {
    @Environment(AppStore.self) private var store
    let songs: [EmbyAudioItem]
    var playbackSongs: [EmbyAudioItem]?
    var limit: Int?
    /// Rows shown dimmed that can't be played (see `SongRow.isUnavailable`).
    var unavailableSongIds: Set<String> = []
    /// Rows tagged 「EMBY」 (see `SongRow.showsEmbyTag`).
    var embySourceSongIds: Set<String> = []
    var onSongAppear: ((Int) -> Void)?
    /// The rows' delete dialog and menu haptics, held once for the whole card.
    @State private var rowActions = SongRowActions()

    private var visibleSongs: [EmbyAudioItem] {
        if let limit {
            return Array(songs.prefix(limit))
        }
        return songs
    }

    private var playbackQueue: [EmbyAudioItem] {
        playbackSongs ?? songs
    }

    var body: some View {
        // Computed once per render rather than once per row. Songs deleted from the server are
        // dropped here, since this list may be a copy taken before the deletion.
        let deletedSongIds = store.deletedSongIds
        let songs = deletedSongIds.isEmpty ? visibleSongs : visibleSongs.filter { !deletedSongIds.contains($0.id) }
        let queue = deletedSongIds.isEmpty ? playbackQueue : playbackQueue.filter { !deletedSongIds.contains($0.id) }

        LazyVStack(spacing: 0) {
            ForEach(SongListEntry.entries(for: songs)) { entry in
                SongRow(
                    song: entry.song,
                    imageURL: store.imageURL(for: entry.song, size: ArtworkPixelSize.thumbnail),
                    songs: queue,
                    selectedQueueIndex: entry.index,
                    isUnavailable: unavailableSongIds.contains(entry.song.id),
                    showsEmbyTag: embySourceSongIds.contains(entry.song.id),
                    actions: rowActions
                )
                    .onAppear {
                        onSongAppear?(entry.index)
                    }

                if entry.index < songs.count - 1 {
                    SongRowDivider()
                }
            }
        }
        // No side padding: the rows carry the inset (see `SongRowLayout.horizontalInset`).
        .padding(.vertical, 8)
        .background(Color.musicCardBackground, in: RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous))
        .songRowActions(rowActions)
    }
}

/// A song in a list, keyed for `ForEach`. A playlist can hold a song more than once, and rows
/// sharing an id mix up their state and break paging, so each repeat is keyed by the id and how
/// many times the song came before it. The first keeps the plain id, so rows stay keyed the same
/// as the list pages in or changes around them.
struct SongListEntry: Identifiable {
    let id: String
    /// The song's place in the list.
    let index: Int
    let song: EmbyAudioItem

    static func entries(for songs: [EmbyAudioItem]) -> [SongListEntry] {
        var occurrences: [String: Int] = [:]
        return songs.enumerated().map { index, song in
            let earlier = occurrences[song.id, default: 0]
            occurrences[song.id] = earlier + 1
            // A unit separator can't appear in a server id.
            let id = earlier == 0 ? song.id : "\(song.id)\u{1F}\(earlier)"
            return SongListEntry(id: id, index: index, song: song)
        }
    }
}
