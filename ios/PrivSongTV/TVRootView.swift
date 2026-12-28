import SwiftUI

extension EnvironmentValues {
    /// Shows the player over whatever page started a song.
    @Entry var openPlayer: @MainActor () -> Void = {}
}

private enum TVTab: Hashable {
    case player, home, songs, albums, artists, playlists, audiobooks, search, settings
}

struct TVRootView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        if store.session == nil || store.isReauthenticating {
            TVSignInView()
        } else {
            TVMainView()
        }
    }
}

private struct TVMainView: View {
    @Environment(AppStore.self) private var store
    @Environment(PlayerController.self) private var player
    @State private var tab = TVTab.home
    @State private var showsPlayer = false

    var body: some View {
        @Bindable var store = store
        TabView(selection: $tab) {
            if player.currentSong != nil || player.restoredSong != nil {
                Tab("正在播放", systemImage: "play.circle", value: TVTab.player) { TVPlayerView() }
            }
            Tab("首页", systemImage: "house", value: TVTab.home) { TVPage { TVHomeView() } }
            Tab("歌曲", systemImage: "music.note", value: TVTab.songs) { TVPage { TVSongsView() } }
            Tab("专辑", systemImage: "square.stack", value: TVTab.albums) { TVPage { TVAlbumsView() } }
            Tab("艺人", systemImage: "music.mic", value: TVTab.artists) { TVPage { TVArtistsView() } }
            Tab("歌单", systemImage: "music.note.list", value: TVTab.playlists) { TVPage { TVPlaylistsView() } }
            if !store.audiobooks.isEmpty {
                Tab("有声书", systemImage: "book", value: TVTab.audiobooks) { TVPage { TVAudiobooksView() } }
            }
            Tab("搜索", systemImage: "magnifyingglass", value: TVTab.search, role: .search) { TVPage { TVSearchView() } }
            Tab("设置", systemImage: "gearshape", value: TVTab.settings) { TVPage { TVSettingsView() } }
        }
        .environment(\.openPlayer, { showsPlayer = true })
        .onPlayPauseCommand { player.togglePlayPauseFromRemote() }
        .fullScreenCover(isPresented: $showsPlayer) { TVPlayerView() }
        .alert("\(store.session?.kind.title ?? "") 登录已过期", isPresented: $store.isSessionExpiredPromptPresented) {
            Button("重新登录") { store.beginReauthentication() }
            Button("稍后", role: .cancel) {}
        } message: {
            Text("服务器不再接受当前的登录，需要重新登录才能播放和同步。已缓存的资料库仍可浏览。")
        }
    }
}

/// A tab's page with the detail pages it can lead to.
private struct TVPage<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        NavigationStack {
            content
                .navigationDestination(for: MusicAlbum.self) { TVAlbumView(album: $0) }
                .navigationDestination(for: MusicArtist.self) { TVArtistView(artist: $0) }
                .navigationDestination(for: MusicPlaylist.self) { TVPlaylistView(playlist: $0) }
                .navigationDestination(for: Audiobook.self) { TVAudiobookView(audiobook: $0) }
                .navigationDestination(for: MusicFolder.self) { TVFolderView(folder: $0) }
                .navigationDestination(for: TVSongCollection.self) { TVSongCollectionView(collection: $0) }
        }
    }
}
