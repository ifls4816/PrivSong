import SwiftUI

/// The song playing, filling the screen: its cover over a blur of itself, with the lyrics or the
/// queue beside it. It moves as the iPhone's player does, with the same lyrics.
struct TVPlayerView: View {
    private enum Panel: Hashable { case lyrics, queue }
    private enum Control: Hashable { case playPause, panel(Panel) }

    @Environment(AppStore.self) private var store
    @Environment(PlayerController.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// For the page over the others, which the remote's back button closes. Asked for in so many words:
    /// tvOS 27 doesn't always close it by itself. As a tab it has none, and back goes to the tab bar.
    var onClose: (() -> Void)?
    /// What has been opened beside the cover, the last of them showing. Closing it leads back to the one before, and
    /// with none left the cover is alone.
    @State private var panels = [Panel.lyrics]
    /// The page comes together as it opens: the cover grows into place and the controls rise.
    @State private var hasArrived = false
    /// The side the next song's titles come in from: trailing for 下一首 and an automatic
    /// advance, leading for 上一首.
    @State private var titleEntryEdge = Edge.trailing
    @FocusState private var focus: Control?

    private var panel: Panel? { panels.last }

    var body: some View {
        if let song = player.currentSong ?? player.restoredSong {
            content(song)
        } else {
            ContentUnavailableView("没有正在播放的歌曲", systemImage: "music.note").onExitCommand(perform: onClose)
        }
    }

    private func content(_ song: AudioItem) -> some View {
        let artwork = store.imageURL(for: song, size: ArtworkPixelSize.large)
        return VStack(spacing: 36) {
            HStack(spacing: 90) {
                VStack(spacing: 28) {
                    TVPlayerCover(songID: song.id, url: artwork, edge: panel == nil ? 620 : 560)
                    titles(song)
                }
                .frame(maxWidth: .infinity)
                .scaleEffect(hasArrived || reduceMotion ? 1 : 0.86)
                if let panel {
                    Group {
                        switch panel {
                        case .lyrics:
                            LyricsPanelView(
                                song: song, timeline: player.timeline, fallbackDuration: song.duration,
                                isPlaybackActive: player.currentSong != nil, scrubElapsed: 0, isScrubbing: false
                            )
                        case .queue:
                            TVQueueView()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // Either may be longer than anyone wants to go through to get back to the controls.
                    .onMoveCommand { if $0 == .left { focus = .panel(panel) } }
                    .onExitCommand { focus = .panel(panel) }
                    .id(panel)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 30)))
                    .offset(y: hasArrived || reduceMotion ? 0 : 30)
                }
            }
            .frame(maxHeight: .infinity)
            .focusSection()
            VStack(spacing: 24) {
                TVProgressBar()
                controls(song)
            }
            .focusSection()
            .offset(y: hasArrived || reduceMotion ? 0 : 60)
        }
        .opacity(hasArrived ? 1 : 0)
        .padding(.horizontal, 40)
        .background { PlayerPageBackground(imageURL: artwork) }
        .defaultFocus($focus, .playPause)
        .onPlayPauseCommand { player.togglePlayPauseFromRemote() }
        .onExitCommand(perform: onClose)
        .environment(\.colorScheme, .dark)
        .onAppear {
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .smooth(duration: 0.5)) { hasArrived = true }
        }
        .onDisappear { hasArrived = false }
        // Once a song has come in, the next change is a step forward unless 上一首 says otherwise.
        .onChange(of: song.id) { titleEntryEdge = .trailing }
    }

    /// A new song's titles push the old ones out. Stacked, so both have the same place while they
    /// pass, and clipped to the column.
    private func titles(_ song: AudioItem) -> some View {
        ZStack {
            VStack(spacing: 6) {
                Text(song.name).font(.title3.weight(.bold)).lineLimit(1).accessibilityIdentifier("playing-title")
                Text(song.subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .id(song.id)
            .transition(reduceMotion ? .opacity : .push(from: titleEntryEdge))
        }
        .padding(.vertical, 10)
        .clipped()
        .padding(.vertical, -10)
        .animation(.smooth(duration: 0.35), value: song.id)
    }

    /// Titles on their way out keep the transition they were last drawn with, so when the side
    /// changes, they are redrawn with it first and the song changes a moment later.
    private func goBack() {
        guard titleEntryEdge != .leading else { return player.previous() }
        titleEntryEdge = .leading
        Task {
            try? await Task.sleep(for: .milliseconds(20))
            player.previous()
        }
    }

    private func controls(_ song: AudioItem) -> some View {
        let isFavorite = store.isFavorite(song)
        let modeIcon = player.isShuffleEnabled ? "shuffle" : player.repeatMode.iconName
        return HStack(spacing: 28) {
            Button { player.cyclePlaybackMode() } label: {
                Image(systemName: modeIcon)
                    .contentTransition(.symbolEffect(.replace, options: .speed(2)))
                    .animation(.snappy(duration: 0.18), value: modeIcon)
            }
            .accessibilityLabel("播放模式")
            Button { store.toggleFavorite(song) } label: {
                Image(systemName: isFavorite ? "star.fill" : "star")
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: isFavorite)
                    .animation(.default, value: isFavorite)
            }
            .accessibilityLabel(isFavorite ? "取消喜欢" : "喜欢")
            Button(action: goBack) { Image(systemName: "backward.fill") }.accessibilityLabel("上一首")
            Button { player.togglePlayPause() } label: {
                PlayButtonLabel(isLoading: player.isBuffering || player.isSeeking, loadingAnimation: reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .contentTransition(.symbolEffect(.replace))
                        .animation(.default, value: player.isPlaying)
                } spinner: {
                    PlaybackLoadingWave(reduceMotion: reduceMotion).accessibilityHidden(true)
                }
                .frame(width: 74, height: 74)
            }
            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
            .accessibilityIdentifier("play-pause")
            .focused($focus, equals: .playPause)
            Button { player.next() } label: { Image(systemName: "forward.fill") }.accessibilityLabel("下一首")
            panelButton(.lyrics, "quote.bubble", "歌词")
            panelButton(.queue, "list.bullet", "播放队列")
        }
        .buttonStyle(.tvCircle)
    }

    private func panelButton(_ value: Panel, _ systemImage: String, _ label: String) -> some View {
        Button {
            withAnimation(reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.4, dampingFraction: 0.86)) {
                let isShowing = panel == value
                panels.removeAll { $0 == value }
                if !isShowing { panels.append(value) }
            }
        } label: {
            Image(systemName: systemImage)
                .symbolVariant(panel == value ? .fill : .none)
                .contentTransition(.symbolEffect(.replace))
                .opacity(panel == value ? 1 : 0.6)
        }
        .accessibilityLabel(label)
        .focused($focus, equals: .panel(value))
    }
}

/// The cover, shrunk while paused and grown back when playback starts. A new song's cover starts
/// small and grows once the song is really playing.
private struct TVPlayerCover: View {
    @Environment(PlayerController.self) private var player
    let songID: String
    let url: AuthenticatedURL?
    let edge: CGFloat
    /// The song whose cover was last shown, to tell a change of song from the page opening.
    @State private var shownSongID: String?
    @State private var isWaiting = false
    /// Whether the waiting cover has been small long enough to be seen.
    @State private var hasShownWaiting = false

    var body: some View {
        let isExpanded = player.isPlaying && !isWaiting
        ArtworkView(url: url, cornerRadius: 28)
            .frame(width: edge, height: edge)
            .shadow(color: .black.opacity(isExpanded ? 0.45 : 0.3), radius: isExpanded ? 40 : 24, y: isExpanded ? 20 : 12)
            .scaleEffect(isExpanded ? 1 : 0.84)
            .animation(.smooth(duration: 0.4, extraBounce: 0), value: isExpanded)
            .task(id: songID) { await settle() }
            .onChange(of: player.isPlaying && !player.isBuffering) { release() }
    }

    private func settle() async {
        let previous = shownSongID
        shownSongID = songID
        guard let previous, previous != songID else { return }
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            isWaiting = true
            hasShownWaiting = false
        }
        // A newer song or closing the page cancels it.
        try? await Task.sleep(for: .milliseconds(180))
        guard !Task.isCancelled else { return }
        hasShownWaiting = true
        release()
    }

    private func release() {
        guard isWaiting, hasShownWaiting, player.isPlaying, !player.isBuffering else { return }
        isWaiting = false
    }
}

/// Where the song is. With the focus on it, left and right move ten seconds at a time.
private struct TVProgressBar: View {
    @Environment(PlayerController.self) private var player
    @FocusState private var isFocused: Bool

    var body: some View {
        let timeline = player.timeline
        let position = timeline.seekTarget ?? timeline.elapsed
        let duration = max(timeline.duration, 1)
        HStack(spacing: 24) {
            Text(position.playbackClockText).accessibilityIdentifier("elapsed")
            Capsule()
                .fill(.white.opacity(0.25))
                .frame(height: isFocused ? 14 : 8)
                .overlay(alignment: .leading) {
                    GeometryReader { bar in
                        Capsule()
                            .fill(isFocused ? Color.white : .white.opacity(0.8))
                            .frame(width: bar.size.width * min(max(position / duration, 0), 1))
                    }
                }
                .frame(height: 20)
                .animation(.easeOut(duration: 0.15), value: isFocused)
                .focusable()
                .focused($isFocused)
                .onMoveCommand { direction in
                    switch direction {
                    case .left: player.seek(toSeconds: max(position - 10, 0))
                    case .right: player.seek(toSeconds: min(position + 10, duration))
                    default: break
                    }
                }
                .accessibilityLabel("播放进度")
                .accessibilityValue(position.playbackClockText)
            Text("-" + max(duration - position, 0).playbackClockText)
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
    }
}

private struct TVQueueView: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        let upcoming = Array(player.upcomingQueueSnapshot)
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("接下来播放").font(.headline)
                Spacer()
                if !upcoming.isEmpty { Button("清空待播") { player.clearUpcomingQueue() }.buttonStyle(.tvCapsule) }
            }
            if upcoming.isEmpty {
                Text("后面没有歌曲了").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(upcoming) { entry in
                    TVSongRow(song: entry.song) { player.playQueued(entryID: entry.id) }
                }
                .listStyle(.plain)
                // Room for the row with the focus, which is wider than the rest.
                .safeAreaPadding(.horizontal, 24)
                .padding(.horizontal, -24)
                .transition(.opacity)
            }
        }
        .animation(.snappy, value: upcoming.map(\.id))
    }
}
