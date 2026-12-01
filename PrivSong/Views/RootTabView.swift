import SwiftUI
import UIKit

struct RootTabView: View {
    @Environment(AppStore.self) private var store
    @State private var isPlayerExpanded = false
    @State private var selectedTab: AppTab = .home
    /// Each tab's navigation stack, so the player can push onto the tab that's showing.
    @State private var paths: [AppTab: [HomeRoute]] = [:]

    var body: some View {
        tabs
            .sheet(isPresented: $isPlayerExpanded) {
                // The player page paints its own opaque background, so the default sheet is kept.
                NowPlayingView(
                    onOpenAlbum: openAlbum,
                    onOpenArtist: openArtist
                )
                // White on the cover's colors in either appearance; this sheet only.
                .preferredColorScheme(.dark)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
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
        MiniPlayerView {
            isPlayerExpanded = true
        }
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

    private func openAlbum(for song: EmbyAudioItem) {
        // Album and artist pages list the Emby library, which has no NetEase songs.
        guard song.netease == nil,
              song.album?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return }
        openFromPlayer(.album(song.albumGroupId))
    }

    private func openArtist(for song: EmbyAudioItem) {
        guard song.netease == nil else { return }
        let artist = song.artists?.first?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? song.albumArtist?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? ""
        guard !artist.isEmpty else { return }
        openFromPlayer(.artist(artist))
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
        // Next turn of the run loop, so the dismissal keeps its own animation instead of
        // sharing the push's unanimated transaction.
        DispatchQueue.main.async {
            isPlayerExpanded = false
        }
    }
}

private enum AppTab: Hashable {
    case home
    case browse
    case netease
    case search
}
