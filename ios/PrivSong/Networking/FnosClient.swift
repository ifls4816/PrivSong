import CryptoKit
import Foundation

// MARK: - Protocol

/// The parts of the protocol that need no server: addresses, digests and request signatures.
enum FnosProtocol {
    static let apiPath = "music/api/v1/"

    // Handed out to every visitor in fnOS Music's own web page; they aren't anyone's credentials.
    private static let signPrefix = "NDzZTVxnRKP8Z0jXg1VAMonaG8akvh"
    private static let apiKey = "6D5602D4-A342-4799-A0F0-BB795E7167D0"
    private static let httpPort = 5666
    private static let httpsPort = 5667

    /// The server's address without fnOS Music's own `/music`, filling in what people leave out.
    static func normalizedServerURL(_ typed: String) throws -> URL {
        let value = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = value.contains("://") ? URLComponents(string: value) : withScheme(value),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            throw ServerError.invalidURL
        }
        components.scheme = scheme
        components.host = host.lowercased()
        let path = components.path.split(separator: "/").prefix { $0 != "music" }
        components.path = "/" + path.map { "\($0)/" }.joined()
        guard let url = components.url else { throw ServerError.invalidURL }
        return url
    }

    /// fnOS answers HTTP on 5666 and HTTPS on 5667; at home it is usually typed as a bare address.
    private static func withScheme(_ typed: String) -> URLComponents? {
        guard var components = URLComponents(string: "http://\(typed)"), let host = components.host else { return nil }
        let isAtHome = isPrivateHost(host.lowercased())
        if components.port == httpsPort || (!isAtHome && components.port != httpPort) {
            components.scheme = "https"
        } else if components.port == nil {
            components.port = httpPort
        }
        return components
    }

    static func isPrivateHost(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".local") { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        guard octets.count == 4, host.split(separator: ".").count == 4 else { return false }
        switch (octets[0], octets[1]) {
        case (10, _), (127, _), (192, 168), (169, 254), (172, 16...31): return true
        default: return false
        }
    }

    static func passwordDigest(_ password: String) -> String {
        hex(SHA256.hash(data: Data(password.utf8)))
    }

    /// Signs a GET's query or any other method's body; `path` is the whole path of the URL.
    static func signature(
        method: String, path: String, query: [String: String], body: String, nonce: String, timestamp: String
    ) -> String {
        let data = method == "GET"
            ? query.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
            : body
        return md5([signPrefix, path, nonce, timestamp, md5(data), apiKey].joined(separator: "_"))
    }

    static func authx(method: String, path: String, query: [String: String], body: String) -> String {
        let nonce = String(Int.random(in: 100_000..<1_000_000))
        let timestamp = String(Int64(Date().timeIntervalSince1970 * 1000))
        let sign = signature(method: method, path: path, query: query, body: body, nonce: nonce, timestamp: timestamp)
        return "nonce=\(nonce)&timestamp=\(timestamp)&sign=\(sign)"
    }

    private static func md5(_ text: String) -> String { hex(Insecure.MD5.hash(data: Data(text.utf8))) }

    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// Keeps the session's cookie from following a redirect to another host: a song kept on a cloud
/// drive redirects to the drive's own.
final class SameServerCookies: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = SameServerCookies()

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(Self.redirected(request, from: response.url))
    }

    static func redirected(_ request: URLRequest, from origin: URL?) -> URLRequest {
        guard let origin, let target = request.url,
              StreamSources.serverKey(origin) != StreamSources.serverKey(target) else { return request }
        var request = request
        request.setValue(nil, forHTTPHeaderField: "Cookie")
        return request
    }
}

/// Leaves a redirect unfollowed: an API call goes where it's sent, or its password would go along.
final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = NoRedirects()

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

// MARK: - Replies

private struct FnosReply<Payload: Decodable>: Decodable {
    let data: Payload?
}

private struct FnosStatus: Decodable {
    let code: Int
    let msg: String?
}

private struct FnosPage: Decodable, Sendable {
    let list: [FnosTrack]?
    let total: Int?
}

private struct FnosList<Element: Decodable & Sendable>: Decodable, Sendable {
    let list: [Element]?
}

struct FnosTrack: Decodable, Sendable {
    struct Album: Decodable, Sendable {
        let guid: String?
        let name: String?
        let coverId: String?
    }

    struct Artist: Decodable, Sendable {
        let name: String?
    }

    struct AudioSpec: Decodable, Sendable {
        let format: String?
        let codec: String?
        let bitrate: Double?
        let path: String?
    }

    let guid: String
    let title: String?
    let coverId: String?
    let year: Int?
    let discNo: Int?
    let trackNo: Int?
    let duration: Double?
    let isCue: Bool?
    let createdAt: Double?
    let accessStatus: Int?
    let isFavorite: Bool?
    let album: Album?
    let artists: [Artist]?
    let audioSpec: AudioSpec?

    /// The file is gone or the account may not read it.
    var isUnavailable: Bool { (accessStatus ?? 0) != 0 }
}

private struct FnosLibrary: Decodable, Sendable {
    let name: String?
    let path: String?

    var isAudiobooks: Bool {
        guard let name else { return false }
        return ["audiobook", "audio book", "有声书", "听书"].contains { name.localizedCaseInsensitiveContains($0) }
    }

    /// The path with a slash at its end, so `/Music` doesn't take in `/Music2`.
    var root: String? { path.map { $0.hasSuffix("/") ? $0 : $0 + "/" } }
}

private struct FnosPlaylist: Decodable, Sendable {
    let guid: String
    let name: String?
    let coverId: String?
    let trackCount: Int?
}

private struct FnosFolderView: Decodable, Sendable {
    struct Folder: Decodable, Sendable {
        let name: String?
        let path: String?
        let isAdminDeleted: Bool?
        let folders: [Folder]?
    }

    let folder: Folder?
}

private struct FnosLyrics: Decodable, Sendable {
    struct Lyric: Decodable, Sendable {
        let guid: String?
        let content: String?
        let offset: Double?
    }

    let list: [Lyric]?
    let preferred: String?
}

extension AudioItem {
    init(fnos track: FnosTrack, isBook: Bool = false, lastPlayed: Date? = nil) {
        let spec = track.audioSpec
        let codec = spec?.codec?.lowercased()
        let namedFormat = spec?.format?.lowercased()
        let format = namedFormat.flatMap { $0.isEmpty || $0 == "cue" ? nil : $0 } ?? codec
        id = track.guid
        name = track.title ?? ""
        album = track.album?.name
        albumId = track.album?.guid.flatMap { $0.isEmpty ? nil : $0 }
        albumPrimaryImageTag = track.album?.coverId
        artists = track.artists?.compactMap(\.name).filter { !$0.isEmpty }
        albumArtist = nil
        parentId = nil
        primaryImageItemId = nil
        type = isBook ? "AudioBook" : "Audio"
        mediaType = "Audio"
        container = format
        bitrate = spec?.bitrate.flatMap { $0 > 0 ? Int($0) : nil }
        mediaSources = nil
        isFolder = false
        runTimeTicks = track.duration.map { Int64($0 * 10_000) }
        indexNumber = track.trackNo.flatMap { $0 > 0 ? $0 : nil }
        parentIndexNumber = track.discNo.flatMap { $0 > 0 ? $0 : nil }
        sortName = nil
        productionYear = track.year.flatMap { $0 > 0 ? $0 : nil }
        imageTags = track.coverId.flatMap { $0.isEmpty ? nil : ["Primary": $0] }
        // Seconds or milliseconds, depending on the field and the version.
        dateCreated = track.createdAt.flatMap { value in
            value > 0 ? Date(timeIntervalSince1970: value < 100_000_000_000 ? value : value / 1000) : nil
        }
        userData = EmbyUserData(isFavorite: track.isFavorite == true, lastPlayedDate: lastPlayed)
        isCue = track.isCue == true ? true : nil
        isMissing = track.isUnavailable ? true : nil
    }
}

// MARK: - Client

/// 飞牛音乐, the music service of fnOS. Its API isn't published, so everything known about it is
/// kept in this file; docs/飞牛音乐接入规范.md has the rules all PrivSong apps follow.
struct FnosClient: MusicSource {
    /// What fnOS's own page asks for when a file can't be played as it is.
    private static let losslessKbps = 320
    private static let pageSize = 200
    /// How long the transcoder may take to get its first piece ready.
    private static let transcodeStart: Duration = .seconds(20)
    /// Formats AVFoundation doesn't read: those go straight to the transcode instead of failing first.
    private static let undecodable: Set<String> = [
        "ape", "dsf", "dff", "dsd", "wma", "wmav2", "wmapro", "wmalossless", "tta", "tak", "wv", "wavpack", "mpc", "ogg", "vorbis"
    ]

    private let session: URLSession
    private let state: FnosState

    init(session: URLSession = .shared) {
        self.session = session
        state = .shared
    }

    // MARK: Session

    func authenticate(kind: ServerKind, server: String, username: String, password: String) async throws -> ServerSession {
        struct Config: Decodable { let serverGUID: String? }
        struct Login: Decodable {
            struct User: Decodable { let guid: String?; let name: String? }
            let userToken: String?
            let user: User?
        }
        let base = try FnosProtocol.normalizedServerURL(server)
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        // Asked first, so a password is only sent to something that answers as fnOS Music does.
        let config: Config
        do {
            config = try await get("sys/config", server: base, token: nil)
        } catch is ServerError {
            throw ServerError.rejected("没有在这个地址找到飞牛音乐。")
        }
        let login: Login
        do {
            login = try await post("user/password-login", [
                "username": name, "password": FnosProtocol.passwordDigest(password), "deviceId": Self.deviceId
            ], server: base, token: nil)
        } catch ServerError.unauthorized {
            throw ServerError.invalidCredentials
        }
        guard let token = login.userToken, !token.isEmpty, let userId = login.user?.guid, !userId.isEmpty else {
            throw ServerError.invalidResponse
        }
        return ServerSession(
            serverURL: base, userId: userId, username: login.user?.name ?? name, accessToken: token,
            serverId: config.serverGUID, kind: .fnos
        )
    }

    func signOut(_ session: ServerSession) async {
        // First the transcodes, which it takes the login to end.
        for songId in await state.endAll() { try? await send("track/transcode/quit", ["guid": songId], session: session) }
        guard var request = try? URLRequest(url: Self.url("user/logout", [:], server: session.serverURL)) else { return }
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        _ = try? await call(request, query: [:], body: nil, token: session.accessToken)
    }

    func isSessionAuthorized(_ session: ServerSession) async -> Bool? {
        do {
            struct User: Decodable {}
            let _: User = try await get("user/me", session: session)
            return true
        } catch ServerError.unauthorized {
            return false
        } catch {
            return nil
        }
    }

    /// An address on the home network is the local one: 局域网 quality applies while it answers.
    func reachableLocalAddress(for session: ServerSession) async -> URL? {
        guard let host = session.serverURL.host(), FnosProtocol.isPrivateHost(host) else { return nil }
        do {
            struct Config: Decodable {}
            let _: Config = try await get("sys/config", server: session.serverURL, token: nil, timeout: 3)
            return session.serverURL
        } catch {
            return nil
        }
    }

    // MARK: Library

    func fetchInitialHomeContent(session: ServerSession) async throws -> InitialHomeContent {
        async let playlists = fetchPlaylistSummaries(session: session)
        async let libraries = fetchLibraries(session: session)
        let newest = try await page("track/list", 1, 50, ["sort": "createdAt,desc"], session: session)
        let recent = (newest.list ?? []).filter { !$0.isUnavailable }
        // A page from anywhere in the library, for 每日推荐 until the whole of it has come.
        let pages = max(1, ((newest.total ?? 0) + 49) / 50)
        let anywhere = try? await page("track/list", Int.random(in: 1...pages), 50, ["sort": "title,asc"], session: session)
        let bookRoots = (try? await libraries)?.filter(\.isAudiobooks).compactMap(\.root)
        func items(_ tracks: [FnosTrack]) -> [AudioItem] {
            tracks.filter { track in !track.isUnavailable && !Self.isBook(track, in: bookRoots ?? []) }.map { AudioItem(fnos: $0) }
        }
        return InitialHomeContent(
            playlists: try? await playlists,
            // Finding the chapters takes the whole library, which is fetched right after this.
            audiobookEpisodes: bookRoots?.isEmpty == true ? [] : nil,
            dailySeedSongs: anywhere.map { items($0.list ?? []) },
            recentlyAddedSongs: items(recent),
            mostPlayedSongs: []
        )
    }

    func fetchSongs(session: ServerSession) async throws -> [AudioItem] {
        try await library(session: session).songs
    }

    func fetchAudiobookEpisodes(session: ServerSession) async throws -> [AudioItem] {
        try await library(session: session).episodes
    }

    /// fnOS counts no plays.
    func fetchMostPlayedSongs(session: ServerSession, limit: Int) async throws -> [AudioItem] { [] }

    /// The items as the last library load had them; what asks for them again looks for positions or
    /// bitrates, which fnOS doesn't keep or already sent.
    func fetchItems(itemIds: [String], session: ServerSession, includesMediaSources: Bool) async throws -> [AudioItem] { [] }

    func searchSongs(session: ServerSession, searchTerm: String, limit: Int) async throws -> [AudioItem] {
        let found = try await page("search/track", 1, limit, ["q": searchTerm], session: session)
        return (found.list ?? []).filter { !$0.isUnavailable }.map { AudioItem(fnos: $0) }
    }

    func invalidateCachedLibraryViews() async {
        await state.forgetLibrary()
    }

    /// Songs and chapters come from one listing, asked for twice in a row by a refresh.
    private func library(session: ServerSession, maxAge: TimeInterval = 300) async throws -> FnosState.Library {
        try await state.library(for: session, maxAge: maxAge) {
            async let libraries = fetchLibraries(session: session)
            async let history = try? page("play-history/list", 1, 100, [:], session: session)
            let tracks = try await allTracks("track/list", ["sort": "title,asc"], session: session)
            let bookRoots = try await libraries.filter(\.isAudiobooks).compactMap(\.root)
            // The history comes newest first, without times: spaced a minute apart it keeps its order.
            let now = Date()
            let played = Dictionary(
                ((await history)?.list ?? []).enumerated().map { ($1.guid, now.addingTimeInterval(-60 * Double($0 + 1))) },
                uniquingKeysWith: { first, _ in first }
            )
            var library = FnosState.Library()
            for track in tracks where !track.isUnavailable {
                let isBook = Self.isBook(track, in: bookRoots)
                let item = AudioItem(fnos: track, isBook: isBook, lastPlayed: played[track.guid])
                if isBook { library.episodes.append(item) } else { library.songs.append(item) }
                if let path = track.audioSpec?.path { library.paths[track.guid] = path }
            }
            return library
        }
    }

    private static func isBook(_ track: FnosTrack, in roots: [String]) -> Bool {
        guard let path = track.audioSpec?.path else { return false }
        return roots.contains { path.hasPrefix($0) }
    }

    private func fetchLibraries(session: ServerSession) async throws -> [FnosLibrary] {
        let found: FnosList<FnosLibrary> = try await get("shared-library/list", session: session)
        return found.list ?? []
    }

    // MARK: Favorites

    func fetchFavoriteSongs(session: ServerSession) async throws -> [AudioItem] {
        try await allTracks("favorite-track/list", [:], session: session).filter { !$0.isUnavailable }.map { AudioItem(fnos: $0) }
    }

    func setFavorite(itemId: String, isFavorite: Bool, session: ServerSession) async throws {
        try await send(isFavorite ? "favorite-track/create" : "favorite-track/delete", ["trackGUID": itemId], session: session)
    }

    // MARK: Playlists

    func fetchPlaylistSummaries(session: ServerSession) async throws -> [MusicPlaylist] {
        let found: FnosList<FnosPlaylist> = try await get("playlist/list", session: session)
        return (found.list ?? [])
            .map { MusicPlaylist(id: $0.guid, name: $0.name ?? "", description: "\($0.trackCount ?? 0) 首歌曲", songs: [], songCount: $0.trackCount) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func fetchPlaylistCoverSongs(playlistIds: [String], session: ServerSession, limit: Int) async -> [String: [AudioItem]] {
        var covers: [String: [AudioItem]] = [:]
        for start in stride(from: 0, to: playlistIds.count, by: 4) {
            await withTaskGroup(of: (String, [FnosTrack]?).self) { group in
                for id in playlistIds[start..<min(start + 4, playlistIds.count)] {
                    group.addTask {
                        let found = try? await page("track/playlist-detail/list", 1, limit, ["playlistGUID": id], session: session)
                        return (id, found?.list)
                    }
                }
                for await (id, tracks) in group { covers[id] = tracks?.map { AudioItem(fnos: $0) } }
            }
            if Task.isCancelled { break }
        }
        return covers
    }

    func fetchPlaylistSongs(playlistId: String, session: ServerSession) async throws -> [AudioItem] {
        try await allTracks("track/playlist-detail/list", ["playlistGUID": playlistId], session: session).map { AudioItem(fnos: $0) }
    }

    func createPlaylist(name: String, songs: [AudioItem], resumingId: String?, session: ServerSession) async throws -> MusicPlaylist {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ServerError.invalidPlaylistName }
        let id: String
        if let resumingId, (try? await playlist(resumingId, session: session)) != nil {
            id = resumingId
        } else {
            let created: FnosPlaylist = try await post("playlist/create", ["name": name], session: session)
            id = created.guid
        }
        do {
            try await replacePlaylistSongs(playlistId: id, songs: songs, session: session)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ServerError.incompletePlaylist(id: id, reason: error.localizedDescription)
        }
        let saved = try await fetchPlaylistSongs(playlistId: id, session: session)
        return MusicPlaylist(id: id, name: name, description: "\(saved.count) 首歌曲", songs: saved, songCount: saved.count)
    }

    /// Only what changed is sent: fnOS has no order to set, and holds a song once.
    func replacePlaylistSongs(playlistId: String, songs: [AudioItem], session: ServerSession) async throws {
        let before = try await fetchPlaylistSongs(playlistId: playlistId, session: session).map(\.id)
        var seen = Set<String>()
        let wanted = songs.map(\.id).filter { seen.insert($0).inserted }
        let had = Set(before)
        try await changeTracks("playlist/remove-track", playlistId, before.filter { !seen.contains($0) }, session: session)
        try await changeTracks("playlist/add-track", playlistId, wanted.filter { !had.contains($0) }, session: session)
        let after = try await fetchPlaylistSongs(playlistId: playlistId, session: session).map(\.id)
        guard Set(after) == seen else { throw ServerError.playlistContentsMismatch }
    }

    func addPlaylistSongs(playlistId: String, songs: [AudioItem], session: ServerSession) async throws {
        try await changeTracks("playlist/add-track", playlistId, songs.map(\.id), session: session)
    }

    private func changeTracks(_ path: String, _ playlistId: String, _ ids: [String], session: ServerSession) async throws {
        for start in stride(from: 0, to: ids.count, by: 200) {
            let chunk = Array(ids[start..<min(start + 200, ids.count)])
            try await send(path, ["guid": playlistId, "trackGUIDs": chunk], session: session)
        }
    }

    private func playlist(_ id: String, session: ServerSession) async throws -> FnosPlaylist {
        try await get("playlist/detail", ["guid": id], session: session)
    }

    func renamePlaylist(playlistId: String, name: String, session: ServerSession) async throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ServerError.invalidPlaylistName }
        var body: [String: Any] = ["guid": playlistId, "name": name]
        // Editing sets the cover as well, so the one it has goes along.
        if let cover = try await playlist(playlistId, session: session).coverId, !cover.isEmpty { body["coverId"] = cover }
        try await send("playlist/edit", body, session: session)
    }

    func deletePlaylist(playlistId: String, session: ServerSession) async throws {
        try await send("playlist/delete", ["guid": playlistId], session: session)
    }

    // MARK: Folders

    func supportsFolders(session: ServerSession) async -> Bool? {
        struct Config: Decodable {
            struct Capabilities: Decodable { let folderView: Bool? }
            let capabilities: Capabilities?
        }
        guard let config: Config = try? await get("sys/config", session: session) else { return nil }
        return config.capabilities?.folderView == true
    }

    /// Each library's own folder, which may hold songs itself, then those in it.
    func fetchMusicFolders(session: ServerSession) async throws -> [MusicFolder] {
        var folders: [MusicFolder] = []
        for library in try await fetchLibraries(session: session) where !library.isAudiobooks {
            guard let path = library.path else { continue }
            let view: FnosFolderView = try await get("folder-view/list", ["parentPath": path, "sort": "title,asc"], session: session)
            folders.append(MusicFolder(id: path, name: library.name ?? view.folder?.name ?? path))
            folders += (view.folder?.folders ?? []).filter { $0.isAdminDeleted != true }
                .compactMap { child in child.path.map { MusicFolder(id: $0, name: child.name ?? $0) } }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        return folders
    }

    /// Everything under the folder, however deep: music on a NAS is usually filed by artist, then album.
    /// The library as last loaded tells, whenever that was; a refresh of either loads it again.
    func fetchFolderSongs(folderId: String, session: ServerSession) async throws -> [AudioItem] {
        let library = try await library(session: session, maxAge: .infinity)
        let root = folderId.hasSuffix("/") ? folderId : folderId + "/"
        return library.songs.filter { library.paths[$0.id]?.hasPrefix(root) == true }
            .sorted { (library.paths[$0.id] ?? "").localizedStandardCompare(library.paths[$1.id] ?? "") == .orderedAscending }
    }

    func deleteSong(itemId: String, session: ServerSession) async throws {
        throw ServerError.rejected("请在飞牛音乐中删除歌曲文件。")
    }

    // MARK: Streams

    func shouldTranscode(_ item: AudioItem, maxBitrate: Int) -> Bool {
        item.sourceBitrate.map { $0 > maxBitrate } ?? true
    }

    func playbackURLCandidates(
        for item: AudioItem, session: ServerSession, playSessionId: String?, transcodeBitrate: Int?, localServerURL: URL?
    ) -> [AuthenticatedURL] {
        let playSessionId = playSessionId ?? UUID().uuidString
        let transcode = resource("track/hls/\(item.id)/preset.m3u8", [:], session: session, transcode: StreamTranscode(
            songId: item.id, codec: "flac", kbps: transcodeBitrate.map { $0 / 1000 } ?? Self.losslessKbps, playSessionId: playSessionId
        ))
        // The file of a CUE track is the whole disc.
        let original = item.isCue == true ? nil : originalAudioStreamURL(for: item, session: session)
        let format = item.container?.lowercased() ?? ""
        let transcodesFirst = transcodeBitrate != nil || item.isCue == true || Self.undecodable.contains(format)
        return (transcodesFirst ? [transcode, original] : [original, transcode]).compactMap { $0 }
    }

    func originalAudioStreamURL(for item: AudioItem, session: ServerSession) -> AuthenticatedURL? {
        resource("track/stream", ["guid": item.id], session: session)
    }

    func prepareStream(_ resource: AuthenticatedURL, session: ServerSession) async throws {
        guard let transcode = resource.transcode else { return }
        try await state.start(transcode) {
            struct Answer: Decodable { let status: String?; let errno: Int? }
            let giveUp = ContinuousClock.now + Self.transcodeStart
            while true {
                let answer: Answer = try await post("track/transcode", [
                    "guid": transcode.songId,
                    "output": ["codec": transcode.codec, "bitrate": transcode.kbps, "channel": 2] as [String: Any]
                ], session: session)
                if answer.status == "ready" || answer.status == "success" { return }
                // Anything but a refusal means the server is still getting going.
                let isRefused = answer.status == nil || answer.status == "failed" || (answer.errno ?? 0) != 0
                guard !isRefused, ContinuousClock.now < giveUp else { throw ServerError.rejected("飞牛音乐无法转码这首歌。") }
                try await Task.sleep(for: .seconds(1))
            }
        } heartbeat: {
            let now = Int(Date().timeIntervalSince1970)
            try? await send("track/transcode/heartbeat", ["guid": transcode.songId, "timestamp": now], session: session)
        }
    }

    func stopTranscoding(playSessionId: String, session: ServerSession) async throws {
        guard let songId = await state.end(playSessionId: playSessionId) else { return }
        try await send("track/transcode/quit", ["guid": songId], session: session)
    }

    func fetchLyrics(for item: AudioItem, session: ServerSession) async throws -> [LyricLine]? {
        let found: FnosLyrics = try await get("lyric/list", ["trackGUID": item.id], session: session)
        let lyrics = (found.list ?? []).filter { $0.content?.contains { !$0.isWhitespace } == true }
        guard let lyric = lyrics.first(where: { $0.guid == found.preferred }) ?? lyrics.first,
              let content = lyric.content else { return nil }
        // Positive offsets make lyrics appear earlier, as in LRC files.
        let offset = (lyric.offset ?? 0) / 1000
        let lines = LRCParser.parse(content).map { line in
            LyricLine(id: line.id, time: line.time.map { max($0 - offset, 0) }, text: line.text)
        }
        return lines.isEmpty ? nil : lines
    }

    /// fnOS wants to hear of each play once, when it is really heard; it keeps no positions.
    func send(_ report: PlaybackReport) async throws {
        switch report.kind {
        case .started, .progress:
            break
        case .heard:
            try await send("event/report", ["events": [[
                "eventType": "track_play",
                "occurredAt": Int64(Date().timeIntervalSince1970 * 1000),
                "payload": ["trackGUID": report.item.id]
            ] as [String: Any]]], session: report.session)
        case .stopped:
            try await stopTranscoding(playSessionId: report.playSessionId, session: report.session)
        }
    }

    func imageURL(for item: AudioItem, session: ServerSession, size: Int) -> AuthenticatedURL? {
        guard let coverId = item.imageTags?["Primary"] ?? item.albumPrimaryImageTag, !coverId.isEmpty else { return nil }
        return resource("static/cover", ["coverId": coverId, "size": "\(size)"], session: session, scope: session.account.id)
    }

    // MARK: Plumbing

    private static let deviceId: String = {
        let key = "FnosDeviceId"
        if let existing = UserDefaults.standard.string(forKey: key) { return existing }
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        UserDefaults.standard.set(id, forKey: key)
        return id
    }()

    static func cookie(token: String) -> String {
        // What JavaScript's encodeURIComponent leaves alone: fnOS's own page writes the cookie with it.
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
        return "music-token=" + (token.addingPercentEncoding(withAllowedCharacters: plain) ?? token)
    }

    /// Something the player or the artwork loader fetches itself: it carries the cookie, unsigned.
    private func resource(
        _ path: String, _ query: [String: String], session: ServerSession, scope: String? = nil, transcode: StreamTranscode? = nil
    ) -> AuthenticatedURL? {
        guard let url = try? Self.url(path, query, server: session.serverURL) else { return nil }
        return AuthenticatedURL(
            url: url, httpHeaders: ["Cookie": Self.cookie(token: session.accessToken)], artworkCacheScope: scope, transcode: transcode
        )
    }

    /// URLComponents leaves "+" in query values as is, which servers read as a space.
    private static func url(_ path: String, _ query: [String: String], server: URL) throws -> URL {
        var components = URLComponents(url: server.appending(path: FnosProtocol.apiPath + path), resolvingAgainstBaseURL: false)
        if !query.isEmpty {
            components?.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            let encoded = components?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            components?.percentEncodedQuery = encoded
        }
        guard let url = components?.url else { throw ServerError.invalidURL }
        return url
    }

    /// Every page of a listing; once the first has come the rest is fetched four at a time. The
    /// server may give fewer than asked for, and then counts its pages by that.
    private func allTracks(_ path: String, _ query: [String: String], session: ServerSession) async throws -> [FnosTrack] {
        let first = try await page(path, 1, Self.pageSize, query, session: session)
        var tracks = first.list ?? []
        let size = tracks.count
        let total = first.total ?? size
        guard size > 0, size < total else { return tracks }
        let pages = Array(2...((total + size - 1) / size))
        for start in stride(from: 0, to: pages.count, by: 4) {
            let batch = try await withThrowingTaskGroup(of: (Int, [FnosTrack]).self) { group in
                for number in pages[start..<min(start + 4, pages.count)] {
                    group.addTask { (number, try await page(path, number, size, query, session: session).list ?? []) }
                }
                return try await group.reduce(into: [Int: [FnosTrack]]()) { $0[$1.0] = $1.1 }
            }
            for number in batch.keys.sorted() { tracks += batch[number] ?? [] }
        }
        // Songs added meanwhile push others onto the next page.
        var seen = Set<String>()
        return tracks.filter { seen.insert($0.guid).inserted }
    }

    private func page(
        _ path: String, _ number: Int, _ size: Int, _ query: [String: String], session: ServerSession
    ) async throws -> FnosPage {
        try await get(path, query.merging(["page": "\(number)", "size": "\(size)"]) { $1 }, session: session)
    }

    private func get<T: Decodable>(_ path: String, _ query: [String: String] = [:], session: ServerSession) async throws -> T {
        try await get(path, query, server: session.serverURL, token: session.accessToken)
    }

    private func get<T: Decodable>(
        _ path: String, _ query: [String: String] = [:], server: URL, token: String?, timeout: TimeInterval = 30
    ) async throws -> T {
        var request = URLRequest(url: try Self.url(path, query, server: server), cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = timeout
        return try Self.payload(of: await call(request, query: query, body: nil, token: token))
    }

    private func post<T: Decodable>(_ path: String, _ body: [String: Any], session: ServerSession) async throws -> T {
        try await post(path, body, server: session.serverURL, token: session.accessToken)
    }

    private func post<T: Decodable>(_ path: String, _ body: [String: Any], server: URL, token: String?) async throws -> T {
        try Self.payload(of: await reply(to: path, body, server: server, token: token))
    }

    /// For calls that only say whether they worked.
    private func send(_ path: String, _ body: [String: Any], session: ServerSession) async throws {
        _ = try await reply(to: path, body, server: session.serverURL, token: session.accessToken)
    }

    private func reply(to path: String, _ body: [String: Any], server: URL, token: String?) async throws -> Data {
        var request = URLRequest(url: try Self.url(path, [:], server: server))
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let data = try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes])
        return try await call(request, query: [:], body: data, token: token)
    }

    private static func payload<T: Decodable>(of reply: Data) throws -> T {
        let decoded: FnosReply<T>
        do {
            decoded = try JSONDecoder().decode(FnosReply<T>.self, from: reply)
        } catch {
            throw ServerError.decoding(error.localizedDescription)
        }
        guard let payload = decoded.data else { throw ServerError.invalidResponse }
        return payload
    }

    /// Signs and sends `request`. Failures can come as an HTTP status or as a code inside a 200.
    private func call(_ request: URLRequest, query: [String: String], body: Data?, token: String?) async throws -> Data {
        var request = request
        request.httpBody = body
        // The cookie is this request's own; the shared cookie storage knows nothing of it.
        request.httpShouldHandleCookies = false
        if let token { request.setValue(Self.cookie(token: token), forHTTPHeaderField: "Cookie") }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(FnosProtocol.authx(
            method: request.httpMethod ?? "GET", path: request.url?.path(percentEncoded: true) ?? "", query: query,
            body: body.map { String(decoding: $0, as: UTF8.self) } ?? ""
        ), forHTTPHeaderField: "authx")

        let (data, response) = try await session.data(for: request, delegate: NoRedirects.shared)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw ServerError.invalidResponse }
        guard (200..<300).contains(status) else { throw ServerError(statusCode: status) }
        guard let outcome = try? JSONDecoder().decode(FnosStatus.self, from: data) else {
            throw ServerError.rejected("这个地址返回的不是飞牛音乐的内容。")
        }
        switch outcome.code {
        case 0: return data
        case 120_001: throw ServerError.unauthorized
        case 160_001: throw ServerError.rejected("已经有同名的歌单。")
        case 160_002: throw ServerError.rejected("歌单数量已达上限。")
        default: throw ServerError.rejected("飞牛音乐返回错误 \(outcome.code)：\(outcome.msg ?? "")")
        }
    }
}

// MARK: - Shared state

/// What outlives one `FnosClient` value: the library listing a refresh asks for twice, and the
/// transcodes the server keeps running for us.
actor FnosState {
    static let shared = FnosState()

    struct Library: Sendable {
        var songs: [AudioItem] = []
        var episodes: [AudioItem] = []
        /// File paths by song ID, for browsing by folder.
        var paths: [String: String] = [:]
    }

    private struct Job {
        var transcode: StreamTranscode
        let heartbeat: Task<Void, Never>
    }

    private var loading: (session: ServerSession, startedAt: Date, task: Task<Library, Error>)?
    private var jobs: [String: Job] = [:]

    func library(
        for session: ServerSession, maxAge: TimeInterval, load: @escaping @Sendable () async throws -> Library
    ) async throws -> Library {
        if let loading, loading.session == session, Date().timeIntervalSince(loading.startedAt) < maxAge {
            return try await loading.task.value
        }
        let task = Task { try await load() }
        loading = (session, Date(), task)
        do {
            return try await task.value
        } catch {
            // The next call tries again.
            if loading?.task == task { loading = nil }
            throw error
        }
    }

    func forgetLibrary() { loading = nil }

    /// Asks for `transcode` unless it is already running, and keeps it alive until it's ended.
    func start(
        _ transcode: StreamTranscode, request: @Sendable () async throws -> Void, heartbeat: @escaping @Sendable () async -> Void
    ) async throws {
        if jobs[transcode.songId]?.transcode.hasSameOutput(as: transcode) == true {
            // A restart of the same song goes on with its transcode, which is now this play's.
            jobs[transcode.songId]?.transcode = transcode
            return
        }
        try await request()
        jobs[transcode.songId]?.heartbeat.cancel()
        jobs[transcode.songId] = Job(transcode: transcode, heartbeat: Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                if !Task.isCancelled { await heartbeat() }
            }
        })
    }

    /// The songs with a transcode; none is kept alive any more.
    func endAll() -> [String] {
        defer { jobs = [:] }
        for job in jobs.values { job.heartbeat.cancel() }
        return Array(jobs.keys)
    }

    /// The song whose transcode belonged to this play, if there is one; it no longer runs.
    func end(playSessionId: String) -> String? {
        guard let songId = jobs.first(where: { $0.value.transcode.playSessionId == playSessionId })?.key else { return nil }
        jobs.removeValue(forKey: songId)?.heartbeat.cancel()
        return songId
    }
}
