import SwiftUI

/// The song playing, filling the screen: its cover over a blur of itself, with the lyrics or the
/// queue beside it.
struct TVPlayerView: View {
    private enum Panel: Hashable { case lyrics, queue, none }

    @Environment(AppStore.self) private var store
    @Environment(PlayerController.self) private var player
    @State private var panel = Panel.lyrics
    @FocusState private var isPlayPauseFocused: Bool

    var body: some View {
        if let song = player.currentSong ?? player.restoredSong {
            content(song)
        } else {
            ContentUnavailableView("没有正在播放的歌曲", systemImage: "music.note")
        }
    }

    private func content(_ song: AudioItem) -> some View {
        let artwork = store.imageURL(for: song, size: ArtworkPixelSize.large)
        return VStack(spacing: 36) {
            HStack(spacing: 90) {
                VStack(spacing: 28) {
                    ArtworkView(url: artwork, cornerRadius: 28)
                        .frame(width: panel == .none ? 620 : 560, height: panel == .none ? 620 : 560)
                        .shadow(color: .black.opacity(0.45), radius: 40, y: 20)
                    VStack(spacing: 6) {
                        Text(song.name).font(.title3.weight(.bold)).lineLimit(1)
                        Text(song.subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity)
                switch panel {
                case .lyrics: TVLyricsView(song: song).frame(maxWidth: .infinity, maxHeight: .infinity)
                case .queue: TVQueueView().frame(maxWidth: .infinity, maxHeight: .infinity)
                case .none: EmptyView()
                }
            }
            .frame(maxHeight: .infinity)
            .focusSection()
            VStack(spacing: 24) {
                TVProgressBar()
                controls(song)
            }
            .focusSection()
        }
        .padding(.horizontal, 40)
        .background {
            // Larger than the screen, so the blur's soft edge stays out of sight; black behind it,
            // so the page the player came up over does too.
            ArtworkView(url: artwork, cornerRadius: 0)
                .scaleEffect(1.3)
                .blur(radius: 90, opaque: true)
                .overlay(.black.opacity(0.55))
                .background(.black)
                .ignoresSafeArea()
        }
        // The app's red is lost on a red cover.
        .tint(.white)
        .defaultFocus($isPlayPauseFocused, true)
        .onPlayPauseCommand { player.togglePlayPauseFromRemote() }
        .environment(\.colorScheme, .dark)
        .animation(.easeInOut(duration: 0.3), value: panel)
    }

    private func controls(_ song: AudioItem) -> some View {
        HStack(spacing: 28) {
            Button { player.cyclePlaybackMode() } label: {
                Image(systemName: player.isShuffleEnabled ? "shuffle" : player.repeatMode.iconName)
            }
            .accessibilityLabel("播放模式")
            Button { store.toggleFavorite(song) } label: { Image(systemName: store.isFavorite(song) ? "star.fill" : "star") }
                .accessibilityLabel(store.isFavorite(song) ? "取消喜欢" : "喜欢")
            Button { player.previous() } label: { Image(systemName: "backward.fill") }.accessibilityLabel("上一首")
            Button { player.togglePlayPause() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").frame(minWidth: 60)
            }
            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
            .accessibilityIdentifier("play-pause")
            .focused($isPlayPauseFocused)
            Button { player.next() } label: { Image(systemName: "forward.fill") }.accessibilityLabel("下一首")
            panelButton(.lyrics, "quote.bubble", "歌词")
            panelButton(.queue, "list.bullet", "播放队列")
            TVSleepMenu()
        }
        .buttonBorderShape(.circle)
    }

    private func panelButton(_ value: Panel, _ systemImage: String, _ label: String) -> some View {
        Button { panel = panel == value ? .none : value } label: {
            Image(systemName: systemImage).foregroundStyle(panel == value ? Color.musicRed : .primary)
        }
        .accessibilityLabel(label)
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

/// Synced lyrics, the current line kept in the middle; picking a line goes there.
private struct TVLyricsView: View {
    @Environment(PlayerController.self) private var player
    let song: AudioItem

    var body: some View {
        Group {
            if player.lyricsSongId != song.id || player.isLoadingLyrics {
                ProgressView()
            } else if player.lyrics.isEmpty {
                Text("暂无歌词").foregroundStyle(.secondary)
            } else {
                lines
            }
        }
        .task(id: song.id) { player.loadLyricsIfNeeded(for: song) }
    }

    private var lines: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let current = currentLine
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(player.lyrics) { line in
                            Button { player.seek(toLyric: line) } label: {
                                Text(line.text)
                                    .font(line.id == current ? .title3.weight(.bold) : .headline)
                                    .foregroundStyle(line.id == current || line.time == nil ? .primary : .secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 8)
                            }
                            .buttonStyle(.borderless)
                            .disabled(line.time == nil)
                            .id(line.id)
                        }
                    }
                    .padding(.vertical, 260)
                }
                .scrollIndicators(.hidden)
                .onChange(of: current, initial: true) { _, line in
                    guard let line else { return }
                    withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(line, anchor: .center) }
                }
            }
        }
        .mask(LinearGradient(stops: [
            .init(color: .clear, location: 0), .init(color: .black, location: 0.15),
            .init(color: .black, location: 0.85), .init(color: .clear, location: 1)
        ], startPoint: .top, endPoint: .bottom))
    }

    private var currentLine: Int? {
        // A little ahead, so a line lights up as it starts.
        let time = player.precisePlaybackTime + 0.2
        return player.lyrics.last { $0.time.map { $0 <= time } ?? false }?.id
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
                if !upcoming.isEmpty { Button("清空待播") { player.clearUpcomingQueue() } }
            }
            if upcoming.isEmpty {
                Text("后面没有歌曲了").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(upcoming) { entry in
                    TVSongRow(song: entry.song) { player.playQueued(entryID: entry.id) }
                }
                .listStyle(.plain)
            }
        }
    }
}

private struct TVSleepMenu: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        Menu {
            if let end = player.sleepTimerEndDate {
                Button("关闭睡眠定时（\(end.formatted(date: .omitted, time: .shortened)) 停止）", role: .destructive) { player.cancelSleepTimer() }
            }
            ForEach([15, 30, 45, 60, 90], id: \.self) { minutes in
                Button("\(minutes) 分钟") { player.setSleepTimer(after: TimeInterval(minutes * 60)) }
            }
        } label: {
            Image(systemName: player.sleepTimerEndDate == nil ? "moon.zzz" : "moon.zzz.fill")
        }
        .accessibilityLabel("睡眠定时")
    }
}
