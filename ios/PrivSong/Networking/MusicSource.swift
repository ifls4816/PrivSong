import Foundation

/// The kinds of server an account can be on. The raw value is stored with the session.
enum ServerKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case fnos
    case emby

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fnos: "飞牛音乐"
        case .emby: "Emby"
        }
    }

    var addressExample: String {
        switch self {
        case .fnos: "http://192.168.1.5:5666"
        case .emby: "https://music.example.com"
        }
    }

    var addressNote: String {
        switch self {
        case .fnos: "使用飞牛音乐里的账号。局域网 IP 可以只填地址，默认端口是 5666；其他地址默认使用 HTTPS。HTTP 登录会明文传输。"
        case .emby: "地址默认使用 HTTPS。局域网服务器只支持 HTTP 时，请填写完整的 http:// 地址。HTTP 登录会明文传输。"
        }
    }

    /// Whether 删除歌曲文件 is offered.
    var deletesSongFiles: Bool { self == .emby }

    var playlistNameLimit: Int { self == .fnos ? 32 : 120 }

    func normalizedServerURL(_ typed: String) throws -> URL {
        switch self {
        case .fnos: try FnosProtocol.normalizedServerURL(typed)
        case .emby: try EmbyClient.normalizedServerURL(typed)
        }
    }
}

/// A music server. Every call takes the session it is for, so one that finishes after the account
/// changed can't act on the new one. Songs keep the Emby item's shape whichever server they are
/// from: that is what saved libraries and queues hold.
protocol MusicSource: Sendable {
    func authenticate(kind: ServerKind, server: String, username: String, password: String) async throws -> ServerSession
    /// Ends what the server still does for the session, then the login itself, where that takes asking.
    func signOut(_ session: ServerSession) async
    /// False when the server turns the token down, nil when it couldn't be asked.
    func isSessionAuthorized(_ session: ServerSession) async -> Bool?
    /// The server's own address on the current network, when it answers there.
    func reachableLocalAddress(for session: ServerSession) async -> URL?

    func fetchInitialHomeContent(session: ServerSession) async throws -> InitialHomeContent
    func fetchSongs(session: ServerSession) async throws -> [AudioItem]
    func fetchAudiobookEpisodes(session: ServerSession) async throws -> [AudioItem]
    func fetchMostPlayedSongs(session: ServerSession, limit: Int) async throws -> [AudioItem]
    func fetchItems(itemIds: [String], session: ServerSession, includesMediaSources: Bool) async throws -> [AudioItem]
    func searchSongs(session: ServerSession, searchTerm: String, limit: Int) async throws -> [AudioItem]
    func invalidateCachedLibraryViews() async

    func fetchFavoriteSongs(session: ServerSession) async throws -> [AudioItem]
    func setFavorite(itemId: String, isFavorite: Bool, session: ServerSession) async throws

    func fetchPlaylistSummaries(session: ServerSession) async throws -> [MusicPlaylist]
    func fetchPlaylistCoverSongs(playlistIds: [String], session: ServerSession, limit: Int) async -> [String: [AudioItem]]
    func fetchPlaylistSongs(playlistId: String, session: ServerSession) async throws -> [AudioItem]
    func createPlaylist(name: String, songs: [AudioItem], resumingId: String?, session: ServerSession) async throws -> MusicPlaylist
    func replacePlaylistSongs(playlistId: String, songs: [AudioItem], session: ServerSession) async throws
    /// Adds to what's in the playlist, touching none of it.
    func addPlaylistSongs(playlistId: String, songs: [AudioItem], session: ServerSession) async throws
    func renamePlaylist(playlistId: String, name: String, session: ServerSession) async throws
    func deletePlaylist(playlistId: String, session: ServerSession) async throws

    /// Whether the server can be browsed by folder, nil when it couldn't be asked.
    func supportsFolders(session: ServerSession) async -> Bool?
    func fetchMusicFolders(session: ServerSession) async throws -> [MusicFolder]
    func fetchFolderSongs(folderId: String, session: ServerSession) async throws -> [AudioItem]
    func deleteSong(itemId: String, session: ServerSession) async throws

    /// Whether playing `item` under `maxBitrate` needs the server to transcode it.
    func shouldTranscode(_ item: AudioItem, maxBitrate: Int) -> Bool
    /// The streams to try for `item`, best first.
    func playbackURLCandidates(
        for item: AudioItem, session: ServerSession, playSessionId: String?, transcodeBitrate: Int?, localServerURL: URL?
    ) -> [AuthenticatedURL]
    /// Called before a stream is opened: a server that has to be asked for a transcode first is
    /// asked here. Only streams with a `transcode` need it.
    func prepareStream(_ resource: AuthenticatedURL, session: ServerSession) async throws
    /// Ends the transcode of a stream that was opened but won't be played.
    func stopTranscoding(playSessionId: String, session: ServerSession) async throws
    func originalAudioStreamURL(for item: AudioItem, session: ServerSession) -> AuthenticatedURL?
    /// Lyrics the server keeps itself; nil when it has none and the file's tags are to be read.
    func fetchLyrics(for item: AudioItem, session: ServerSession) async throws -> [LyricLine]?
    func send(_ report: PlaybackReport) async throws

    func imageURL(for item: AudioItem, session: ServerSession, size: Int) -> AuthenticatedURL?
}

extension MusicSource {
    func prepareStream(_ resource: AuthenticatedURL, session: ServerSession) async throws {}
    func signOut(_ session: ServerSession) async {}
    func supportsFolders(session: ServerSession) async -> Bool? { true }
}

/// Both kinds of server behind one: each call goes to the one its session is on.
struct MusicClient: MusicSource {
    private let emby = EmbyClient()
    private let fnos = FnosClient()

    private func source(_ kind: ServerKind) -> any MusicSource {
        switch kind {
        case .fnos: fnos
        case .emby: emby
        }
    }

    private func source(_ session: ServerSession) -> any MusicSource { source(session.kind) }

    func authenticate(kind: ServerKind, server: String, username: String, password: String) async throws -> ServerSession {
        try await source(kind).authenticate(kind: kind, server: server, username: username, password: password)
    }

    func signOut(_ session: ServerSession) async {
        await source(session).signOut(session)
    }

    func isSessionAuthorized(_ session: ServerSession) async -> Bool? {
        await source(session).isSessionAuthorized(session)
    }

    func reachableLocalAddress(for session: ServerSession) async -> URL? {
        await source(session).reachableLocalAddress(for: session)
    }

    func fetchInitialHomeContent(session: ServerSession) async throws -> InitialHomeContent {
        try await source(session).fetchInitialHomeContent(session: session)
    }

    func fetchSongs(session: ServerSession) async throws -> [AudioItem] {
        try await source(session).fetchSongs(session: session)
    }

    func fetchAudiobookEpisodes(session: ServerSession) async throws -> [AudioItem] {
        try await source(session).fetchAudiobookEpisodes(session: session)
    }

    func fetchMostPlayedSongs(session: ServerSession, limit: Int) async throws -> [AudioItem] {
        try await source(session).fetchMostPlayedSongs(session: session, limit: limit)
    }

    func fetchItems(itemIds: [String], session: ServerSession, includesMediaSources: Bool) async throws -> [AudioItem] {
        try await source(session).fetchItems(itemIds: itemIds, session: session, includesMediaSources: includesMediaSources)
    }

    func searchSongs(session: ServerSession, searchTerm: String, limit: Int) async throws -> [AudioItem] {
        try await source(session).searchSongs(session: session, searchTerm: searchTerm, limit: limit)
    }

    func invalidateCachedLibraryViews() async {
        await emby.invalidateCachedLibraryViews()
        await fnos.invalidateCachedLibraryViews()
    }

    func fetchFavoriteSongs(session: ServerSession) async throws -> [AudioItem] {
        try await source(session).fetchFavoriteSongs(session: session)
    }

    func setFavorite(itemId: String, isFavorite: Bool, session: ServerSession) async throws {
        try await source(session).setFavorite(itemId: itemId, isFavorite: isFavorite, session: session)
    }

    func fetchPlaylistSummaries(session: ServerSession) async throws -> [MusicPlaylist] {
        try await source(session).fetchPlaylistSummaries(session: session)
    }

    func fetchPlaylistCoverSongs(playlistIds: [String], session: ServerSession, limit: Int) async -> [String: [AudioItem]] {
        await source(session).fetchPlaylistCoverSongs(playlistIds: playlistIds, session: session, limit: limit)
    }

    func fetchPlaylistSongs(playlistId: String, session: ServerSession) async throws -> [AudioItem] {
        try await source(session).fetchPlaylistSongs(playlistId: playlistId, session: session)
    }

    func createPlaylist(name: String, songs: [AudioItem], resumingId: String?, session: ServerSession) async throws -> MusicPlaylist {
        try await source(session).createPlaylist(name: name, songs: songs, resumingId: resumingId, session: session)
    }

    func replacePlaylistSongs(playlistId: String, songs: [AudioItem], session: ServerSession) async throws {
        try await source(session).replacePlaylistSongs(playlistId: playlistId, songs: songs, session: session)
    }

    func addPlaylistSongs(playlistId: String, songs: [AudioItem], session: ServerSession) async throws {
        try await source(session).addPlaylistSongs(playlistId: playlistId, songs: songs, session: session)
    }

    func renamePlaylist(playlistId: String, name: String, session: ServerSession) async throws {
        try await source(session).renamePlaylist(playlistId: playlistId, name: name, session: session)
    }

    func deletePlaylist(playlistId: String, session: ServerSession) async throws {
        try await source(session).deletePlaylist(playlistId: playlistId, session: session)
    }

    func supportsFolders(session: ServerSession) async -> Bool? {
        await source(session).supportsFolders(session: session)
    }

    func fetchMusicFolders(session: ServerSession) async throws -> [MusicFolder] {
        try await source(session).fetchMusicFolders(session: session)
    }

    func fetchFolderSongs(folderId: String, session: ServerSession) async throws -> [AudioItem] {
        try await source(session).fetchFolderSongs(folderId: folderId, session: session)
    }

    func deleteSong(itemId: String, session: ServerSession) async throws {
        try await source(session).deleteSong(itemId: itemId, session: session)
    }

    /// Asked without a session; both kinds go by the file's bitrate.
    func shouldTranscode(_ item: AudioItem, maxBitrate: Int) -> Bool {
        emby.shouldTranscode(item, maxBitrate: maxBitrate)
    }

    func playbackURLCandidates(
        for item: AudioItem, session: ServerSession, playSessionId: String?, transcodeBitrate: Int?, localServerURL: URL?
    ) -> [AuthenticatedURL] {
        source(session).playbackURLCandidates(
            for: item, session: session, playSessionId: playSessionId, transcodeBitrate: transcodeBitrate, localServerURL: localServerURL
        )
    }

    func prepareStream(_ resource: AuthenticatedURL, session: ServerSession) async throws {
        try await source(session).prepareStream(resource, session: session)
    }

    func stopTranscoding(playSessionId: String, session: ServerSession) async throws {
        try await source(session).stopTranscoding(playSessionId: playSessionId, session: session)
    }

    func originalAudioStreamURL(for item: AudioItem, session: ServerSession) -> AuthenticatedURL? {
        source(session).originalAudioStreamURL(for: item, session: session)
    }

    func fetchLyrics(for item: AudioItem, session: ServerSession) async throws -> [LyricLine]? {
        try await source(session).fetchLyrics(for: item, session: session)
    }

    func send(_ report: PlaybackReport) async throws {
        try await source(report.session).send(report)
    }

    func imageURL(for item: AudioItem, session: ServerSession, size: Int) -> AuthenticatedURL? {
        // A NetEase song's cover is on its own server.
        if let netease = item.netease { return netease.artworkURL(size: size) }
        return source(session).imageURL(for: item, session: session, size: size)
    }
}

extension EmbyClient: MusicSource {
    func authenticate(kind: ServerKind, server: String, username: String, password: String) async throws -> ServerSession {
        try await authenticate(server: server, username: username, password: password)
    }

    /// Emby songs carry their lyrics in the file.
    func fetchLyrics(for item: AudioItem, session: ServerSession) async throws -> [LyricLine]? { nil }

    func send(_ report: PlaybackReport) async throws {
        switch report.kind {
        case .started:
            try await reportPlaybackStarted(
                item: report.item,
                session: report.session,
                playSessionId: report.playSessionId,
                playMethod: report.playMethod,
                position: report.position,
                isPaused: report.isPaused
            )
        case .heard:
            break
        case .progress:
            try await reportPlaybackProgress(
                item: report.item,
                session: report.session,
                playSessionId: report.playSessionId,
                playMethod: report.playMethod,
                position: report.position,
                isPaused: report.isPaused
            )
        case .stopped:
            try await reportPlaybackStopped(
                item: report.item,
                session: report.session,
                playSessionId: report.playSessionId,
                playMethod: report.playMethod,
                position: report.position
            )
        }
    }
}
