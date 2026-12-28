import SwiftUI
import UIKit

struct RootTabView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    private struct PlayerPresentation: Identifiable {
        let id = UUID()
        let tabColorScheme: ColorScheme
        let keepsHeaderAppearance: Bool
    }
    @State private var playerPresentation: PlayerPresentation?
    @State private var playerSources = MiniPlayerSources()
    @State private var playerCover = PlayerCover()
    @State private var selectedTab: AppTab = .home
    /// Each tab's navigation stack, so the player can push onto the tab that's showing.
    @State private var paths: [AppTab: [HomeRoute]] = [:]

    var body: some View {
        tabs
            .environment(\.colorScheme, playerPresentation?.tabColorScheme ?? colorScheme)
            .modifier(PlayerCoverEnvironment(cover: playerCover))
            .accessibilityHidden(playerPresentation != nil)
            .overlay {
                if let presentation = playerPresentation {
                    NowPlayingView(
                        sources: playerSources,
                        sourceColorScheme: presentation.tabColorScheme,
                        keepsHeaderAppearance: presentation.keepsHeaderAppearance,
                        close: {
                            // A tap on the mini player during the last frames can open it again.
                            guard playerPresentation?.id == presentation.id else { return }
                            playerPresentation = nil
                        },
                        onOpenAlbum: openAlbum,
                        onOpenArtist: openArtist,
                        onCoverChange: { covers in
                            playerCover.isComplete = covers
                        }
                    )
                    .id(presentation.id)
                    .environment(\.colorScheme, .dark)
                    .accessibilityAddTraits(.isModal)
                    .transition(.identity)
                }
            }
            .alert("\(store.session?.kind.title ?? "") 登录已过期", isPresented: sessionExpiredBinding) {
                Button("重新登录") {
                    store.beginReauthentication()
                }
                Button("稍后", role: .cancel) {}
            } message: {
                Text("服务器不再接受当前的登录，需要重新登录才能播放和同步。已缓存的资料库仍可浏览。")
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

    /// Sign-in covers the app whenever there's no session, and after 「重新登录」 for an expired
    /// one; it dismisses itself once connected.
    private var isSignInPresented: Binding<Bool> {
        Binding {
            store.session == nil || store.isReauthenticating
        } set: { _ in }
    }

    private var sessionExpiredBinding: Binding<Bool> {
        Binding {
            store.isSessionExpiredPromptPresented
        } set: { isPresented in
            if !isPresented {
                store.isSessionExpiredPromptPresented = false
            }
        }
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
        MiniPlayerView(sources: playerSources) {
            let atRoot = paths[selectedTab, default: []].isEmpty
            let hasHeader = (selectedTab == .browse && !store.dailyRecommendedSongs.isEmpty)
                || (selectedTab == .netease && store.netease.isSignedIn)
            playerPresentation = PlayerPresentation(
                tabColorScheme: playerPresentation?.tabColorScheme ?? colorScheme,
                keepsHeaderAppearance: atRoot && hasHeader
            )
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

    private func openAlbum(for song: AudioItem) -> Bool {
        if openAudiobook(for: song) { return true }
        // Album and artist pages list the server's library, which has no NetEase songs.
        guard song.netease == nil,
              song.album?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return false }
        openFromPlayer(.album(song.albumGroupId))
        return true
    }

    private func openArtist(for song: AudioItem) -> Bool {
        if openAudiobook(for: song) { return true }
        guard song.netease == nil else { return false }
        let artist = song.artists?.first?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? song.albumArtist?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? ""
        guard !artist.isEmpty else { return false }
        openFromPlayer(.artist(artist))
        return true
    }

    /// Album and artist pages list music only; an episode's page is its book.
    private func openAudiobook(for song: AudioItem) -> Bool {
        guard let id = store.audiobookID(for: song) else { return false }
        openFromPlayer(.audiobook(id))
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

extension EnvironmentValues {
    /// True while the full player covers the tabs completely. The tabs stay live under it (it's an
    /// overlay, and hiding them would break the mini player's measurements), so animations in them
    /// pause on this and pick up again as soon as the player starts to move off.
    @Entry var isCoveredByPlayer = false
}

/// Whether the full player covers the tabs completely, as `NowPlayingView` reports it. An object of
/// its own, read only by `PlayerCoverEnvironment`, so a change reaches just the views that read
/// `isCoveredByPlayer` instead of rebuilding `RootTabView` and every tab as a drag begins.
@MainActor @Observable
private final class PlayerCover {
    var isComplete = false
}

private struct PlayerCoverEnvironment: ViewModifier {
    let cover: PlayerCover

    func body(content: Content) -> some View {
        content.environment(\.isCoveredByPlayer, cover.isComplete)
    }
}
