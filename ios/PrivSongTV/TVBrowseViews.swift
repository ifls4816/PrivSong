import SwiftUI

/// The parts of the library, each a page of its own behind a tile on 首页.
enum TVLibraryPage: String, CaseIterable {
    case search, songs, albums, artists, playlists, audiobooks, favorites, folders

    var title: String {
        switch self {
        case .search: "搜索"
        case .songs: "歌曲"
        case .albums: "专辑"
        case .artists: "艺人"
        case .playlists: "歌单"
        case .audiobooks: "有声书"
        case .favorites: "我喜欢的"
        case .folders: "文件夹"
        }
    }

    var systemImage: String {
        switch self {
        case .search: "magnifyingglass"
        case .songs: "music.note"
        case .albums: "square.stack"
        case .artists: "music.mic"
        case .playlists: "music.note.list"
        case .audiobooks: "book"
        case .favorites: "star"
        case .folders: "folder"
        }
    }
}

struct TVLibraryPageView: View {
    let page: TVLibraryPage

    var body: some View {
        Group {
            switch page {
            case .search: TVSearchView()
            case .songs: TVSongsView()
            case .albums: TVAlbumsView()
            case .artists: TVArtistsView()
            case .playlists: TVPlaylistsView()
            case .audiobooks: TVAudiobooksView()
            case .favorites: TVFavoritesView()
            case .folders: TVFoldersView()
            }
        }
        .toolbar(.hidden, for: .tabBar)
    }
}

/// The user's own: the library's parts, what was played last, playlists and audiobooks.
struct TVHomeView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        if store.hasHomeContent || store.hasBrowseContent {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 48) {
                    tiles
                    if !store.recentlyPlayedSongs.isEmpty {
                        TVSongShelf(title: "最近播放", songs: store.recentlyPlayedSongs)
                    }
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

    private var tiles: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 32), count: 4), spacing: 32) {
            ForEach(TVLibraryPage.allCases.filter { $0 != .audiobooks || !store.audiobooks.isEmpty }, id: \.self) { page in
                NavigationLink(value: page) {
                    HStack(spacing: 20) {
                        Image(systemName: page.systemImage).frame(width: 48)
                        Text(page.title)
                        Spacer(minLength: 0)
                        if let count = count(page) {
                            Text("\(count)").font(.callout).monospacedDigit().opacity(0.6)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                }
                .buttonBorderShape(.roundedRectangle(radius: 24))
                .accessibilityIdentifier("library-\(page.rawValue)")
            }
        }
        .padding(.vertical, 12)
        .focusSection()
    }

    private func count(_ page: TVLibraryPage) -> Int? {
        switch page {
        case .songs: store.songs.count
        case .albums: store.albums.count
        case .artists: store.artists.count
        case .playlists: store.playlists.count
        case .audiobooks: store.audiobooks.count
        case .favorites: store.favoriteSongs.count
        case .search, .folders: nil
        }
    }
}

/// Something to play without knowing what: the picks of the day, what's new and what's played most.
struct TVDiscoverView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        if store.hasBrowseContent {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 48) {
                    if !store.dailyRecommendedSongs.isEmpty { daily }
                    if !store.recentlyAddedSongs.isEmpty { TVSongShelf(title: "最近添加", songs: store.recentlyAddedSongs) }
                    if !store.mostPlayedSongs.isEmpty { TVSongShelf(title: "最常播放", songs: store.mostPlayedSongs) }
                }
            }
            .scrollClipDisabled()
        } else {
            TVEmptyState(title: "暂无发现内容", systemImage: "safari")
        }
    }

    private var daily: some View {
        let songs = store.dailyRecommendedSongs
        return VStack(alignment: .leading, spacing: 32) {
            HStack(spacing: 28) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("每日推荐").font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                    Text("从你的资料库里挑的 \(songs.count) 首，每天更新").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                TVPlayButtons(songs: songs)
                Button("换一批", systemImage: "arrow.triangle.2.circlepath") { Task { await store.refreshDailyRecommendation() } }
            }
            .focusSection()
            TVSongShelf(title: nil, songs: songs)
        }
    }
}

struct TVSongsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        if store.songs.isEmpty {
            TVEmptyState(title: "暂无歌曲", systemImage: "music.note")
        } else {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 32) {
                    TVPlayButtons(songs: store.songs)
                    Spacer()
                    Text("\(store.songs.count) 首歌曲").foregroundStyle(.secondary)
                }
                .focusSection()
                TVSongList(songs: store.songs)
            }
        }
    }
}

struct TVFavoritesView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        if store.favoriteSongs.isEmpty {
            ContentUnavailableView("还没有喜欢的歌曲", systemImage: "star")
        } else {
            TVDetailPage(
                title: "我喜欢的", detail: "\(store.favoriteSongs.count) 首歌曲",
                artwork: store.favoriteSongs.first.flatMap { store.imageURL(for: $0, size: ArtworkPixelSize.large) }
            ) {
                TVPlayButtons(songs: store.favoriteSongs)
            } content: {
                TVSongList(songs: store.favoriteSongs)
            }
        }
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
                        .tvCard()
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
                        .tvCard(isRound: true)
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
        .tvCard()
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
        .tvCard()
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
                                .tvCard(isRound: true)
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
                                .tvCard()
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
