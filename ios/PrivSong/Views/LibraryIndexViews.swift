import SwiftUI

/// Every artist, opened from 主页. An artist opens by value (`HomeRoute.artist`), so the tab's
/// path matches what's on screen; the list draws the link's chevron, so the row leaves out its
/// own.
struct ArtistLibraryView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        IndexedLibraryView(
            title: "艺术家",
            emptyTitle: "暂无艺术家",
            emptyIcon: "music.mic",
            sections: store.artistSections
        ) { artist in
            NavigationLink(value: HomeRoute.artist(artist.id)) {
                ArtworkTitleRow(title: artist.name, subtitle: "\(artist.songs.count) 首歌曲", showsChevron: false) {
                    ArtistArtworkView(url: artist.representativeSong.flatMap { store.imageURL(for: $0, size: ArtworkPixelSize.thumbnail) })
                }
            }
        }
    }
}

/// Every audiobook, opened from 主页; a book opens by value (`HomeRoute.audiobook`), as artists do.
struct AudiobookLibraryView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        IndexedLibraryView(
            title: "有声书",
            emptyTitle: "暂无有声书",
            emptyIcon: "book.closed",
            sections: store.audiobookSections
        ) { audiobook in
            NavigationLink(value: HomeRoute.audiobook(audiobook.id)) {
                ArtworkTitleRow(
                    title: audiobook.title,
                    subtitle: audiobook.author,
                    detail: store.audiobookListSubtitle(for: audiobook),
                    showsChevron: false,
                    artworkURL: audiobook.representativeEpisode.flatMap { store.imageURL(for: $0, size: ArtworkPixelSize.thumbnail) }
                )
            }
        }
    }
}

private struct IndexedLibraryView<Item: Identifiable, Row: View>: View {
    let title: String
    let emptyTitle: String
    let emptyIcon: String
    let sections: [IndexedSection<Item>]
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        Group {
            if sections.isEmpty {
                ContentUnavailableView(emptyTitle, systemImage: emptyIcon)
            } else {
                // System inset-grouped sections instead of hand-drawn rounded rows and dividers;
                // rows are identified by id so state stays attached to the right item on refresh.
                List {
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.items) { item in
                                row(item)
                                    // The row pads its own leading side; the trailing inset
                                    // keeps the system chevron the same distance from the edge.
                                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 14))
                                    .alignmentGuide(.listRowSeparatorLeading) { _ in ArtworkTitleRowLayout.separatorInset }
                            }
                        } header: {
                            Text(section.title)
                        }
                        .sectionIndexLabel(section.title)
                    }
                }
                .listStyle(.insetGrouped)
                .listSectionIndexVisibility(.visible)
            }
        }
        .navigationTitle(title)
        .toolbarTitleDisplayMode(.inline)
    }
}

/// A list row with 58 pt artwork, a title, a line or two under it and a chevron: the rows of the
/// artist, audiobook, folder and 我的歌单 lists, and the artist and album results in 搜索. One row
/// for all of them, so an artist looks the same in 搜索 as in 艺术家. Its text is styled like the
/// song rows': a semibold title over a caption.
struct ArtworkTitleRow<Artwork: View>: View {
    let title: String
    let subtitle: String
    /// A third line, in red: how far an audiobook has been listened to.
    let detail: String?
    /// Off for a navigation link in a system list, which draws the chevron itself.
    let showsChevron: Bool
    let artwork: Artwork

    init(
        title: String,
        subtitle: String,
        detail: String? = nil,
        showsChevron: Bool = true,
        @ViewBuilder artwork: () -> Artwork
    ) {
        self.title = title
        self.subtitle = subtitle
        self.detail = detail
        self.showsChevron = showsChevron
        self.artwork = artwork()
    }

    var body: some View {
        HStack(spacing: ArtworkTitleRowLayout.artworkSpacing) {
            artwork
                .frame(width: ArtworkTitleRowLayout.artworkSize, height: ArtworkTitleRowLayout.artworkSize)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                if let detail {
                    Text(detail)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color.musicRed)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if showsChevron {
                // Gray like the system's disclosure chevrons; red is kept for things to tap.
                Image(systemName: "chevron.right")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, ArtworkTitleRowLayout.horizontalInset)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

extension ArtworkTitleRow where Artwork == ArtworkView {
    @MainActor
    init(
        title: String,
        subtitle: String,
        detail: String? = nil,
        showsChevron: Bool = true,
        artworkURL: AuthenticatedURL?
    ) {
        self.init(title: title, subtitle: subtitle, detail: detail, showsChevron: showsChevron) {
            ArtworkView(url: artworkURL, cornerRadius: ArtworkTitleRowLayout.artworkCornerRadius)
        }
    }
}

enum ArtworkTitleRowLayout {
    /// The row's side inset. The row carries it, not the list or card around it.
    static let horizontalInset: CGFloat = 14
    static let artworkSize: CGFloat = 58
    static let artworkSpacing: CGFloat = 12
    static let artworkCornerRadius = CornerRadius.artwork(artworkSize)
    /// Where the separator between two rows starts, from the row's leading edge: under the
    /// title, past the inset, the artwork and the gap after it.
    static let separatorInset = horizontalInset + artworkSize + artworkSpacing
}

/// The separator between two `ArtworkTitleRow`s on a card: from under the title to the far
/// side's inset, as between song rows.
struct ArtworkTitleRowDivider: View {
    var body: some View {
        Divider()
            .padding(.leading, ArtworkTitleRowLayout.separatorInset)
            .padding(.trailing, ArtworkTitleRowLayout.horizontalInset)
    }
}

/// An artist's picture in a row or card, round as artist pictures are across iOS. Artists here
/// have no picture of their own, so it's the cover of one of their songs, as on the artist's
/// page; without one it shows the note of any missing cover. Shared, so an artist looks the same
/// in 艺术家 and in 搜索.
struct ArtistArtworkView: View {
    let url: AuthenticatedURL?

    var body: some View {
        ArtworkView(url: url, cornerRadius: 0)
            .clipShape(Circle())
    }
}

struct MusicFolderLibraryView: View {
    @Environment(AppStore.self) private var store

    @State private var folders: [MusicFolder] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    /// Set once the folders have loaded, so coming back from a folder doesn't fetch them again.
    /// Pull to refresh and 重新加载 still do.
    @State private var hasLoaded = false

    var body: some View {
        Group {
            if isLoading, folders.isEmpty {
                ProgressView()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.musicPageBackground.ignoresSafeArea())
            } else if let errorMessage, folders.isEmpty {
                RealtimeLoadErrorView(
                    title: "文件夹加载失败",
                    systemImage: "exclamationmark.triangle",
                    message: errorMessage
                ) {
                    Task { await loadFolders() }
                }
            } else if folders.isEmpty {
                ContentUnavailableView("暂无文件夹", systemImage: "folder")
                    .background(Color.musicPageBackground.ignoresSafeArea())
            } else {
                folderList
            }
        }
        .navigationTitle("文件夹")
        .toolbarTitleDisplayMode(.inline)
        .task {
            guard !hasLoaded else { return }
            await loadFolders()
        }
    }

    private var folderList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(folders.enumerated()), id: \.element.id) { index, folder in
                    NavigationLink {
                        MusicFolderSongSelectionView(folder: folder)
                    } label: {
                        ArtworkTitleRow(title: folder.name, subtitle: "文件夹") {
                            // Takes a cover's place, so it rounds like one.
                            ZStack {
                                RoundedRectangle(cornerRadius: ArtworkTitleRowLayout.artworkCornerRadius, style: .continuous)
                                    .fill(Color.musicRed.opacity(0.12))
                                Image(systemName: "folder.fill")
                                    .font(.system(size: 26, weight: .semibold))
                                    .foregroundStyle(Color.musicRed)
                            }
                        }
                    }
                    .buttonStyle(.plain)

                    if index < folders.count - 1 {
                        ArtworkTitleRowDivider()
                    }
                }
            }
            .background(Color.musicCardBackground, in: RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous))
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 24)
        }
        .scrollContentBackground(.hidden)
        .background(Color.musicPageBackground.ignoresSafeArea())
        .refreshable {
            await loadFolders()
        }
    }

    private func loadFolders() async {
        guard !isLoading else { return }

        isLoading = true
        errorMessage = nil
        do {
            folders = try await store.fetchRealtimeMusicFolders()
            hasLoaded = true
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

private struct MusicFolderSongSelectionView: View {
    @Environment(AppStore.self) private var store
    let folder: MusicFolder

    @State private var songs: [AudioItem] = []
    @State private var selectedSongIds: Set<String> = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var isShowingPlaylistWriter = false
    @State private var successMessage: String?
    @State private var isShowingSuccess = false
    /// Set once the songs have loaded, so the page doesn't fetch them again each time it comes
    /// back on screen. Pull to refresh and 重新加载 still do.
    @State private var hasLoaded = false

    private var selectedSongs: [AudioItem] {
        songs.filter { selectedSongIds.contains($0.id) }
    }

    private var isAllSelected: Bool {
        !songs.isEmpty && selectedSongIds.count == songs.count
    }

    var body: some View {
        Group {
            if isLoading, songs.isEmpty {
                ProgressView()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.musicPageBackground.ignoresSafeArea())
            } else if let errorMessage, songs.isEmpty {
                RealtimeLoadErrorView(
                    title: "歌曲加载失败",
                    systemImage: "exclamationmark.triangle",
                    message: errorMessage
                ) {
                    Task { await loadSongs() }
                }
            } else if songs.isEmpty {
                ContentUnavailableView("暂无歌曲", systemImage: "music.note")
                    .background(Color.musicPageBackground.ignoresSafeArea())
            } else {
                songSelectionContent
            }
        }
        .navigationTitle(folder.name)
        .toolbarTitleDisplayMode(.inline)
        .task {
            guard !hasLoaded else { return }
            await loadSongs()
        }
        .sheet(isPresented: $isShowingPlaylistWriter) {
            RealtimePlaylistWriterSheet(selectedSongs: selectedSongs) { message in
                successMessage = message
                isShowingSuccess = true
                selectedSongIds = []
            }
            .environment(store)
        }
        .alert("写入完成", isPresented: $isShowingSuccess) {
            Button("好", role: .cancel) {}
        } message: {
            Text(successMessage ?? "")
        }
    }

    private var songSelectionContent: some View {
        // A system multi-select list draws the selection circles, row highlight and VoiceOver
        // selected state. Selecting is all this page does, so edit mode stays on.
        List(songs, selection: $selectedSongIds) { song in
            // The song rows' layout; the list draws the selection circle and the row insets.
            SongRowContent(
                song: song,
                imageURL: store.imageURL(for: song, size: ArtworkPixelSize.thumbnail),
                includesRowPadding: false
            )
        }
        .listStyle(.insetGrouped)
        .environment(\.editMode, .constant(.active))
        .refreshable {
            await loadSongs(refreshes: true)
        }
        // A system bottom toolbar gets Liquid Glass for free, instead of a hand-built bar
        // layering custom glass, fills and shadows.
        .toolbar {
            ToolbarItem(placement: .bottomBar) {
                Button(isAllSelected ? "取消全选" : "全选") {
                    toggleAllSelected()
                }
            }
            ToolbarSpacer(.flexible, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) {
                Text("已选 \(selectedSongIds.count) 首")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            ToolbarSpacer(.flexible, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) {
                Button("写入歌单") {
                    isShowingPlaylistWriter = true
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedSongIds.isEmpty)
            }
        }
    }

    private func loadSongs(refreshes: Bool = false) async {
        guard !isLoading else { return }

        isLoading = true
        errorMessage = nil
        do {
            songs = try await store.fetchRealtimeFolderSongs(folderId: folder.id, refreshes: refreshes)
            selectedSongIds.formIntersection(Set(songs.map(\.id)))
            hasLoaded = true
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func toggleAllSelected() {
        selectedSongIds = isAllSelected ? [] : Set(songs.map(\.id))
    }
}

/// Under the field a playlist is named in: why a name can't be saved, once it's longer than the server takes.
struct PlaylistNameLimitNote: View {
    @Environment(AppStore.self) private var store
    let name: String

    var body: some View {
        if name.unicodeScalars.count > store.playlistNameLimit {
            Text("歌单名称最多 \(store.playlistNameLimit) 个字").foregroundStyle(.red)
        }
    }
}

extension AudioItem {
    /// Playlists hold the library's songs: not NetEase's, and not the chapters of an audiobook.
    var canJoinPlaylists: Bool { netease == nil && !isAudiobookAudio && isMissing != true }
}

/// The playlists a song can go to, opened from its menu. Tapping one adds the song and closes the sheet.
struct AddToPlaylistSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppStore.self) private var store
    let song: AudioItem
    /// Called once a playlist has the song, as the sheet closes.
    let onAdded: () -> Void

    @State private var addingPlaylistId: String?
    @State private var addedPlaylistId: String?
    /// Playlists tapped that turned out to have the song already.
    @State private var playlistIdsWithSong: Set<String> = []
    @State private var errorMessage: String?

    private var isBusy: Bool { addingPlaylistId != nil || addedPlaylistId != nil }

    var body: some View {
        let playlists = store.orderedPlaylists.filter(\.isServerEditable)
        NavigationStack {
            List {
                Section {
                    SongRowContent(
                        song: song, imageURL: store.imageURL(for: song, size: ArtworkPixelSize.thumbnail), includesRowPadding: false
                    )
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red)
                    }
                }

                Section {
                    NavigationLink {
                        NewPlaylistPage(song: song) {
                            onAdded()
                            dismiss()
                        }
                    } label: {
                        Label("新建歌单", systemImage: "plus")
                    }
                    .disabled(isBusy)
                }

                Section("我的歌单") {
                    if playlists.isEmpty {
                        Text("还没有歌单").foregroundStyle(.secondary)
                    }
                    ForEach(playlists) { playlist in
                        row(playlist)
                            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 14))
                            .alignmentGuide(.listRowSeparatorLeading) { _ in ArtworkTitleRowLayout.separatorInset }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("加入歌单")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) {
                        dismiss()
                    }
                    .disabled(isBusy)
                }
            }
            .interactiveDismissDisabled(isBusy)
        }
    }

    private func row(_ playlist: MusicPlaylist) -> some View {
        let covers = playlist.songs.prefix(PlaylistArtworkGrid.tileCount)
            .compactMap { store.imageURL(for: $0, size: ArtworkPixelSize.thumbnail) }
        return Button {
            Task { await add(to: playlist) }
        } label: {
            HStack(spacing: 0) {
                ArtworkTitleRow(
                    title: playlist.name,
                    subtitle: "\(playlist.displaySongCount) 首歌曲",
                    detail: playlistIdsWithSong.contains(playlist.id) ? "已经有这首歌了" : nil,
                    showsChevron: false
                ) {
                    PlaylistArtworkGrid(artworkURLs: covers)
                }
                if addingPlaylistId == playlist.id {
                    ProgressView()
                } else if addedPlaylistId == playlist.id {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.musicRed)
                        .accessibilityLabel("已加入")
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
    }

    private func add(to playlist: MusicPlaylist) async {
        guard !isBusy else { return }
        addingPlaylistId = playlist.id
        errorMessage = nil
        do {
            let isNew = try await store.addToPlaylist(song, playlistId: playlist.id)
            addingPlaylistId = nil
            guard isNew else {
                playlistIdsWithSong.insert(playlist.id)
                return
            }
            addedPlaylistId = playlist.id
            onAdded()
            // Long enough for the checkmark to be seen.
            try? await Task.sleep(for: .milliseconds(500))
            dismiss()
        } catch {
            addingPlaylistId = nil
            errorMessage = error.localizedDescription
        }
    }
}

/// Names a playlist and creates it with one song in it.
private struct NewPlaylistPage: View {
    @Environment(AppStore.self) private var store
    let song: AudioItem
    let onCreated: () -> Void

    @State private var name = ""
    @State private var isSaving = false
    @State private var errorMessage: String?
    @FocusState private var isNaming: Bool

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canSave: Bool {
        !trimmedName.isEmpty && !isSaving && trimmedName.unicodeScalars.count <= store.playlistNameLimit
    }

    var body: some View {
        Form {
            Section {
                TextField("歌单名称", text: $name)
                    .textInputAutocapitalization(.never)
                    .focused($isNaming)
                    .submitLabel(.done)
                    .onSubmit { Task { await save() } }
            } footer: {
                PlaylistNameLimitNote(name: trimmedName)
            }

            if let errorMessage {
                Section {
                    Text(errorMessage).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("新建歌单")
        .toolbarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isSaving)
        .toolbar {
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
        .interactiveDismissDisabled(isSaving)
        .onAppear { isNaming = true }
    }

    private func save() async {
        guard canSave else { return }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            _ = try await store.createRealtimePlaylist(name: trimmedName, songs: [song])
            onCreated()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct RealtimePlaylistWriterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppStore.self) private var store

    let selectedSongs: [AudioItem]
    let onCompleted: (String) -> Void

    @State private var writeMode: RealtimePlaylistWriteMode = .existing
    @State private var playlists: [MusicPlaylist] = []
    @State private var selectedPlaylistId: String?
    @State private var newPlaylistName = ""
    @State private var isLoadingPlaylists = false
    @State private var isSaving = false
    @State private var loadErrorMessage: String?
    @State private var saveErrorMessage: String?
    @State private var isConfirmingOverwrite = false

    private var trimmedNewPlaylistName: String {
        newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var editablePlaylists: [MusicPlaylist] {
        playlists.filter(\.isServerEditable)
    }

    private var selectedPlaylist: MusicPlaylist? {
        editablePlaylists.first { $0.id == selectedPlaylistId }
    }

    private var canSave: Bool {
        guard !selectedSongs.isEmpty, !isSaving else { return false }
        switch writeMode {
        case .existing:
            return selectedPlaylist != nil
        case .create:
            return !trimmedNewPlaylistName.isEmpty && trimmedNewPlaylistName.unicodeScalars.count <= store.playlistNameLimit
        }
    }

    private var overwriteMessage: String {
        let count = selectedPlaylist?.displaySongCount ?? 0
        // A playlist listed without its songs may show 0 and still have some.
        return count > 0 ? "原有的 \(count) 首歌会被替换。" : "歌单原有的内容会被替换。"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("写入方式", selection: $writeMode) {
                        ForEach(RealtimePlaylistWriteMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                if writeMode == .existing {
                    existingPlaylistSection
                } else {
                    newPlaylistSection
                }

                Section {
                    Text(writeMode == .existing
                         ? "将用 \(selectedSongs.count) 首歌曲覆盖目标歌单"
                         : "将用 \(selectedSongs.count) 首歌曲创建新歌单")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                if let saveErrorMessage {
                    Section {
                        Text(saveErrorMessage)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("写入歌单")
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
                            // Overwriting throws away the playlist's songs, so it asks first.
                            if writeMode == .existing {
                                isConfirmingOverwrite = true
                            } else {
                                Task { await save() }
                            }
                        }
                        .disabled(!canSave)
                        .confirmationDialog(
                            "覆盖「\(selectedPlaylist?.name ?? "")」？",
                            isPresented: $isConfirmingOverwrite,
                            titleVisibility: .visible
                        ) {
                            Button("覆盖", role: .destructive) {
                                Task { await save() }
                            }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text(overwriteMessage)
                        }
                    }
                }
            }
            .task {
                await loadPlaylists()
            }
        }
    }

    @ViewBuilder
    private var existingPlaylistSection: some View {
        Section("目标歌单") {
            if isLoadingPlaylists, playlists.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("加载中")
                        .foregroundStyle(.secondary)
                }
            } else if let loadErrorMessage, playlists.isEmpty {
                Text(loadErrorMessage)
                    .foregroundStyle(.red)
                Button("重新加载") {
                    Task { await loadPlaylists() }
                }
            } else if editablePlaylists.isEmpty {
                Text("暂无可写入歌单")
                    .foregroundStyle(.secondary)
            } else {
                // A system inline picker: its checkmark marks the target, and VoiceOver reads the
                // row as selected.
                Picker("目标歌单", selection: $selectedPlaylistId) {
                    ForEach(editablePlaylists) { playlist in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(playlist.name)
                            Text("\(playlist.displaySongCount) 首歌曲")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .tag(Optional(playlist.id))
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        }
    }

    private var newPlaylistSection: some View {
        Section {
            TextField("歌单名称", text: $newPlaylistName)
                .textInputAutocapitalization(.never)
                .submitLabel(.done)
                // Return creates the playlist, as the 完成 key promises, once there's a name.
                .onSubmit {
                    guard canSave else { return }
                    Task { await save() }
                }
        } header: {
            Text("新建歌单")
        } footer: {
            PlaylistNameLimitNote(name: trimmedNewPlaylistName)
        }
    }

    private func loadPlaylists() async {
        guard !isLoadingPlaylists else { return }

        isLoadingPlaylists = true
        loadErrorMessage = nil
        do {
            playlists = try await store.fetchRealtimePlaylistSummaries()
            if selectedPlaylistId == nil || !editablePlaylists.contains(where: { $0.id == selectedPlaylistId }) {
                selectedPlaylistId = editablePlaylists.first?.id
            }
        } catch {
            loadErrorMessage = error.localizedDescription
        }
        isLoadingPlaylists = false
    }

    private func save() async {
        guard canSave else { return }

        isSaving = true
        saveErrorMessage = nil
        defer { isSaving = false }

        do {
            switch writeMode {
            case .existing:
                guard let selectedPlaylist else { return }
                try await store.replaceRealtimePlaylist(playlistId: selectedPlaylist.id, songs: selectedSongs)
                onCompleted("已写入「\(selectedPlaylist.name)」")
            case .create:
                let playlist = try await store.createRealtimePlaylist(name: trimmedNewPlaylistName, songs: selectedSongs)
                onCompleted("已创建「\(playlist.name)」")
            }
            dismiss()
        } catch {
            saveErrorMessage = error.localizedDescription
        }
    }
}

private enum RealtimePlaylistWriteMode: String, CaseIterable, Identifiable {
    case existing
    case create

    var id: String { rawValue }

    var title: String {
        switch self {
        case .existing:
            return "覆盖现有"
        case .create:
            return "新建"
        }
    }
}

private struct RealtimeLoadErrorView: View {
    let title: String
    let systemImage: String
    let message: String
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message)
        } actions: {
            Button("重新加载", action: retry)
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.musicPageBackground.ignoresSafeArea())
    }
}
