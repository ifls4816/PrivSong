import SwiftUI

struct ListenNowView: View {
    @Environment(AppStore.self) private var store
    @Binding private var path: [HomeRoute]
    @State private var editingPlaylist: MusicPlaylist?
    @State private var playlistPendingDelete: MusicPlaylist?
    @State private var isShowingSettings = false
    /// 最近播放 as it was when 主页 last came on screen. Playing a song moves it to the top of
    /// the store's list at once; shown live, the list reshuffled under the finger with every
    /// tap. It catches up each time the page appears, comes back to the foreground or is
    /// pulled to refresh.
    @State private var recentlyPlayedShown: [EmbyAudioItem] = []
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(path: Binding<[HomeRoute]> = .constant([])) {
        _path = path
    }

    private var showsLibraryCategorySkeleton: Bool {
        !store.hasLibraryCategoryContent && store.isLoadingContent
    }

    private var showsPlaylistSkeleton: Bool {
        store.playlists.isEmpty && store.isLoadingContent
    }

    /// 最近播放 stays empty until the library has loaded, so while it loads a skeleton holds its
    /// place, when there is a play history to show.
    private var showsRecentlyPlayedSkeleton: Bool {
        recentlyPlayedShown.isEmpty && store.isLoadingContent && store.songs.isEmpty && !store.recentSongIds.isEmpty
    }

    private var showsHomeEmptyState: Bool {
        !store.hasHomeContent && !store.isLoadingContent
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if showsHomeEmptyState {
                        ContentUnavailableView {
                            Label("暂无资料库", systemImage: "music.note.list")
                        } description: {
                            Text(store.libraryStatus)
                        } actions: {
                            Button("重新加载") {
                                Task { await store.refreshLibrary() }
                            }
                            .buttonStyle(.borderedProminent)

                            Button("打开设置") {
                                isShowingSettings = true
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 120)
                    } else {
                        if showsLibraryCategorySkeleton {
                            LibraryCategorySkeletonSection()
                                .transition(.opacity)
                        } else if store.hasLibraryCategoryContent {
                            libraryCategorySection
                                .transition(.opacity)
                        }

                        if showsPlaylistSkeleton {
                            PlaylistShelfSkeleton()
                                .transition(.opacity)
                        } else if !store.playlists.isEmpty {
                            playlistSection
                                .transition(.opacity)
                        }

                        if !recentlyPlayedShown.isEmpty {
                            recentlyPlayedSection
                                .transition(.opacity)
                        } else if showsRecentlyPlayedSkeleton {
                            ListSkeletonSection(title: "最近播放")
                                .transition(.opacity)
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 16)
                // Loaded sections fade in over their skeletons instead of replacing them at once.
                .animation(.easeInOut(duration: 0.3), value: showsLibraryCategorySkeleton)
                .animation(.easeInOut(duration: 0.3), value: showsPlaylistSkeleton)
                .animation(.easeInOut(duration: 0.3), value: showsRecentlyPlayedSkeleton)
            }
            .refreshable {
                await store.refreshLibrary()
                recentlyPlayedShown = store.recentlyPlayedSongs
            }
            .onAppear {
                recentlyPlayedShown = store.recentlyPlayedSongs
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                recentlyPlayedShown = store.recentlyPlayedSongs
            }
            .onChange(of: store.recentlyPlayedSongs) { _, songs in
                // The first plays, or the library arriving after launch, show at once; after
                // that the order waits for the page to come back.
                if recentlyPlayedShown.isEmpty || songs.isEmpty {
                    recentlyPlayedShown = songs
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.musicPageBackground.ignoresSafeArea())
            .mainPageToolbar("主页")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isShowingSettings = true
                    } label: {
                        MainPageToolbarIcon(title: "设置", systemImage: "gearshape.fill")
                    }
                }
            }
            .sheet(isPresented: $isShowingSettings) {
                SheetPage("设置") {
                    SettingsView()
                }
                .environment(store)
            }
            .homeRouteDestinations()
            .playlistManagement(editing: $editingPlaylist, pendingDelete: $playlistPendingDelete)
        }
    }

    private var libraryCategorySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: LibraryCategoryGrid.columns(for: dynamicTypeSize), spacing: 12) {
                // System colours adapt to dark mode and Increase Contrast.
                NavigationLink(value: HomeRoute.songList(.allSongs)) {
                    LibraryCategoryCard(
                        title: "全部歌曲",
                        subtitle: "\(store.songs.count) 首",
                        icon: "music.note.list",
                        color: .blue
                    )
                }
                .buttonStyle(.pressableCard)

                NavigationLink(value: HomeRoute.songList(.favorites)) {
                    // A star, as on 喜欢 in the player and the song menus.
                    LibraryCategoryCard(
                        title: "我喜欢的",
                        subtitle: "\(store.favoriteSongs.count) 首",
                        icon: "star.fill",
                        color: Color.musicRed
                    )
                }
                .buttonStyle(.pressableCard)

                NavigationLink(value: HomeRoute.artists) {
                    LibraryCategoryCard(
                        title: "艺术家",
                        subtitle: "\(store.artists.count) 位",
                        icon: "music.mic",
                        color: .purple
                    )
                }
                .buttonStyle(.pressableCard)

                NavigationLink(value: HomeRoute.audiobooks) {
                    LibraryCategoryCard(
                        title: "有声书",
                        subtitle: "\(store.audiobooks.count) 本",
                        icon: "book.closed.fill",
                        color: .green
                    )
                }
                .buttonStyle(.pressableCard)
            }
        }
    }

    /// The first playlists as a shelf of tall covers; 查看全部 opens all of them.
    private var playlistSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "我的歌单", route: .playlists)

            CoverShelf {
                ForEach(store.orderedPlaylists.prefix(12)) { playlist in
                    PlaylistShelfCard(
                        playlist: playlist,
                        edit: { editingPlaylist = playlist },
                        delete: { playlistPendingDelete = playlist }
                    )
                }
            }
        }
    }

    /// The last 10 songs played, newest first; 查看全部 lists them all. Hidden until something
    /// has been played.
    private var recentlyPlayedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "最近播放", route: .songList(.recentlyPlayed))

            SongRowsCard(songs: recentlyPlayedShown, limit: 10)
        }
    }
}

/// A playlist on 主页's shelf: a square card filled with its covers, the name and song count laid
/// over its foot. Server playlists can be renamed or deleted from a long press.
private struct PlaylistShelfCard: View {
    @Environment(AppStore.self) private var store

    let playlist: MusicPlaylist
    let edit: () -> Void
    let delete: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous)
        let link = NavigationLink(value: HomeRoute.playlist(playlist.id)) {
            // Edge to edge, square-cornered: the card rounds its own corners.
            PlaylistArtworkGrid(artworkURLs: artworkURLs, gap: 0, cornerRadius: 0)
                .frame(width: CoverCardLayout.width, height: CoverCardLayout.width)
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(playlist.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                        Text("\(playlist.displaySongCount) 首")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.85))
                            .monospacedDigit()
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 30)
                    .padding(.bottom, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // A shade under the text, so it reads on any cover.
                    .background(
                        LinearGradient(colors: [.clear, .black.opacity(0.62)], startPoint: .top, endPoint: .bottom)
                    )
                }
                .clipShape(shape)
                .contentShape(shape)
                .accessibilityElement(children: .combine)
        }
        .buttonStyle(.pressableCard)

        if playlist.isServerEditable {
            link
                // The card itself is lifted for the menu, so there's no separate preview to scale.
                .contentShape(.contextMenuPreview, shape)
                .contextMenu {
                    PlaylistMenuItems(edit: edit, delete: delete)
                }
        } else {
            link
        }
    }

    /// The covers of the first four songs. With all four, `PlaylistArtworkGrid` covers the card
    /// with tiles about 75 pt across, so they are asked for at thumbnail size: asked for at cover
    /// size, the grids of a full shelf took up most of the image cache. With fewer, the first
    /// cover shows at the card's full size, alone or where a tile is missing, and a thumbnail
    /// stretched that far stays blurred; those are asked for at cover size.
    private var artworkURLs: [AuthenticatedURL] {
        let songs = playlist.songs.prefix(PlaylistArtworkGrid.tileCount)
        // Whether a song has a cover doesn't depend on the size asked for, so the thumbnails
        // tell how many covers there are.
        let thumbnails = songs.compactMap { store.imageURL(for: $0, size: ArtworkPixelSize.thumbnail) }
        guard thumbnails.count < PlaylistArtworkGrid.tileCount else { return thumbnails }
        return songs.compactMap { store.imageURL(for: $0, size: ArtworkPixelSize.cover) }
    }
}

/// The 我的歌单 shelf while the playlists load.
private struct PlaylistShelfSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("我的歌单")
                .font(.title2.bold())

            CoverShelf(isScrollDisabled: true) {
                ForEach(0..<4, id: \.self) { _ in
                    SkeletonBlock(cornerRadius: CornerRadius.card)
                        .frame(width: CoverCardLayout.width, height: CoverCardLayout.width)
                }
            }
        }
        .skeletonShimmer()
    }
}

/// 编辑 and 删除 for a server playlist, in the menus of the 主页 shelf and the 我的歌单 rows.
private struct PlaylistMenuItems: View {
    let edit: () -> Void
    let delete: () -> Void

    var body: some View {
        Button(action: edit) {
            Label("编辑", systemImage: "pencil")
        }

        Button(role: .destructive, action: delete) {
            Label("删除", systemImage: "trash")
        }
    }
}

/// 我的歌单: every playlist, opened from 查看全部 on 主页. Playlists can be dragged into the
/// order you like (long press, or 排序 in the bar); the order is kept on this device and used on
/// 主页 and in CarPlay too. A playlist opens by value (`HomeRoute.playlist`), like every page of a
/// tab, so the tab's path always matches what's on screen.
struct PlaylistLibraryView: View {
    @Environment(AppStore.self) private var store
    @State private var editingPlaylist: MusicPlaylist?
    @State private var playlistPendingDelete: MusicPlaylist?
    @State private var editMode: EditMode = .inactive
    @State private var moveFeedbackTrigger = 0

    var body: some View {
        let playlists = store.orderedPlaylists

        Group {
            if playlists.isEmpty {
                ContentUnavailableView("暂无歌单", systemImage: "music.note.list")
            } else {
                List {
                    Section {
                        ForEach(playlists) { playlist in
                            row(playlist)
                                // The row pads its own leading side; the trailing inset keeps
                                // the system chevron the same distance from the edge.
                                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 14))
                                .alignmentGuide(.listRowSeparatorLeading) { _ in ArtworkTitleRowLayout.separatorInset }
                        }
                        .onMove { source, destination in
                            store.movePlaylists(fromOffsets: source, toOffset: destination)
                            moveFeedbackTrigger += 1
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .environment(\.editMode, $editMode)
            }
        }
        .background(Color.musicPageBackground.ignoresSafeArea())
        .refreshable {
            await store.refreshLibrary()
        }
        .navigationTitle("我的歌单")
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            if playlists.count > 1 {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(editMode.isEditing ? "完成" : "排序") {
                        withAnimation(.snappy(duration: 0.2)) {
                            editMode = editMode.isEditing ? .inactive : .active
                        }
                    }
                }
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: moveFeedbackTrigger)
        .playlistManagement(editing: $editingPlaylist, pendingDelete: $playlistPendingDelete)
    }

    @ViewBuilder
    private func row(_ playlist: MusicPlaylist) -> some View {
        let artworkURLs = playlist.songs
            .prefix(4)
            .compactMap { store.imageURL(for: $0, size: ArtworkPixelSize.thumbnail) }
        // The list draws the link's chevron, so the row leaves out its own.
        let link = NavigationLink(value: HomeRoute.playlist(playlist.id)) {
            ArtworkTitleRow(title: playlist.name, subtitle: "\(playlist.displaySongCount) 首歌曲", showsChevron: false) {
                PlaylistArtworkGrid(artworkURLs: artworkURLs)
            }
        }
        .disabled(editMode.isEditing)

        if playlist.isServerEditable {
            link
                .contextMenu {
                    PlaylistMenuItems(edit: { editingPlaylist = playlist }, delete: { playlistPendingDelete = playlist })
                }
        } else {
            link
        }
    }
}

extension View {
    /// The rename sheet, the delete dialog and the error alert behind a playlist's 编辑 and 删除.
    fileprivate func playlistManagement(
        editing: Binding<MusicPlaylist?>,
        pendingDelete: Binding<MusicPlaylist?>
    ) -> some View {
        modifier(PlaylistManagement(editing: editing, pendingDelete: pendingDelete))
    }
}

private struct PlaylistManagement: ViewModifier {
    @Environment(AppStore.self) private var store
    @Binding var editing: MusicPlaylist?
    @Binding var pendingDelete: MusicPlaylist?
    @State private var errorMessage: String?
    @State private var isShowingError = false
    /// Bumped when a rename is saved or a playlist deleted. Fired from here rather than from the
    /// rename sheet, which closes as it saves.
    @State private var successFeedbackTrigger = 0

    private var isDeleteConfirmationPresented: Binding<Bool> {
        Binding {
            pendingDelete != nil
        } set: { isPresented in
            if !isPresented {
                pendingDelete = nil
            }
        }
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: $editing) { playlist in
                // One text field: half height keeps the list it edits in view.
                PlaylistEditSheet(playlist: playlist) {
                    successFeedbackTrigger += 1
                }
                .presentationDetents([.medium])
                .environment(store)
            }
            // A centred alert like the song delete's, so both destructive deletes ask the same way.
            // The playlist travels with the alert, so dismissing it can't clear it first.
            .alert(
                "删除歌单？",
                isPresented: isDeleteConfirmationPresented,
                presenting: pendingDelete
            ) { playlist in
                Button("删除", role: .destructive) {
                    Task { await delete(playlist) }
                }
                Button("取消", role: .cancel) {}
            } message: { playlist in
                Text("确定要删除「\(playlist.name)」吗？删除后将从 Emby 服务器移除该歌单。")
            }
            .alert("歌单编辑失败", isPresented: $isShowingError) {
                Button("好", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .sensoryFeedback(.error, trigger: isShowingError) { _, isShowing in isShowing }
            .sensoryFeedback(.success, trigger: successFeedbackTrigger)
    }

    private func delete(_ playlist: MusicPlaylist) async {
        do {
            try await store.deletePlaylist(playlistId: playlist.id)
            successFeedbackTrigger += 1
        } catch {
            errorMessage = error.localizedDescription
            isShowingError = true
        }
    }
}

/// Every page a tab pushes. Pages push by value, through `RouteLink` or by appending to the tab's
/// path: the path then matches the pages on screen, so the player's 前往专辑 and 前往艺术家 can
/// push onto it and a page opened twice can be told apart from a new one. The search tab is the
/// exception: its pages push as views (see `RouteLink`). Pages that show library data look it up
/// from the store by id, so they follow changes to it.
enum HomeRoute: Hashable {
    case songList(LibrarySongList)
    case artists
    case audiobooks
    case playlists
    case playlist(String)
    case artist(String)
    case album(String)
    case audiobook(String)
    case neteaseSource(NeteaseSource)
    case searchResults(SearchResultList)
}

/// The song lists a route opens: 主页's cards and 最近播放, 发现's sections and 搜索's 浏览.
enum LibrarySongList: Hashable {
    case allSongs
    case favorites
    case recentlyAdded
    case mostPlayed
    case recentlyPlayed
    case dailyRecommended

    var title: String {
        switch self {
        case .allSongs:
            return "全部歌曲"
        case .favorites:
            return "我喜欢的"
        case .recentlyAdded:
            return "最近添加"
        case .mostPlayed:
            return "最常播放"
        case .recentlyPlayed:
            return "最近播放"
        case .dailyRecommended:
            return "每日推荐"
        }
    }
}

extension View {
    /// Lets a tab's navigation stack show `HomeRoute`s. Every tab registers it, so the player's
    /// album and artist links push onto whichever tab is showing.
    func homeRouteDestinations() -> some View {
        modifier(HomeRouteDestinations())
    }
}

private struct HomeRouteDestinations: ViewModifier {
    func body(content: Content) -> some View {
        content
            .navigationDestination(for: HomeRoute.self) { route in
                HomeRouteDestination(route: route)
            }
    }
}

extension EnvironmentValues {
    /// Set on the search tab, whose links push their pages as views; see `RouteLink`.
    @Entry var pushesRoutesOffPath = false
}

/// A link to a route's page, pushed by value onto the tab's path. On the search tab
/// (`pushesRoutesOffPath`) it pushes the page as a view instead, leaving the path alone: a push
/// through the path changes the tab bar's state, and on the search tab, with its search field
/// active, that push lands without its slide while the pop back still animates.
struct RouteLink<Label: View>: View {
    @Environment(\.pushesRoutesOffPath) private var pushesOffPath
    let route: HomeRoute
    let label: Label

    init(route: HomeRoute, @ViewBuilder label: () -> Label) {
        self.route = route
        self.label = label()
    }

    var body: some View {
        if pushesOffPath {
            NavigationLink {
                HomeRouteDestination(route: route)
            } label: {
                label
            }
        } else {
            NavigationLink(value: route) {
                label
            }
        }
    }
}

/// The page a route opens. A view of its own, so the store data a page is looked up from is read
/// in this view's body and the page follows changes to it.
struct HomeRouteDestination: View {
    @Environment(AppStore.self) private var store
    let route: HomeRoute

    var body: some View {
        switch route {
        case .songList(let list):
            LibrarySongListPage(list: list)
        case .artists:
            ArtistLibraryView()
        case .audiobooks:
            AudiobookLibraryView()
        case .playlists:
            PlaylistLibraryView()
        case .playlist(let id):
            PlaylistDetailLoaderView(playlistID: id)
        case .artist(let id):
            if let artist = store.artists.first(where: { $0.id == id }) {
                ArtistDetailView(artist: artist)
            } else {
                ContentUnavailableView("艺术家不可用", systemImage: "music.mic")
            }
        case .album(let id):
            if let album = store.albums.first(where: { $0.id == id }) {
                AlbumDetailView(album: album)
            } else {
                ContentUnavailableView("专辑不可用", systemImage: "square.stack")
            }
        case .audiobook(let id):
            if let audiobook = store.audiobooks.first(where: { $0.id == id }) {
                AudiobookDetailView(audiobook: audiobook)
            } else {
                ContentUnavailableView("有声书不可用", systemImage: "book.closed")
            }
        case .neteaseSource(let source):
            NeteaseSourceView(source: source)
        case .searchResults(let list):
            SearchResultListPage(list: list)
        }
    }
}

/// A song list opened by `HomeRoute.songList`.
private struct LibrarySongListPage: View {
    @Environment(AppStore.self) private var store
    let list: LibrarySongList

    var body: some View {
        switch list {
        case .allSongs:
            SongListView(title: list.title, songs: store.songs)
        case .favorites:
            SongListView(title: list.title, songs: store.favoriteSongs, showsEmptyStatus: false)
        case .recentlyAdded:
            SongListView(title: list.title, songs: store.recentlyAddedSongs)
        case .mostPlayed:
            SongListView(title: list.title, songs: store.mostPlayedSongs)
        case .recentlyPlayed:
            RecentlyPlayedListView()
        case .dailyRecommended:
            DailyRecommendationListView()
        }
    }
}

/// 最近播放 in full. Like the 主页 section, it keeps the order it had when it came on screen:
/// playing a song moves it to the top of the store's list at once, which would reshuffle the
/// rows under the finger.
private struct RecentlyPlayedListView: View {
    @Environment(AppStore.self) private var store
    @State private var songs: [EmbyAudioItem]?

    var body: some View {
        SongListView(
            title: LibrarySongList.recentlyPlayed.title,
            songs: songs ?? store.recentlyPlayedSongs,
            showsEmptyStatus: false
        )
        .onAppear {
            songs = store.recentlyPlayedSongs
        }
    }
}

private struct PlaylistEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppStore.self) private var store

    let playlist: MusicPlaylist
    /// Called once the new name is saved, just before the sheet closes.
    let onSaved: () -> Void

    @State private var name: String
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(playlist: MusicPlaylist, onSaved: @escaping () -> Void) {
        self.playlist = playlist
        self.onSaved = onSaved
        _name = State(initialValue: playlist.name)
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool {
        !trimmedName.isEmpty && trimmedName != playlist.name && !isSaving
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("名称") {
                    TextField("歌单名称", text: $name)
                        .textInputAutocapitalization(.never)
                        .submitLabel(.done)
                        // Return saves, as the 完成 key promises; `save()` checks the name first.
                        .onSubmit {
                            Task { await save() }
                        }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("编辑歌单")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) {
                        dismiss()
                    }
                    .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button(role: .confirm) {
                            Task { await save() }
                        }
                        .disabled(!canSave)
                    }
                }
            }
        }
    }

    private func save() async {
        guard canSave else { return }

        isSaving = true
        errorMessage = nil
        defer { isSaving = false }

        do {
            try await store.renamePlaylist(playlistId: playlist.id, name: trimmedName)
            onSaved()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct PlaylistDetailLoaderView: View {
    @Environment(AppStore.self) private var store
    let playlistID: String

    @State private var isLoading = true
    @State private var errorMessage: String?
    /// Set once the songs have loaded, so coming back to the page (from an album opened in it,
    /// say) doesn't fetch them again. Pull to refresh still does.
    @State private var hasLoaded = false

    private var playlist: MusicPlaylist? {
        store.playlists.first { $0.id == playlistID }
    }

    /// The page had its songs and lost them: a refresh found the playlist changed on the server.
    private var needsReload: Bool {
        guard hasLoaded, let playlist else { return false }
        return playlist.isServerEditable && !playlist.hasCompleteSongList
    }

    private var title: String {
        playlist?.name ?? "歌单"
    }

    var body: some View {
        Group {
            if let playlist, playlist.hasCompleteSongList {
                SongListView(title: playlist.name, songs: playlist.songs)
                    .refreshable { await loadSongs() }
            } else if isLoading || (needsReload && errorMessage == nil) {
                ProgressView()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.musicPageBackground.ignoresSafeArea())
                    .navigationTitle(title)
                    .toolbarTitleDisplayMode(.inline)
            } else if let errorMessage {
                ContentUnavailableView("歌单加载失败", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
                    .background(Color.musicPageBackground.ignoresSafeArea())
                    .navigationTitle(title)
                    .toolbarTitleDisplayMode(.inline)
            } else {
                ContentUnavailableView("歌单不可用", systemImage: "music.note.list")
                    .background(Color.musicPageBackground.ignoresSafeArea())
                    .navigationTitle(title)
                    .toolbarTitleDisplayMode(.inline)
            }
        }
        .task(id: playlistID) {
            guard !hasLoaded else { return }
            await loadSongs()
        }
        .task(id: needsReload) {
            guard needsReload else { return }
            await loadSongs()
        }
    }

    private func loadSongs() async {
        guard let playlist, playlist.isServerEditable else {
            isLoading = false
            return
        }

        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            // An edit made to any playlist meanwhile discards what was fetched: fetch it again.
            for _ in 0..<3 {
                _ = try await store.loadPlaylistSongsIfNeeded(playlistId: playlistID)
                if self.playlist?.hasCompleteSongList != false { break }
            }
            if self.playlist?.hasCompleteSongList == false {
                errorMessage = "歌单刚刚有改动，请返回后重新打开。"
            }
            hasLoaded = true
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// A playlist's artwork: its first cover alone, or up to four in a 2×2 grid. The 我的歌单 rows
/// space the tiles apart and round the grid like a cover; the 主页 shelf sets `gap` and
/// `cornerRadius` to 0, so the tiles meet edge to edge and the card rounds the corners.
struct PlaylistArtworkGrid: View {
    /// How many covers fill the grid. With fewer, the first one, drawn at the grid's full size
    /// behind the tiles, shows where a tile is missing.
    static let tileCount = 4

    let artworkURLs: [AuthenticatedURL]
    var gap: CGFloat = 2
    /// The outer corners; nil rounds them like a cover of the grid's size.
    var cornerRadius: CGFloat?

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let edge = min(size.width, size.height)
            let tile = max((edge - gap) / 2, 0)
            let radius = cornerRadius ?? CornerRadius.artwork(edge)
            // The tiles only soften the gaps between them; the outer clip rounds the corners.
            let tileRadius = gap > 0 ? radius / 4 : 0

            ZStack {
                ArtworkView(url: artworkURLs.first, cornerRadius: radius)

                if artworkURLs.count > 1 {
                    VStack(spacing: gap) {
                        HStack(spacing: gap) {
                            artworkTile(at: 0, size: tile, cornerRadius: tileRadius)
                            artworkTile(at: 1, size: tile, cornerRadius: tileRadius)
                        }
                        HStack(spacing: gap) {
                            artworkTile(at: 2, size: tile, cornerRadius: tileRadius)
                            artworkTile(at: 3, size: tile, cornerRadius: tileRadius)
                        }
                    }
                    .frame(width: tile * 2 + gap, height: tile * 2 + gap)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
    }

    @ViewBuilder
    private func artworkTile(at index: Int, size: CGFloat, cornerRadius: CGFloat) -> some View {
        if artworkURLs.indices.contains(index) {
            ArtworkView(url: artworkURLs[index], cornerRadius: cornerRadius, showsPlaceholder: false)
                .frame(width: size, height: size)
        } else {
            Color.clear
                .frame(width: size, height: size)
        }
    }
}

struct BrowseView: View {
    @Environment(AppStore.self) private var store
    @Binding private var path: [HomeRoute]

    init(path: Binding<[HomeRoute]> = .constant([])) {
        _path = path
    }

    private var showsBrowseSkeleton: Bool {
        !store.hasBrowseContent && store.isLoadingContent
    }

    private var showsHero: Bool {
        !store.dailyRecommendedSongs.isEmpty
    }

    /// The hero, or its skeleton while the library loads.
    private var showsHeroArea: Bool {
        showsHero || showsBrowseSkeleton
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if showsHero {
                        DiscoverHero(songs: store.dailyRecommendedSongs)
                            .transition(.opacity)
                    } else if showsBrowseSkeleton {
                        DiscoverHeroSkeleton()
                            .transition(.opacity)
                    }

                    browseContent
                        .padding(.horizontal, 18)
                        .padding(.top, showsHeroArea ? 22 : 14)
                        .padding(.bottom, 16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // Rises over the foot of the hero like a sheet.
                        .background(
                            Color.musicPageBackground,
                            in: UnevenRoundedRectangle(
                                topLeadingRadius: DiscoverHero.contentOverlap,
                                topTrailingRadius: DiscoverHero.contentOverlap,
                                style: .continuous
                            )
                        )
                        .padding(.top, showsHeroArea ? -DiscoverHero.contentOverlap : 0)
                }
                .animation(.easeInOut(duration: 0.3), value: showsHero)
            }
            .headerPageChrome(title: "发现")
            .refreshable {
                await store.refreshLibrary()
            }
            .scrollContentBackground(.hidden)
            .background(Color.musicPageBackground.ignoresSafeArea())
            .homeRouteDestinations()
        }
    }

    private var browseContent: some View {
        VStack(alignment: .leading, spacing: 26) {
            if showsBrowseSkeleton {
                BrowseSkeletonContent()
                    .transition(.opacity)
            } else if !store.hasBrowseContent {
                ContentUnavailableView {
                    Label("暂无发现内容", systemImage: "sparkles")
                } description: {
                    Text(store.libraryStatus)
                } actions: {
                    Button("重新加载") {
                        Task { await store.refreshLibrary() }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 120)
            } else {
                if !store.recentlyAddedSongs.isEmpty {
                    RecentAddedSection()
                        .transition(.opacity)
                }
                if !store.mostPlayedSongs.isEmpty {
                    MostPlayedSection()
                        .transition(.opacity)
                }
            }
        }
        // The loaded sections fade in over the skeleton instead of replacing it at once.
        .animation(.easeInOut(duration: 0.3), value: showsBrowseSkeleton)
    }
}

/// 发现's 每日推荐 list. 刷新 in the bar, as on the 云音乐 每日推荐, swaps in another set from the
/// library, which then stays for the rest of the day.
private struct DailyRecommendationListView: View {
    @Environment(AppStore.self) private var store
    /// Bumped once 刷新 has swapped in the new list.
    @State private var refreshFeedbackTrigger = 0

    var body: some View {
        SongListView(title: "每日推荐", songs: store.dailyRecommendedSongs)
            // The refreshed list crossfades in; its rows are keyed by song.
            .animation(.easeInOut(duration: 0.35), value: store.dailyRecommendedSongs.map(\.id))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task {
                            await store.refreshDailyRecommendation()
                            refreshFeedbackTrigger += 1
                        }
                    } label: {
                        if store.isRefreshingDailyRecommendation {
                            ProgressView()
                        } else {
                            Label("刷新", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(store.isRefreshingDailyRecommendation || store.songs.isEmpty)
                }
            }
            .sensoryFeedback(.success, trigger: refreshFeedbackTrigger)
    }
}

/// The top of 发现: today's 每日推荐 across the page's full width, running up under the status
/// bar on the first song's cover colors spread into a vivid mesh. Tapping it opens the list;
/// 播放 plays it.
private struct DiscoverHero: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let songs: [EmbyAudioItem]

    /// How far the page's content rises over the hero's foot.
    static let contentOverlap: CGFloat = 28

    var body: some View {
        // At accessibility sizes the covers give their room to the text, which wraps freely.
        let isLargeText = dynamicTypeSize.isAccessibilitySize

        PlayableLinkCard(route: .songList(.dailyRecommended)) {
            recommendation(isLargeText: isLargeText)
        } playButton: {
            playButton
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 26 + Self.contentOverlap)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .bottom) {
            // Taller than the hero, so pulling the page down shows more of it rather than a gap.
            backdrop
                .padding(.top, -DiscoverHero.overscrollReach)
        }
    }

    /// How far the backdrop reaches above the hero, for pulling the page down.
    static let overscrollReach: CGFloat = 600

    private var caption: String {
        "每日推荐 · " + Date.now.formatted(.dateTime.month(.defaultDigits).day())
    }

    private var subtitle: String {
        let artist = songs.first?.artistLine.trimmingCharacters(in: .whitespaces) ?? ""
        return artist.isEmpty ? "\(songs.count) 首" : "\(artist) 等 \(songs.count) 首"
    }

    private func recommendation(isLargeText: Bool) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(caption)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                Text(songs.first?.name ?? "每日推荐")
                    .font(.title.weight(.heavy))
                    .foregroundStyle(.white)
                    .lineLimit(isLargeText ? nil : 2)
                    .minimumScaleFactor(0.82)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(isLargeText ? nil : 1)
                playLabel
                    .overlaidButtonPlaceholder()
                    .padding(.top, 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !isLargeText {
                coverStack
            }
        }
        .contentShape(Rectangle())
    }

    private var playLabel: some View {
        HStack(spacing: 6) {
            Image(systemName: "play.fill")
                .font(.caption.weight(.bold))
            Text("播放")
        }
        .font(.subheadline.weight(.bold))
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .contentShape(Capsule())
    }

    private var playButton: some View {
        Button {
            guard let song = songs.first else { return }
            // From the first song, in order, whatever shuffle or repeat was on: the card's 播放
            // means "play this list". `shuffle: false` also sets the player to 顺序播放.
            store.play(song: song, in: songs, shuffle: false)
        } label: {
            playLabel
                .glassEffect(.clear.interactive(), in: Capsule())
                // The capsule is about 38 pt tall; its tappable area is 44.
                .minimumHitTarget()
        }
        .buttonStyle(.plain)
        .disabled(songs.isEmpty)
        .accessibilityLabel("播放每日推荐")
    }

    /// The first song's cover colors as a vivid mesh, with a shade behind the text so white type
    /// reads on a pale cover.
    private var backdrop: some View {
        ZStack {
            LinearGradient(
                colors: ThemeRed.heroFallback,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            if let song = songs.first {
                // The size the stack asks for, so the cover is loaded once for both.
                CoverMeshWash(url: store.imageURL(for: song, size: ArtworkPixelSize.cover), topReach: Self.overscrollReach)
            }
            LinearGradient(
                colors: [.black.opacity(0.22), .black.opacity(0.06), .clear],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        .clipped()
    }

    private var coverStack: some View {
        let coverRadius = CornerRadius.artwork(116)
        let coverShape = RoundedRectangle(cornerRadius: coverRadius, style: .continuous)

        return ZStack {
            ForEach(Array(songs.prefix(3).enumerated()), id: \.element.id) { index, song in
                ArtworkView(url: store.imageURL(for: song, size: ArtworkPixelSize.cover), cornerRadius: coverRadius)
                    .frame(width: 116, height: 116)
                    .overlay {
                        coverShape.strokeBorder(.white.opacity(0.35), lineWidth: 0.8)
                    }
                    .rotationEffect(.degrees(Double(index - 1) * 7))
                    .offset(x: CGFloat(index) * -18, y: CGFloat(index - 1) * 18)
                    .shadow(color: .black.opacity(0.24), radius: 16, y: 9)
                    // The first songs lie on top of the later ones.
                    .zIndex(Double(3 - index))
            }
        }
        .frame(width: 134, height: 178)
    }
}

/// A cover's colors spread into a mesh gradient: the cover is averaged over a 3×3 grid and each
/// cell, made more vivid, colors the matching point of the mesh. Cleaner and brighter than
/// blurring the cover, which muddies its colors together. `topReach` is how much of the view's
/// top lies above the visible header (for pulling down); the cover's top row fills it.
private struct CoverMeshWash: View {
    let url: AuthenticatedURL?
    let topReach: CGFloat
    @State private var colors: [Color]?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let colors {
                    MeshGradient(
                        width: 3,
                        height: 4,
                        points: Self.points(topReach: topReach, height: proxy.size.height),
                        colors: [colors[0], colors[1], colors[2]] + colors
                    )
                    .transition(.opacity)
                }
            }
        }
        .task(id: url) {
            await loadColors()
        }
    }

    /// Four rows: the reach above the header in the cover's top colors, then the cover's three
    /// rows over the header itself.
    private static func points(topReach: CGFloat, height: CGFloat) -> [SIMD2<Float>] {
        let start = height > 0 ? Float(min(max(topReach / height, 0), 0.9)) : 0
        let rows: [Float] = [0, start, start + (1 - start) * 0.5, 1]
        let columns: [Float] = [0, 0.5, 1]
        return rows.flatMap { y in columns.map { x in SIMD2<Float>(x, y) } }
    }

    private func loadColors() async {
        guard let url, let image = await ArtworkLoader.shared.image(for: url), !Task.isCancelled else { return }
        let samples = await Task.detached(priority: .userInitiated) {
            image.cgImage.flatMap(CoverColorSampler.vividGrid)
        }.value
        guard let samples, !Task.isCancelled else { return }
        withAnimation(.easeInOut(duration: 0.4)) {
            colors = samples.map { Color(red: $0.red, green: $0.green, blue: $0.blue) }
        }
    }
}

/// Reads a cover's colors for `CoverMeshWash`.
private enum CoverColorSampler {
    struct RGB: Sendable {
        var red: Double
        var green: Double
        var blue: Double
    }

    /// The mesh's nine colors, left to right and top to bottom, from the cover's two strongest
    /// hues rather than its average, which muddied into brown or grey. Every pixel votes for its
    /// hue, weighted by how colourful and bright it is; the winner and a second hue at least 60°
    /// away (or, failing one, a neighbour of the winner) are pushed to vivid tones. The left
    /// column, where the text sits, gets deep shades so white type still reads; the right, by
    /// the covers, stays bright. A cover without colour gets the theme red and a warm coral.
    static func vividGrid(from cgImage: CGImage) -> [RGB]? {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(
            data: &pixels,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))

        let bucketCount = 12
        var weights = [Double](repeating: 0, count: bucketCount)
        var sums = [RGB](repeating: RGB(red: 0, green: 0, blue: 0), count: bucketCount)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let color = RGB(
                red: Double(pixels[index]) / 255,
                green: Double(pixels[index + 1]) / 255,
                blue: Double(pixels[index + 2]) / 255
            )
            let tone = hsb(color)
            guard tone.saturation > 0.18, tone.brightness > 0.18 else { continue }
            let weight = tone.saturation * tone.saturation * tone.brightness
            let bucket = min(Int(tone.hue * Double(bucketCount)), bucketCount - 1)
            weights[bucket] += weight
            sums[bucket].red += color.red * weight
            sums[bucket].green += color.green * weight
            sums[bucket].blue += color.blue * weight
        }

        func average(_ bucket: Int) -> RGB {
            let weight = weights[bucket]
            return RGB(red: sums[bucket].red / weight, green: sums[bucket].green / weight, blue: sums[bucket].blue / weight)
        }

        func hueDistance(_ a: Int, _ b: Int) -> Int {
            let difference = abs(a - b)
            return min(difference, bucketCount - difference)
        }

        let ranked = weights.indices.filter { weights[$0] > 0 }.sorted { weights[$0] > weights[$1] }
        let primary: RGB
        let secondary: RGB
        if let first = ranked.first, weights.reduce(0, +) > Double(side * side) * 0.02 {
            primary = average(first)
            if let second = ranked.dropFirst().first(where: {
                hueDistance($0, first) >= 2 && weights[$0] > weights[first] * 0.12
            }) {
                secondary = average(second)
            } else {
                var shifted = hsb(primary)
                shifted.hue = (shifted.hue + 0.07).truncatingRemainder(dividingBy: 1)
                secondary = rgb(hue: shifted.hue, saturation: shifted.saturation, brightness: shifted.brightness)
            }
        } else {
            let red = ThemeRed.musicRedComponents
            primary = RGB(red: red.red, green: red.green, blue: red.blue)
            secondary = RGB(red: 1.0, green: 0.42, blue: 0.34)
        }

        let main = tone(primary, saturation: 0.72...1, brightness: 0.62...0.86)
        let accent = tone(secondary, saturation: 0.7...1, brightness: 0.66...0.9)
        let light = tone(primary, saturation: 0.55...0.9, brightness: 0.8...0.94)
        let deep = tone(primary, saturation: 0.75...1, brightness: 0.32...0.4)
        let deepAccent = tone(secondary, saturation: 0.7...1, brightness: 0.38...0.48)
        return [
            accent, main, light,
            deep, main, accent,
            deep, deepAccent, main
        ]
    }

    /// `color` made vivid: its saturation lifted into `saturation` and its brightness held in
    /// `brightness`, keeping its hue.
    private static func tone(
        _ color: RGB,
        saturation: ClosedRange<Double>,
        brightness: ClosedRange<Double>
    ) -> RGB {
        let source = hsb(color)
        let lifted = min(max(source.saturation * 1.25, saturation.lowerBound), saturation.upperBound)
        let held = min(max(source.brightness, brightness.lowerBound), brightness.upperBound)
        return rgb(hue: source.hue, saturation: lifted, brightness: held)
    }

    private static func mix(_ a: RGB, _ b: RGB, amount: Double) -> RGB {
        RGB(
            red: a.red + (b.red - a.red) * amount,
            green: a.green + (b.green - a.green) * amount,
            blue: a.blue + (b.blue - a.blue) * amount
        )
    }

    private static func hsb(_ color: RGB) -> (hue: Double, saturation: Double, brightness: Double) {
        let maximum = max(color.red, color.green, color.blue)
        let minimum = min(color.red, color.green, color.blue)
        let delta = maximum - minimum
        var hue = 0.0
        if delta > 0 {
            if maximum == color.red {
                hue = ((color.green - color.blue) / delta).truncatingRemainder(dividingBy: 6)
            } else if maximum == color.green {
                hue = (color.blue - color.red) / delta + 2
            } else {
                hue = (color.red - color.green) / delta + 4
            }
            hue /= 6
            if hue < 0 { hue += 1 }
        }
        return (hue, maximum > 0 ? delta / maximum : 0, maximum)
    }

    private static func rgb(hue: Double, saturation: Double, brightness: Double) -> RGB {
        let sector = hue * 6
        let chroma = brightness * saturation
        let x = chroma * (1 - abs(sector.truncatingRemainder(dividingBy: 2) - 1))
        let m = brightness - chroma
        let components: (Double, Double, Double)
        switch Int(sector) % 6 {
        case 0: components = (chroma, x, 0)
        case 1: components = (x, chroma, 0)
        case 2: components = (0, chroma, x)
        case 3: components = (0, x, chroma)
        case 4: components = (x, 0, chroma)
        default: components = (chroma, 0, x)
        }
        return RGB(red: components.0 + m, green: components.1 + m, blue: components.2 + m)
    }
}

private struct LibraryCategoryCard: View {
    let title: String
    let subtitle: String
    let icon: String
    let color: Color

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(color, in: RoundedRectangle(cornerRadius: CornerRadius.iconTile(44), style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    // The count rolls to its new value as the library loads or changes.
                    .contentTransition(.numericText())
                    .animation(.default, value: subtitle)
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 78, alignment: .leading)
        .background(Color.musicCardBackground, in: RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// The columns of the 主页 category grid: two, or one at accessibility text sizes, where two
/// cards side by side leave their titles no room.
private enum LibraryCategoryGrid {
    static func columns(for dynamicTypeSize: DynamicTypeSize) -> [GridItem] {
        Array(repeating: GridItem(.flexible()), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
    }
}

private struct LibraryCategorySkeletonSection: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        LazyVGrid(columns: LibraryCategoryGrid.columns(for: dynamicTypeSize), spacing: 12) {
            ForEach(0..<4, id: \.self) { _ in
                LibraryCategorySkeletonCard()
            }
        }
        .skeletonShimmer()
    }
}

private struct LibraryCategorySkeletonCard: View {
    var body: some View {
        HStack(spacing: 12) {
            SkeletonBlock(cornerRadius: CornerRadius.iconTile(44))
                .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 8) {
                SkeletonBlock(cornerRadius: 5)
                    .frame(width: 74, height: 15)
                SkeletonBlock(cornerRadius: 4)
                    .frame(width: 46, height: 11)
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 78, alignment: .leading)
        .background(Color.musicCardBackground, in: RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous))
    }
}

/// A card of song rows shown while they load: 最近播放 on 主页, 最常播放 on 发现 and 我喜欢的 on
/// 云音乐. Without a title, the title is a placeholder too.
struct ListSkeletonSection: View {
    var title: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if let title {
                    Text(title)
                        .font(.title2.bold())
                } else {
                    SkeletonBlock(cornerRadius: 7)
                        .frame(width: 112, height: 24)
                }
                Spacer()
                SkeletonBlock(cornerRadius: 5)
                    .frame(width: 64, height: 14)
            }

            VStack(spacing: 0) {
                ForEach(0..<5, id: \.self) { index in
                    SongSkeletonRow()

                    if index < 4 {
                        Divider()
                            .padding(.leading, 68)
                            .padding(.trailing, 12)
                    }
                }
            }
            .background(Color.musicCardBackground, in: RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous))
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity)
        .skeletonShimmer()
    }
}

/// A song row's shape: cover, title and artist, the time with the quality tag under it.
private struct SongSkeletonRow: View {
    var body: some View {
        HStack(spacing: 12) {
            SkeletonBlock(cornerRadius: CornerRadius.artwork(44))
                .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 7) {
                SkeletonBlock(cornerRadius: 5)
                    .frame(width: 128, height: 14)
                SkeletonBlock(cornerRadius: 4)
                    .frame(width: 72, height: 11)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 6) {
                SkeletonBlock(cornerRadius: 4)
                    .frame(width: 30, height: 11)
                SkeletonBlock(cornerRadius: 4)
                    .frame(width: 48, height: 13)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private struct BrowseSkeletonContent: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            HorizontalMusicSkeletonSection()
            ListSkeletonSection()
        }
    }
}

/// 发现's header while the library loads: the hero's text, button and covers as placeholder
/// blocks on a soft wash, reaching up under the status bar like the hero.
private struct DiscoverHeroSkeleton: View {
    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                SkeletonBlock(cornerRadius: 4)
                    .frame(width: 96, height: 12)
                SkeletonBlock(cornerRadius: 8)
                    .frame(width: 170, height: 30)
                SkeletonBlock(cornerRadius: 5)
                    .frame(width: 110, height: 14)
                SkeletonBlock(cornerRadius: 18)
                    .frame(width: 84, height: 36)
                    .padding(.top, 8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            ZStack {
                SkeletonBlock(cornerRadius: CornerRadius.artwork(116))
                    .frame(width: 116, height: 116)
                    .rotationEffect(.degrees(7))
                    .offset(x: -18, y: 18)
                SkeletonBlock(cornerRadius: CornerRadius.artwork(116))
                    .frame(width: 116, height: 116)
                    .rotationEffect(.degrees(-7))
                    .offset(x: 0, y: -18)
            }
            .frame(width: 134, height: 178)
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 26 + DiscoverHero.contentOverlap)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .bottom) {
            Color.musicRed.opacity(0.08)
                .padding(.top, -DiscoverHero.overscrollReach)
        }
        .skeletonShimmer()
    }
}

struct HorizontalMusicSkeletonSection: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                SkeletonBlock(cornerRadius: 7)
                    .frame(width: 112, height: 24)
                Spacer()
                SkeletonBlock(cornerRadius: 5)
                    .frame(width: 64, height: 14)
            }

            CoverShelf(isScrollDisabled: true) {
                ForEach(0..<4, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 7) {
                        SkeletonBlock(cornerRadius: CornerRadius.artwork(CoverCardLayout.width))
                            .frame(width: CoverCardLayout.width, height: CoverCardLayout.width)
                        VStack(alignment: .leading, spacing: 5) {
                            SkeletonBlock(cornerRadius: 5)
                                .frame(width: 116, height: 14)
                            SkeletonBlock(cornerRadius: 4)
                                .frame(width: 82, height: 11)
                        }
                        .padding(.horizontal, CoverCardLayout.captionInset)
                    }
                    .frame(width: CoverCardLayout.width, alignment: .leading)
                }
            }
        }
        .skeletonShimmer()
    }
}

/// A placeholder shape while content loads. Its highlight is its share of the one band of light
/// that `skeletonShimmer()` sweeps across the screen (see `SkeletonShimmer`), so a skeleton has to
/// sit inside a view with that modifier to shimmer; outside one, and with Reduce Motion, it stays
/// still.
struct SkeletonBlock: View {
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.skeletonShimmerTime) private var shimmerTime

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        shape
            .fill(Color.secondary.opacity(0.13))
            .overlay {
                if let shimmerTime {
                    LinearGradient(
                        colors: [
                            .clear,
                            // A white sweep that reads well on light cards is glaring on dark ones.
                            Color.white.opacity(colorScheme == .dark ? 0.08 : 0.34),
                            .clear
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    // The same band on every block, whatever its size: stretched past the block's
                    // top and bottom so the lean leaves no gaps there.
                    .frame(width: SkeletonShimmer.bandWidth)
                    .scaleEffect(x: 1, y: SkeletonShimmer.bandStretch)
                    .rotationEffect(SkeletonShimmer.tilt)
                    // Moved to where the band is on screen at this moment, measured without a
                    // GeometryReader for each block.
                    .visualEffect { effect, proxy in
                        effect.offset(x: SkeletonShimmer.bandOffset(at: shimmerTime, from: proxy.frame(in: .global)))
                    }
                }
            }
            .clipShape(shape)
            .accessibilityHidden(true)
    }
}

/// The skeleton's shimmer: one band of light sweeping left to right across the screen, of which
/// every `SkeletonBlock` draws the part that falls on it. Where the band is comes from the clock
/// and from where the block is on screen, not from an animation of each block's own, so every
/// block on screen shows the same band at the same speed, however wide the block and whenever it
/// appeared. (Each block once ran its own sweep across its own width, so a small tag crawled
/// while a wide bar raced, and they never lined up.)
enum SkeletonShimmer {
    /// How fast the band crosses the screen, in points a second.
    static let speed: CGFloat = 360
    /// The distance from one band to the next. Wider than a phone, so a band crosses on its own
    /// with a short pause before the next; a wider screen has two on it at once.
    static let spacing: CGFloat = 600
    static let bandWidth: CGFloat = 96
    /// How far the band leans, its top ahead of its foot.
    static let tilt = Angle.degrees(18)
    /// How much taller than its block the band is drawn, so that leaning it leaves no gaps.
    static let bandStretch: CGFloat = 2.4
    /// A soft sweep doesn't need the clock to tick more often than this.
    static let tickInterval: TimeInterval = 1.0 / 60

    /// How much further right the band's top runs for each point up the screen.
    private static let lean = CGFloat(tan(tilt.radians))

    /// Where the nearest band is at `time`, as an offset from the centre of a block whose frame
    /// on screen is `frame`.
    static func bandOffset(at time: TimeInterval, from frame: CGRect) -> CGFloat {
        let period = Double(spacing / speed)
        let travelled = CGFloat(time.truncatingRemainder(dividingBy: period)) * speed
        // Higher up the screen, the leaning band is further along.
        var offset = (travelled - frame.midX - frame.midY * lean).truncatingRemainder(dividingBy: spacing)
        // The nearest band: within half the spacing either side. The bands either side are
        // then too far off for any block to show.
        if offset < -spacing / 2 {
            offset += spacing
        } else if offset >= spacing / 2 {
            offset -= spacing
        }
        return offset
    }
}

extension EnvironmentValues {
    /// The clock the skeleton shimmer runs on, set by `skeletonShimmer()`; nil while it isn't
    /// running.
    @Entry var skeletonShimmerTime: TimeInterval? = nil
}

extension View {
    /// Runs the shimmer of the skeleton blocks inside: one clock for all of them, which only ticks
    /// while `isActive` and stops with Reduce Motion, leaving the blocks still. Every skeleton's
    /// clock reads the same time, so separate skeletons on one screen shimmer as one.
    func skeletonShimmer(isActive: Bool = true) -> some View {
        modifier(SkeletonShimmerClock(isActive: isActive))
    }
}

private struct SkeletonShimmerClock: ViewModifier {
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var runs: Bool {
        isActive && !reduceMotion
    }

    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval: SkeletonShimmer.tickInterval, paused: !runs)) { context in
            content
                .environment(\.skeletonShimmerTime, runs ? context.date.timeIntervalSinceReferenceDate : nil)
        }
    }
}

struct RecentAddedSection: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: "最近添加", route: .songList(.recentlyAdded))

            CoverShelf {
                ForEach(store.recentlyAddedSongs.prefix(10)) { song in
                    CompactMusicCard(
                        title: song.name,
                        subtitle: song.artistLine,
                        imageURL: store.imageURL(for: song, size: ArtworkPixelSize.cover)
                    ) {
                        store.play(song: song, in: store.recentlyAddedSongs)
                    }
                }
            }
        }
    }
}

struct MostPlayedSection: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "最常播放", route: .songList(.mostPlayed))

            SongRowsCard(songs: store.mostPlayedSongs, limit: 10)
        }
    }
}

/// A section's title, on 主页, 发现, 云音乐 and 搜索. With a `route`, 查看全部 on the far side
/// opens the whole list; while `isSearching`, 搜索中 takes its place.
struct SectionHeader: View {
    let title: String
    var route: HomeRoute?
    var isSearching = false

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if isSearching {
                ProgressView()
                    .controlSize(.small)
                Text("搜索中")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if let route {
                RouteLink(route: route) {
                    // The text is about 20 pt tall; its tappable area is 44, without
                    // making the header any taller.
                    seeAllLabel
                        .minimumHitTarget()
                }
            }
        }
    }

    private var seeAllLabel: some View {
        HStack(spacing: 4) {
            Text("查看全部")
            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Color.musicRed)
    }
}

/// The cover cards in a row (我的歌单, 最近添加, 私人雷达).
enum CoverCardLayout {
    /// The width of a card on a `CoverShelf`, and of its square cover.
    static let width: CGFloat = 150
    /// The gap between the cards on a `CoverShelf`.
    static let spacing: CGFloat = 12
    /// The title and subtitle sit in from the cover's edge, where its rounded corner begins, so
    /// the text reads as part of the card instead of hanging off the cover's side.
    static let captionInset: CGFloat = 6
}

/// A row of cover cards that scrolls sideways and comes to rest with a card at its leading
/// edge: the 我的歌单 and 最近添加 shelves and their skeletons. One container, so the shelves
/// can't drift apart in their gap or in how they stop; their cards are `CoverCardLayout.width`
/// wide. The cards run past the page's margins as they scroll.
struct CoverShelf<Content: View>: View {
    /// For a skeleton, which has nothing to scroll to.
    let isScrollDisabled: Bool
    let content: Content

    init(isScrollDisabled: Bool = false, @ViewBuilder content: () -> Content) {
        self.isScrollDisabled = isScrollDisabled
        self.content = content()
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: CoverCardLayout.spacing) {
                content
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollDisabled(isScrollDisabled)
        .scrollClipDisabled()
    }
}

struct CompactMusicCard: View {
    let title: String
    let subtitle: String
    let imageURL: AuthenticatedURL?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 7) {
                ArtworkView(url: imageURL, cornerRadius: CornerRadius.artwork(CoverCardLayout.width))
                    .frame(width: CoverCardLayout.width, height: CoverCardLayout.width)
                    .shadow(color: .black.opacity(0.10), radius: 10, y: 5)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, CoverCardLayout.captionInset)
            }
            .frame(width: CoverCardLayout.width, alignment: .leading)
        }
        .buttonStyle(.pressableCard)
    }
}
