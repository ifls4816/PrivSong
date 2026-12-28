import SwiftUI

struct TVHomeView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        if store.hasHomeContent || store.hasBrowseContent {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 48) {
                    if !store.recentlyPlayedSongs.isEmpty { songs("最近播放", store.recentlyPlayedSongs) }
                    if !store.dailyRecommendedSongs.isEmpty { songs("每日推荐", store.dailyRecommendedSongs) }
                    if !store.recentlyAddedSongs.isEmpty { songs("最近添加", store.recentlyAddedSongs) }
                    if !store.playlists.isEmpty {
                        TVShelf(title: "我的歌单") {
                            ForEach(store.orderedPlaylists.prefix(20)) { TVPlaylistCard(playlist: $0) }
                        }
                    }
                    if !store.audiobooks.isEmpty {
                        TVShelf(title: "有声书") {
                            ForEach(store.audiobooks.prefix(20)) { TVAudiobookCard(audiobook: $0) }
                        }
                    }
                }
            }
            .scrollClipDisabled()
        } else {
            TVEmptyState(title: "资料库里还没有歌曲", systemImage: "music.note.house")
        }
    }

    private func songs(_ title: String, _ songs: [AudioItem]) -> some View {
        let shown = Array(songs.prefix(30))
        return TVShelf(title: title) {
            ForEach(shown) { TVSongCard(song: $0, songs: songs) }
        }
    }
}

struct TVSongsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openPlayer) private var openPlayer

    var body: some View {
        if store.songs.isEmpty {
            TVEmptyState(title: "暂无歌曲", systemImage: "music.note")
        } else {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 32) {
                    Button("随机播放", systemImage: "shuffle") { shuffle(store.songs) }
                    NavigationLink(value: TVSongCollection.favorites) { Label("我喜欢的", systemImage: "star") }
                    NavigationLink(value: TVSongCollection.folders) { Label("文件夹", systemImage: "folder") }
                    Spacer()
                    Text("\(store.songs.count) 首歌曲").foregroundStyle(.secondary)
                }
                .focusSection()
                TVSongList(songs: store.songs)
            }
        }
    }

    private func shuffle(_ songs: [AudioItem]) {
        guard let first = songs.randomElement() else { return }
        store.play(song: first, in: songs, shuffle: true)
        openPlayer()
    }
}

struct TVAlbumsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        if store.albums.isEmpty {
            TVEmptyState(title: "暂无专辑", systemImage: "square.stack")
        } else {
            ScrollView {
                LazyVGrid(columns: TVLayout.grid, spacing: 56) {
                    ForEach(store.albums) { album in
                        NavigationLink(value: album) {
                            TVCardLabel(title: album.title, detail: album.artist, artwork: album.representativeSong.flatMap { store.imageURL(for: $0) })
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .padding(.vertical, 20)
            }
            .scrollClipDisabled()
        }
    }
}

struct TVArtistsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        if store.artists.isEmpty {
            TVEmptyState(title: "暂无艺人", systemImage: "music.mic")
        } else {
            ScrollView {
                LazyVGrid(columns: TVLayout.grid, spacing: 56) {
                    ForEach(store.artists) { artist in
                        NavigationLink(value: artist) {
                            TVCardLabel(
                                title: artist.name, detail: "\(artist.songs.count) 首歌曲",
                                artwork: artist.representativeSong.flatMap { store.imageURL(for: $0) }, isRound: true
                            )
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .padding(.vertical, 20)
            }
            .scrollClipDisabled()
        }
    }
}

struct TVPlaylistCard: View {
    @Environment(AppStore.self) private var store
    let playlist: MusicPlaylist

    var body: some View {
        NavigationLink(value: playlist) {
            TVCardLabel(
                title: playlist.name, detail: "\(playlist.displaySongCount) 首歌曲",
                artwork: playlist.songs.first.flatMap { store.imageURL(for: $0) }
            )
        }
        .buttonStyle(.borderless)
    }
}

struct TVPlaylistsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        if store.playlists.isEmpty {
            TVEmptyState(title: "暂无歌单", systemImage: "music.note.list")
        } else {
            ScrollView {
                LazyVGrid(columns: TVLayout.grid, spacing: 56) {
                    ForEach(store.orderedPlaylists) { TVPlaylistCard(playlist: $0) }
                }
                .padding(.vertical, 20)
            }
            .scrollClipDisabled()
        }
    }
}

struct TVAudiobookCard: View {
    @Environment(AppStore.self) private var store
    let audiobook: Audiobook

    var body: some View {
        NavigationLink(value: audiobook) {
            TVCardLabel(
                title: audiobook.title, detail: store.audiobookListSubtitle(for: audiobook),
                artwork: audiobook.representativeEpisode.flatMap { store.imageURL(for: $0) }
            )
        }
        .buttonStyle(.borderless)
    }
}

struct TVAudiobooksView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        ScrollView {
            LazyVGrid(columns: TVLayout.grid, spacing: 56) {
                ForEach(store.audiobooks) { TVAudiobookCard(audiobook: $0) }
            }
            .padding(.vertical, 20)
        }
        .scrollClipDisabled()
    }
}

struct TVSearchView: View {
    @Environment(AppStore.self) private var store
    @State private var term = ""

    private var albums: [MusicAlbum] {
        Array(store.albums.filter { $0.title.localizedCaseInsensitiveContains(trimmed) || $0.artist.localizedCaseInsensitiveContains(trimmed) }.prefix(20))
    }

    private var artists: [MusicArtist] {
        Array(store.artists.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }.prefix(20))
    }

    private var trimmed: String { term.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 48) {
                if !trimmed.isEmpty {
                    if !store.searchResults.isEmpty {
                        TVShelf(title: "歌曲") {
                            ForEach(store.searchResults) { TVSongCard(song: $0, songs: store.searchResults) }
                        }
                    }
                    if !artists.isEmpty {
                        TVShelf(title: "艺人") {
                            ForEach(artists) { artist in
                                NavigationLink(value: artist) {
                                    TVCardLabel(
                                        title: artist.name, detail: "\(artist.songs.count) 首歌曲",
                                        artwork: artist.representativeSong.flatMap { store.imageURL(for: $0) }, isRound: true
                                    )
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                    if !albums.isEmpty {
                        TVShelf(title: "专辑") {
                            ForEach(albums) { album in
                                NavigationLink(value: album) {
                                    TVCardLabel(
                                        title: album.title, detail: album.artist,
                                        artwork: album.representativeSong.flatMap { store.imageURL(for: $0) }
                                    )
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                    if store.searchResults.isEmpty, artists.isEmpty, albums.isEmpty {
                        Text(store.isSearching ? "正在搜索…" : store.searchErrorMessage ?? "没有找到「\(trimmed)」")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .scrollClipDisabled()
        .searchable(text: $term, prompt: "歌曲、专辑、艺人")
        .task(id: term) {
            // Letters come one at a time from the remote.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await store.search(term)
        }
    }
}
