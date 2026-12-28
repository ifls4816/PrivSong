import SwiftUI

/// Lists that aren't an album, artist or playlist of their own.
enum TVSongCollection: Hashable {
    case favorites
    case folders
}

/// Cover and buttons on the left, what's in it on the right.
struct TVDetailPage<Actions: View, Content: View>: View {
    let title: String
    let detail: String
    let artwork: AuthenticatedURL?
    var isRound = false
    @ViewBuilder let actions: Actions
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 80) {
            VStack(alignment: .leading, spacing: 28) {
                ArtworkView(url: artwork, cornerRadius: isRound ? 230 : 22)
                    .frame(width: 460, height: 460)
                VStack(alignment: .leading, spacing: 8) {
                    Text(title).font(.title3.weight(.bold)).lineLimit(2)
                    Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                actions
            }
            .frame(width: 460, alignment: .leading)
            .focusSection()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .focusSection()
        }
        .toolbar(.hidden, for: .tabBar)
    }
}

private struct TVPlayButtons: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openPlayer) private var openPlayer
    let songs: [AudioItem]

    var body: some View {
        HStack(spacing: 24) {
            Button("播放", systemImage: "play.fill") {
                guard let first = songs.first else { return }
                store.play(song: first, in: songs, selectedQueueIndex: 0, shuffle: false)
                openPlayer()
            }
            Button("随机", systemImage: "shuffle") {
                guard let first = songs.randomElement() else { return }
                store.play(song: first, in: songs, shuffle: true)
                openPlayer()
            }
        }
        .disabled(songs.isEmpty)
    }
}

struct TVAlbumView: View {
    @Environment(AppStore.self) private var store
    let album: MusicAlbum

    var body: some View {
        TVDetailPage(
            title: album.title,
            detail: [album.artist, album.yearText, "\(album.songs.count) 首"].filter { !$0.isEmpty }.joined(separator: " · "),
            artwork: album.representativeSong.flatMap { store.imageURL(for: $0, size: ArtworkPixelSize.large) }
        ) {
            TVPlayButtons(songs: album.songs)
        } content: {
            TVSongList(songs: album.songs, showsTrackNumbers: true)
        }
    }
}

struct TVArtistView: View {
    @Environment(AppStore.self) private var store
    let artist: MusicArtist

    var body: some View {
        TVDetailPage(
            title: artist.name, detail: "\(artist.songs.count) 首歌曲",
            artwork: artist.representativeSong.flatMap { store.imageURL(for: $0, size: ArtworkPixelSize.large) }, isRound: true
        ) {
            TVPlayButtons(songs: artist.songs)
        } content: {
            TVSongList(songs: artist.songs)
        }
    }
}

struct TVPlaylistView: View {
    @Environment(AppStore.self) private var store
    let playlist: MusicPlaylist
    @State private var songs: [AudioItem] = []
    @State private var failure: String?
    @State private var isLoading = true

    var body: some View {
        TVDetailPage(
            title: playlist.name, detail: "\(isLoading ? playlist.displaySongCount : songs.count) 首歌曲",
            artwork: (songs.first ?? playlist.songs.first).flatMap { store.imageURL(for: $0, size: ArtworkPixelSize.large) }
        ) {
            TVPlayButtons(songs: songs)
        } content: {
            if isLoading {
                ProgressView()
            } else if songs.isEmpty {
                ContentUnavailableView(failure ?? "歌单还没有曲目", systemImage: "music.note.list")
            } else {
                TVSongList(songs: songs)
            }
        }
        .task {
            do {
                songs = try await store.loadPlaylistSongsIfNeeded(playlistId: playlist.id)
            } catch {
                failure = error.localizedDescription
            }
            isLoading = false
        }
    }
}

struct TVAudiobookView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openPlayer) private var openPlayer
    let audiobook: Audiobook

    var body: some View {
        let hasStarted = store.currentEpisodeIndex(for: audiobook) != nil
        TVDetailPage(
            title: audiobook.title, detail: "\(audiobook.author) · \(store.audiobookListSubtitle(for: audiobook))",
            artwork: audiobook.representativeEpisode.flatMap { store.imageURL(for: $0, size: ArtworkPixelSize.large) }
        ) {
            Button(hasStarted ? "继续收听" : "开始收听", systemImage: "play.fill") {
                store.playAudiobook(audiobook)
                openPlayer()
            }
        } content: {
            List(Array(audiobook.episodes.enumerated()), id: \.element.id) { index, episode in
                TVSongRow(
                    song: episode, number: episode.indexNumber ?? index + 1,
                    detail: store.audiobookProgressText(for: episode) ?? audiobook.title
                ) {
                    store.playAudiobookEpisode(episode, in: audiobook)
                    openPlayer()
                }
            }
            .listStyle(.plain)
        }
        .task { await store.refreshAudiobookProgress(for: audiobook) }
    }
}

struct TVSongCollectionView: View {
    @Environment(AppStore.self) private var store
    let collection: TVSongCollection

    var body: some View {
        switch collection {
        case .favorites:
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
        case .folders:
            TVFoldersView()
        }
    }
}

private struct TVFoldersView: View {
    @Environment(AppStore.self) private var store
    @State private var folders: [MusicFolder]?
    @State private var failure: String?

    var body: some View {
        Group {
            if let folders, !folders.isEmpty {
                List(folders) { folder in
                    NavigationLink(value: folder) { Label(folder.name, systemImage: "folder.fill") }
                }
            } else if folders != nil || failure != nil {
                ContentUnavailableView(failure ?? "暂无文件夹", systemImage: "folder")
            } else {
                ProgressView()
            }
        }
        .navigationTitle("文件夹")
        .task {
            do { folders = try await store.fetchRealtimeMusicFolders() } catch { failure = error.localizedDescription }
        }
    }
}

struct TVFolderView: View {
    @Environment(AppStore.self) private var store
    let folder: MusicFolder
    @State private var songs: [AudioItem]?
    @State private var failure: String?

    var body: some View {
        TVDetailPage(
            title: folder.name, detail: songs.map { "\($0.count) 首歌曲" } ?? "",
            artwork: songs?.first.flatMap { store.imageURL(for: $0, size: ArtworkPixelSize.large) }
        ) {
            TVPlayButtons(songs: songs ?? [])
        } content: {
            if let songs, !songs.isEmpty {
                TVSongList(songs: songs)
            } else if songs != nil || failure != nil {
                ContentUnavailableView(failure ?? "这个目录里没有歌曲", systemImage: "folder")
            } else {
                ProgressView()
            }
        }
        .task {
            do { songs = try await store.fetchRealtimeFolderSongs(folderId: folder.id) } catch { failure = error.localizedDescription }
        }
    }
}
