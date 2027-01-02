import SwiftUI

/// The NetEase account's 每日推荐, 私人雷达 and 我喜欢的, or a QR code to sign in with.
struct TVNeteaseView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let netease = store.netease
        ZStack {
            if netease.isSignedIn {
                lists(netease).transition(.opacity)
            } else {
                TVNeteaseSignInView().transition(.opacity)
            }
        }
        .fadesIn(when: netease.isSignedIn)
        .alert("云音乐登录提示", isPresented: Binding(
            get: { netease.loginNotice != nil },
            set: { if !$0 { netease.loginNotice = nil } }
        )) {
            Button("重新登录") { if netease.isSignedIn { netease.signOut() } }
            Button("稍后", role: .cancel) {}
        } message: {
            Text(netease.loginNotice ?? "")
        }
    }

    private func lists(_ netease: NeteaseStore) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 48) {
                HStack(spacing: 24) {
                    ArtworkView(url: netease.profile?.avatarURL.map { AuthenticatedURL(url: $0, artworkCacheScope: "netease") }, cornerRadius: 44)
                        .frame(width: 88, height: 88)
                    Text(netease.profile?.nickname ?? "云音乐用户").font(.title3.weight(.semibold)).lineLimit(1)
                    Spacer()
                    Button("刷新", systemImage: "arrow.clockwise") { Task { await netease.refreshAll() } }
                        .buttonStyle(.tvCapsule)
                }
                .focusSection()
                ForEach(NeteaseSource.allCases) { TVNeteaseShelf(source: $0) }
            }
        }
        .scrollClipDisabled()
        // Outside the view's lifetime, so opening one list while the others still load doesn't
        // cancel them.
        .onAppear { load(netease) }
        .onChange(of: scenePhase) { _, phase in
            // 每日推荐 and 私人雷达 change overnight while the app sits in the background.
            if phase == .active { load(netease) }
        }
    }

    private func load(_ netease: NeteaseStore) {
        Task { await netease.loadAllIfNeeded() }
    }
}

/// One of the lists as a row of cards, the first leading to all of it.
private struct TVNeteaseShelf: View {
    @Environment(AppStore.self) private var store
    let source: NeteaseSource

    var body: some View {
        let state = store.netease.state(for: source)
        let songs = store.netease.songList(for: source).playableSongs
        TVShelf(title: source.title) {
            if state.songs.isEmpty {
                TVNeteaseEmptyState(source: source).frame(minHeight: TVLayout.card).transition(.opacity)
            } else {
                NavigationLink(value: source) {
                    TVCardLabel(title: "查看全部", detail: "\(state.songs.count) 首", artwork: nil, badge: source.badge)
                }
                .tvCard()
                .accessibilityIdentifier("netease-\(source.rawValue)")
                ForEach(songs.prefix(20)) { TVSongCard(song: $0, songs: songs).transition(.opacity) }
            }
        }
        .fadesIn(when: state.songs.isEmpty)
    }
}

private extension NeteaseSource {
    /// What the card leading to the list shows for a cover.
    var badge: TVCardBadge {
        switch self {
        case .daily:
            TVCardBadge(content: .text(String(Calendar.current.component(.day, from: .now))), colors: [ThemeRed.netease, ThemeRed.neteaseDeep])
        case .radar:
            TVCardBadge(content: .symbol("dot.radiowaves.left.and.right"), colors: [
                Color(red: 0.10, green: 0.52, blue: 0.58), Color(red: 0.06, green: 0.33, blue: 0.46)
            ])
        case .likes:
            TVCardBadge(content: .symbol("heart.fill"), colors: [ThemeRed.coral, ThemeRed.netease])
        }
    }
}

/// Every song of one list.
struct TVNeteaseListView: View {
    @Environment(AppStore.self) private var store
    let source: NeteaseSource

    var body: some View {
        let netease = store.netease
        let state = netease.state(for: source)
        let list = netease.songList(for: source)
        TVDetailPage(
            title: source.title, detail: state.errorMessage ?? "\(list.songs.count) 首歌曲",
            artwork: list.songs.first.flatMap { store.imageURL(for: $0, size: ArtworkPixelSize.large) }
        ) {
            TVPlayButtons(songs: list.playableSongs)
            Button(state.isLoading ? "正在刷新…" : "刷新", systemImage: "arrow.clockwise") { Task { await netease.refresh(source) } }
                .disabled(state.isLoading)
        } content: {
            if list.songs.isEmpty {
                TVNeteaseEmptyState(source: source).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).clipped()
            } else {
                TVSongList(songs: list.songs, unavailableIds: list.unavailableIds, libraryIds: list.libraryIds)
            }
        }
        .onAppear { Task { await netease.loadIfNeeded(source) } }
    }
}

/// A list with no songs to show: still loading, or why and a way to try again.
private struct TVNeteaseEmptyState: View {
    @Environment(AppStore.self) private var store
    @Environment(\.isPresented) private var isPresented
    let source: NeteaseSource

    var body: some View {
        let state = store.netease.state(for: source)
        if state.isLoading || (!state.hasLoaded && state.errorMessage == nil) {
            TVCardsSkeleton().skeletonShimmer().accessibilityLabel("正在载入").holdsFocus(isPresented)
        } else {
            HStack(spacing: 32) {
                Text(state.errorMessage ?? (source == .likes ? "还没有红心歌曲。" : "云音乐这次没有返回歌曲。"))
                    .foregroundStyle(.secondary)
                Button("重新加载") { Task { await store.netease.refresh(source) } }.buttonStyle(.tvCapsule)
            }
        }
    }
}

private struct TVNeteaseSignInView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @State private var login = NeteaseLogin()
    @State private var attempt = UUID()

    var body: some View {
        HStack(spacing: 110) {
            ZStack {
                RoundedRectangle(cornerRadius: 32, style: .continuous).fill(.white)
                if let image = login.image {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .padding(36)
                        .opacity(login.needsNewCode ? 0.15 : 1)
                        .transition(.opacity)
                        .accessibilityLabel("云音乐登录二维码")
                } else if login.errorMessage == nil {
                    ProgressView().tint(.gray)
                } else {
                    Image(systemName: "qrcode").font(.system(size: 120)).foregroundStyle(.gray)
                }
            }
            .frame(width: 520, height: 520)
            .animation(.easeInOut(duration: 0.3), value: login.image)
            .animation(.easeInOut(duration: 0.3), value: login.needsNewCode)
            VStack(alignment: .leading, spacing: 32) {
                Text("登录云音乐").font(.title2.weight(.bold))
                Text("用手机上的网易云音乐扫描二维码并确认，就能在电视上听你的每日推荐、私人雷达和「我喜欢的」。")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 8) {
                    Text(login.statusText).font(.headline)
                        .contentTransition(.opacity)
                        .animation(.easeInOut(duration: 0.25), value: login.statusText)
                    if let note = login.connectionNote, login.errorMessage == nil {
                        Text(note).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Button("刷新二维码", systemImage: "arrow.clockwise") { attempt = UUID() }
                    .buttonStyle(.tvCapsule)
            }
            .frame(maxWidth: 760, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: attempt) { await login.run(in: store.netease) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await login.checkNow(in: store.netease) } }
        }
    }
}
