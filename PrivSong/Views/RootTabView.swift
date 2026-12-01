import SwiftUI
import UIKit

struct RootTabView: View {
    @Environment(AppStore.self) private var store
    @State private var isPlayerExpanded = false
    @State private var playerSources = MiniPlayerSources()
    @State private var selectedTab: AppTab = .home
    /// Each tab's navigation stack, so the player can push onto the tab that's showing.
    @State private var paths: [AppTab: [HomeRoute]] = [:]

    var body: some View {
        tabs
            .fullScreenCover(isPresented: $isPlayerExpanded) {
                NowPlayingView(
                    sources: playerSources,
                    close: { presentPlayer(false) },
                    onOpenAlbum: openAlbum,
                    onOpenArtist: openArtist
                )
                .presentationBackground(.clear)
                .preferredColorScheme(.dark)
                .interactiveDismissDisabled()
            }
            .fullScreenCover(isPresented: isSignInPresented) {
                SignInView()
                    .interactiveDismissDisabled()
            }
            .onAppear {
                switch store.startPage {
                case .home:
                    selectedTab = .home
                case .browse:
                    selectedTab = .browse
                case .netease:
                    selectedTab = .netease
                }
            }
            .alert("收藏同步失败", isPresented: favoriteErrorBinding) {
                Button("好") {
                    store.favoriteErrorMessage = nil
                }
            } message: {
                Text(store.favoriteErrorMessage ?? "")
            }
    }

    /// Sign-in covers the app whenever there's no session; it dismisses itself once connected.
    private var isSignInPresented: Binding<Bool> {
        Binding {
            store.session == nil
        } set: { _ in }
    }

    private var favoriteErrorBinding: Binding<Bool> {
        Binding {
            store.favoriteErrorMessage != nil
        } set: { isPresented in
            if !isPresented {
                store.favoriteErrorMessage = nil
            }
        }
    }

    @ViewBuilder
    private var tabs: some View {
        baseTabs
            .tabViewBottomAccessory {
                miniPlayerAccessory
            }
    }

    private var miniPlayerAccessory: some View {
        MiniPlayerView(sources: playerSources) { presentPlayer(true) }
    }

    private func presentPlayer(_ presented: Bool) {
        // The player animates its own contents. A system slide would move both endpoints.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { isPlayerExpanded = presented }
    }

    private var baseTabs: some View {
        TabView(selection: $selectedTab) {
            Tab("主页", systemImage: "house.fill", value: AppTab.home) {
                ListenNowView(path: path(for: .home))
            }

            Tab("发现", systemImage: "safari.fill", value: AppTab.browse) {
                BrowseView(path: path(for: .browse))
            }

            Tab("云音乐", systemImage: "music.note.square.stack.fill", value: AppTab.netease) {
                NeteaseHomeView(path: path(for: .netease))
            }

            Tab("搜索", systemImage: "magnifyingglass", value: AppTab.search, role: .search) {
                SearchView(path: path(for: .search))
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewSearchActivation(.searchTabSelection)
    }

    /// Passes on the transaction of whoever changes the path (a link, a button), so a push keeps
    /// its animation instead of landing as a plain state change.
    private func path(for tab: AppTab) -> Binding<[HomeRoute]> {
        Binding {
            paths[tab] ?? []
        } set: { newPath, transaction in
            withTransaction(transaction) {
                paths[tab] = newPath
            }
        }
    }

    private func openAlbum(for song: EmbyAudioItem) -> Bool {
        // Album and artist pages list the Emby library, which has no NetEase songs.
        guard song.netease == nil,
              song.album?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return false }
        openFromPlayer(.album(song.albumGroupId))
        return true
    }

    private func openArtist(for song: EmbyAudioItem) -> Bool {
        guard song.netease == nil else { return false }
        let artist = song.artists?.first?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? song.albumArtist?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? ""
        guard !artist.isEmpty else { return false }
        openFromPlayer(.artist(artist))
        return true
    }

    /// Pushes the page onto the tab that's showing, the way Music does, rather than switching to
    /// 主页. The push happens unanimated while the player still covers the tab, so the page is
    /// already in place as the player slides away; nothing flashes in between. When the tab
    /// already shows that page, the player just closes onto it instead of stacking a copy.
    private func openFromPlayer(_ route: HomeRoute) {
        if paths[selectedTab]?.last != route {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                paths[selectedTab, default: []].append(route)
            }
        }
    }
}

private enum AppTab: Hashable {
    case home
    case browse
    case netease
    case search
}
