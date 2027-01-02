import SwiftUI

extension EnvironmentValues {
    /// Shows the player over whatever page started a song.
    @Entry var openPlayer: @MainActor () -> Void = {}
}

private enum TVTab: Hashable {
    case player, home, discover, netease, settings
}

struct TVRootView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let needsSignIn = store.session == nil || store.isReauthenticating
        ZStack {
            if needsSignIn {
                TVSignInView().transition(.opacity)
            } else {
                TVMainView().transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.35), value: needsSignIn)
    }
}

private struct TVMainView: View {
    @Environment(AppStore.self) private var store
    @Environment(PlayerController.self) private var player
    @State private var tab = TVTab.home
    @State private var showsPlayer = false
    @State private var opening: Task<Void, Never>?

    var body: some View {
        @Bindable var store = store
        TabView(selection: $tab) {
            Tab("正在播放", systemImage: "play.circle", value: TVTab.player) { TVPlayerView() }
            Tab("首页", systemImage: "house", value: TVTab.home) { TVPage { TVHomeView() } }
            Tab("发现", systemImage: "safari", value: TVTab.discover) { TVPage { TVDiscoverView() } }
            Tab("云音乐", systemImage: "music.note.square.stack", value: TVTab.netease) { TVPage { TVNeteaseView() } }
            Tab("设置", systemImage: "gearshape", value: TVTab.settings) { TVPage { TVSettingsView() } }
        }
        .environment(\.openPlayer, { showsPlayer = true })
        .onPlayPauseCommand { player.togglePlayPauseFromRemote() }
        .fullScreenCover(isPresented: $showsPlayer) { TVPlayerView { showsPlayer = false } }
        .onOpenURL { url in
            guard let link = TopShelfLink(url) else { return }
            opening?.cancel()
            opening = Task { await play(link) }
        }
        .alert("\(store.session?.kind.title ?? "") 登录已过期", isPresented: $store.isSessionExpiredPromptPresented) {
            Button("重新登录") { store.beginReauthentication() }
            Button("稍后", role: .cancel) {}
        } message: {
            Text("服务器不再接受当前的登录，需要重新登录才能播放和同步。已缓存的资料库仍可浏览。")
        }
    }

    /// Plays what was picked on the home screen. Started for it, the app has yet to read its library.
    private func play(_ link: TopShelfLink) async {
        let deadline = ContinuousClock.now + .seconds(30)
        while store.topShelfPlayback(for: link) == nil, !store.hasLoadedInitialContent || store.isLoadingContent,
              ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
        }
        guard let playback = store.topShelfPlayback(for: link) else { return }
        if player.currentSong?.id != playback.song.id {
            store.play(song: playback.song, in: playback.songs)
        } else if !player.isPlaying {
            player.resume()
        }
        showsPlayer = true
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
                .navigationDestination(for: TVLibraryPage.self) { TVLibraryPageView(page: $0) }
                .navigationDestination(for: NeteaseSource.self) { TVNeteaseListView(source: $0) }
        }
    }
}
