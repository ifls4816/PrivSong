import CryptoKit
import Foundation

struct ServerSession: Codable, Equatable, Sendable {
    let serverURL: URL
    let userId: String
    let username: String
    let accessToken: String
    /// The server's own Id (Emby's `/System/Info/Public`, fnOS's `sys/config`), when it's known. It keys the account, so
    /// the same server reached at another address (IP, domain, port) is still the same account.
    let serverId: String?
    let kind: ServerKind

    let account: AccountStorage

    init(
        serverURL: URL, userId: String, username: String, accessToken: String, serverId: String? = nil, kind: ServerKind = .emby
    ) {
        self.kind = kind
        self.serverURL = serverURL
        self.userId = userId
        self.username = username
        self.accessToken = accessToken
        let trimmedServerId = serverId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let knownServerId = trimmedServerId?.isEmpty == false ? trimmedServerId : nil
        self.serverId = knownServerId
        self.account = AccountStorage(serverURL: serverURL, userId: userId, serverId: knownServerId)
    }

    private enum CodingKeys: String, CodingKey {
        case serverURL, userId, username, accessToken, serverId, kind
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            serverURL: values.decode(URL.self, forKey: .serverURL),
            userId: values.decode(String.self, forKey: .userId),
            username: values.decode(String.self, forKey: .username),
            accessToken: values.decode(String.self, forKey: .accessToken),
            serverId: values.decodeIfPresent(String.self, forKey: .serverId),
            // Sessions saved before there was a choice are Emby's.
            kind: values.decodeIfPresent(ServerKind.self, forKey: .kind) ?? .emby
        )
    }

    /// The same session at another address of its server.
    func at(_ url: URL) -> ServerSession {
        ServerSession(serverURL: url, userId: userId, username: username, accessToken: accessToken, serverId: serverId, kind: kind)
    }

    /// The same session with the server's Id, which moves it to the account keyed by that Id.
    func withServerId(_ serverId: String?) -> ServerSession {
        ServerSession(
            serverURL: serverURL,
            userId: userId,
            username: username,
            accessToken: accessToken,
            serverId: serverId ?? self.serverId,
            kind: kind
        )
    }

    /// The account as keyed before server Ids were used: by address and user. What this device
    /// kept under it moves to `account` once the server's Id is known.
    var addressAccount: AccountStorage {
        AccountStorage(serverURL: serverURL, userId: userId)
    }
}

struct AccountStorage: Equatable, Sendable {
    let id: String

    /// Keyed by the server's Id and the user when the Id is known; otherwise by the address and
    /// the user, as before server Ids were looked up.
    init(serverURL: URL, userId: String, serverId: String? = nil) {
        if let serverId = serverId?.trimmingCharacters(in: .whitespacesAndNewlines), !serverId.isEmpty {
            id = Self.digest("emby-server:\(serverId.lowercased())\n\(userId)")
            return
        }
        var components = URLComponents(url: serverURL, resolvingAgainstBaseURL: false)
        if var address = components {
            address.scheme = address.scheme?.lowercased()
            address.host = address.host?.lowercased()
            address.percentEncodedPath = address.percentEncodedPath.replacingOccurrences(
                of: #"/+$"#, with: "", options: .regularExpression
            )
            components = address
        }
        let address = components?.string ?? serverURL.absoluteString
        id = Self.digest("\(address)\n\(userId)")
    }

    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static var legacyDirectory: URL {
        #if os(tvOS)
        // The only folder tvOS lets an app write to. It may empty it while the app isn't running,
        // so nothing kept here can be the only copy of something that matters.
        let folder = FileManager.SearchPathDirectory.cachesDirectory
        #else
        let folder = FileManager.SearchPathDirectory.applicationSupportDirectory
        #endif
        let base = FileManager.default.urls(for: folder, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("PrivSong", isDirectory: true)
    }

    var directory: URL {
        directory(in: Self.legacyDirectory)
    }

    /// The account's folder under `root`, the app's data folder (`legacyDirectory`) outside tests.
    func directory(in root: URL) -> URL {
        root.appendingPathComponent("Accounts", isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
    }

    /// Moves files kept in `root` before storage was per account into this account's folder there.
    func migrateLegacyFiles(_ names: [String], root: URL = AccountStorage.legacyDirectory) {
        Self.moveFiles(names, from: root, to: directory(in: root))
    }

    /// Moves the named files from `source` to `destination`, leaving any already there alone.
    static func moveFiles(_ names: [String], from source: URL, to destination: URL) {
        let manager = FileManager.default
        for name in names {
            let sourceFile = source.appendingPathComponent(name)
            let destinationFile = destination.appendingPathComponent(name)
            guard manager.fileExists(atPath: sourceFile.path),
                  !manager.fileExists(atPath: destinationFile.path) else { continue }
            do {
                try manager.createDirectory(at: destination, withIntermediateDirectories: true)
                try manager.moveItem(at: sourceFile, to: destinationFile)
            } catch {
                print("[AccountStorage] Failed to migrate \(name): \(error.localizedDescription)")
            }
        }
    }

    /// Moves a whole account folder, for when an account's key changes. Nothing moves when
    /// `destination` already exists: the account has data of its own there.
    @discardableResult
    static func moveFolder(from source: URL, to destination: URL) -> Bool {
        let manager = FileManager.default
        guard source != destination,
              manager.fileExists(atPath: source.path),
              !manager.fileExists(atPath: destination.path) else { return false }
        do {
            try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.moveItem(at: source, to: destination)
            return true
        } catch {
            print("[AccountStorage] Failed to move account folder: \(error.localizedDescription)")
            return false
        }
    }
}

/// A transcode the server has to be asked for before its stream can be opened.
struct StreamTranscode: Hashable, Sendable {
    let songId: String
    let codec: String
    let kbps: Int
    /// The play it belongs to; it ends with that.
    let playSessionId: String

    func hasSameOutput(as other: StreamTranscode) -> Bool {
        songId == other.songId && codec == other.codec && kbps == other.kbps
    }
}

struct AuthenticatedURL: Hashable, Sendable {
    let url: URL
    let httpHeaders: [String: String]
    let artworkCacheScope: String?
    let transcode: StreamTranscode?

    init(
        url: URL, httpHeaders: [String: String] = [:], artworkCacheScope: String? = nil, transcode: StreamTranscode? = nil
    ) {
        self.url = url
        self.httpHeaders = httpHeaders
        self.artworkCacheScope = artworkCacheScope
        self.transcode = transcode
    }

    /// Whether this is a transcoding stream, as opposed to the original file.
    var isTranscode: Bool { transcode != nil || url.lastPathComponent == "universal" }

    var isFileURL: Bool {
        url.isFileURL
    }

    var request: URLRequest {
        var request = URLRequest(url: url)
        for (field, value) in httpHeaders {
            request.setValue(value, forHTTPHeaderField: field)
        }
        // A cookie given here is the whole of it; the shared cookie storage stays out.
        if httpHeaders["Cookie"] != nil { request.httpShouldHandleCookies = false }
        return request
    }
}

enum OnlinePlaybackQuality: String, CaseIterable, Codable, Identifiable, Hashable {
    case lossless
    case veryHigh
    case high
    case standard
    case low

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lossless:
            return "无损"
        case .veryHigh:
            return "极高"
        case .high:
            return "较高"
        case .standard:
            return "标准"
        case .low:
            return "较低"
        }
    }

    var bitrate: Int? {
        switch self {
        case .lossless:
            return nil
        case .veryHigh:
            return 320_000
        case .high:
            return 256_000
        case .standard:
            return 192_000
        case .low:
            return 128_000
        }
    }

    var displayTitle: String {
        guard let bitrate else { return "无损（不转码）" }
        return "\(title) (\(bitrate / 1_000) kbps)"
    }
}

/// Where the server is being reached from, which picks the streaming quality.
enum PlaybackNetworkKind: Equatable, Sendable {
    /// Wi-Fi or Ethernet with the server answering at its own local address: songs stream from
    /// that address, not over the internet.
    case localNetwork
    /// Wi-Fi or Ethernet away from the server's network (外网 Wi-Fi).
    case wifi
    case cellular
}

struct PlaybackQualityPreferences: Equatable {
    var cellularQuality: OnlinePlaybackQuality = .standard
    var wifiQuality: OnlinePlaybackQuality = .veryHigh
    var localNetworkQuality: OnlinePlaybackQuality = .lossless

    func quality(for networkKind: PlaybackNetworkKind) -> OnlinePlaybackQuality {
        switch networkKind {
        case .localNetwork:
            return localNetworkQuality
        case .wifi:
            return wifiQuality
        case .cellular:
            return cellularQuality
        }
    }
}

struct EmbyAuthResponse: Decodable {
    let user: EmbyUser
    let accessToken: String

    enum CodingKeys: String, CodingKey {
        case user = "User"
        case accessToken = "AccessToken"
    }
}

struct EmbyUser: Decodable {
    let id: String
    let name: String

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
    }
}

struct EmbyItemsResponse: Decodable {
    let items: [AudioItem]
    let totalRecordCount: Int?

    enum CodingKeys: String, CodingKey {
        case items = "Items"
        case totalRecordCount = "TotalRecordCount"
    }
}

struct EmbyPlaylistItemsResponse: Decodable {
    let items: [EmbyPlaylistItem]
    let totalRecordCount: Int?

    enum CodingKeys: String, CodingKey {
        case items = "Items"
        case totalRecordCount = "TotalRecordCount"
    }
}

struct EmbyViewsResponse: Decodable {
    let items: [EmbyLibraryView]

    enum CodingKeys: String, CodingKey {
        case items = "Items"
    }
}

struct EmbyPlaylistItem: Identifiable, Decodable, Hashable {
    let id: String
    let name: String
    let childCount: Int?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case childCount = "ChildCount"
    }
}

struct EmbyPlaylistCreationResponse: Decodable {
    let id: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case playlistId = "PlaylistId"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
            ?? container.decodeIfPresent(String.self, forKey: .playlistId)
    }
}

struct EmbyLibraryView: Identifiable, Decodable, Hashable {
    let id: String
    let name: String
    let collectionType: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case collectionType = "CollectionType"
    }

    /// What the library's Emby collection type says about its content. A known type wins over the
    /// name: a "Music Videos" library was taken for music by its name and crawled on every refresh.
    private enum Kind {
        case music
        case books
        /// Video, photos, live TV and collections: never songs or audiobooks, whatever the name.
        case nonAudio
        /// No type, a mixed or folders library, or a type this app doesn't know. Only the name
        /// hints at audio here.
        case generic
    }

    private var kind: Kind {
        guard let type = collectionType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !type.isEmpty else { return .generic }
        switch type {
        case "music":
            return .music
        case "books", "audiobooks":
            return .books
        case "musicvideos", "movies", "tvshows", "homevideos", "photos", "livetv", "playlists", "boxsets",
             "trailers", "games":
            return .nonAudio
        default:
            return .generic
        }
    }

    /// The type doesn't say what the library holds, so the type-filtered queries may miss audio in
    /// it. Only such libraries are worth the slow fallback crawl.
    var hasGenericCollectionType: Bool {
        kind == .generic
    }

    var isMusicLibrary: Bool {
        switch kind {
        case .music:
            return true
        case .books, .nonAudio:
            return false
        case .generic:
            return name.localizedCaseInsensitiveContains("music") ||
                name.localizedCaseInsensitiveContains("音乐")
        }
    }

    var isAudiobookLibrary: Bool {
        switch kind {
        case .books:
            return true
        case .nonAudio:
            return false
        // A music library named for audiobooks still counts, as before: it holds audio either way.
        case .music, .generic:
            return name.localizedCaseInsensitiveContains("audiobook") ||
                name.localizedCaseInsensitiveContains("audio book") ||
                name.localizedCaseInsensitiveContains("有声书") ||
                name.localizedCaseInsensitiveContains("听书")
        }
    }
}

struct MusicFolder: Identifiable, Hashable {
    let id: String
    let name: String
}

struct AudioItem: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    let album: String?
    let albumId: String?
    let albumPrimaryImageTag: String?
    let artists: [String]?
    let albumArtist: String?
    let parentId: String?
    let primaryImageItemId: String?
    let type: String?
    let mediaType: String?
    let container: String?
    let bitrate: Int?
    let mediaSources: [EmbyMediaSource]?
    let isFolder: Bool?
    let runTimeTicks: Int64?
    let indexNumber: Int?
    let parentIndexNumber: Int?
    let sortName: String?
    let productionYear: Int?
    let imageTags: [String: String]?
    let dateCreated: Date?
    let userData: EmbyUserData?
    /// Set for songs from NetEase Cloud Music instead of the library.
    var netease: NeteaseTrack?
    /// True for a track of a whole-disc file: the file itself would play the whole disc.
    var isCue: Bool?
    /// True for a song the server still lists, in a playlist, but has lost the file of or keeps from this account.
    var isMissing: Bool?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case album = "Album"
        case albumId = "AlbumId"
        case albumPrimaryImageTag = "AlbumPrimaryImageTag"
        case artists = "Artists"
        case albumArtist = "AlbumArtist"
        case parentId = "ParentId"
        case primaryImageItemId = "PrimaryImageItemId"
        case type = "Type"
        case mediaType = "MediaType"
        case container = "Container"
        case bitrate = "Bitrate"
        case mediaSources = "MediaSources"
        case isFolder = "IsFolder"
        case runTimeTicks = "RunTimeTicks"
        case indexNumber = "IndexNumber"
        case parentIndexNumber = "ParentIndexNumber"
        case sortName = "SortName"
        case productionYear = "ProductionYear"
        case imageTags = "ImageTags"
        case dateCreated = "DateCreated"
        case userData = "UserData"
        case netease = "PrivSongNetease"
        case isCue = "PrivSongCue"
        case isMissing = "PrivSongMissing"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        album = try container.decodeIfPresent(String.self, forKey: .album)
        albumId = try container.decodeIfPresent(String.self, forKey: .albumId)
        albumPrimaryImageTag = try container.decodeIfPresent(String.self, forKey: .albumPrimaryImageTag)
        artists = container.decodeStringArrayIfPresent(forKey: .artists)
        albumArtist = try container.decodeIfPresent(String.self, forKey: .albumArtist)
        parentId = try container.decodeIfPresent(String.self, forKey: .parentId)
        primaryImageItemId = try container.decodeIfPresent(String.self, forKey: .primaryImageItemId)
        type = try container.decodeIfPresent(String.self, forKey: .type)
        mediaType = try container.decodeIfPresent(String.self, forKey: .mediaType)
        self.container = try container.decodeIfPresent(String.self, forKey: .container)
        bitrate = container.decodeIntIfPresent(forKey: .bitrate)
        mediaSources = try container.decodeIfPresent([EmbyMediaSource].self, forKey: .mediaSources)
        isFolder = try container.decodeIfPresent(Bool.self, forKey: .isFolder)
        runTimeTicks = container.decodeInt64IfPresent(forKey: .runTimeTicks)
        indexNumber = container.decodeIntIfPresent(forKey: .indexNumber)
        parentIndexNumber = container.decodeIntIfPresent(forKey: .parentIndexNumber)
        sortName = try container.decodeIfPresent(String.self, forKey: .sortName)
        productionYear = try container.decodeIfPresent(Int.self, forKey: .productionYear)
        imageTags = try container.decodeIfPresent([String: String].self, forKey: .imageTags)
        dateCreated = container.decodeEmbyDateIfPresent(forKey: .dateCreated)
        userData = try container.decodeIfPresent(EmbyUserData.self, forKey: .userData)
        // Only in this app's own snapshots; an entry it can't read just becomes a plain item.
        netease = (try? container.decodeIfPresent(NeteaseTrack.self, forKey: .netease)) ?? nil
        isCue = (try? container.decodeIfPresent(Bool.self, forKey: .isCue)) ?? nil
        isMissing = (try? container.decodeIfPresent(Bool.self, forKey: .isMissing)) ?? nil
    }

    var artistLine: String {
        if let artists, !artists.isEmpty {
            return artists.joined(separator: ", ")
        }
        return albumArtist ?? "Unknown Artist"
    }

    var subtitle: String {
        [artistLine, album].compactMap { value in
            guard let value, !value.isEmpty else { return nil }
            return value
        }.joined(separator: " - ")
    }

    var duration: TimeInterval {
        guard let runTimeTicks else { return 0 }
        return TimeInterval(runTimeTicks) / 10_000_000
    }

    // Item types are ASCII identifiers, and these run for every item in whole-library loops,
    // where a locale-aware comparison is needless work.
    var isAudio: Bool {
        type?.equalsIgnoringASCIICase("Audio") == true ||
            type?.equalsIgnoringASCIICase("AudioBook") == true ||
            mediaType?.equalsIgnoringASCIICase("Audio") == true
    }

    var isAudiobookAudio: Bool {
        type?.equalsIgnoringASCIICase("AudioBook") == true
    }

    var canContainAudio: Bool {
        isFolder == true && !isAudio
    }

    /// The quality tag, then the status tags.
    var audioInfoTags: [String] {
        [qualityTag].compactMap { $0 } + statusTags
    }

    /// The format and bitrate, shown under a song row's time: 「flac 1411k」, 「mp3 320k」.
    var qualityTag: String? {
        if let netease {
            // Lowercase like the library's own format tags (flac, m4a).
            return netease.bitrate.map { "mp3 \($0.kilobitText)" }
        }
        return libraryAudioInfoTagText
    }

    /// Tags about the song itself, shown after the artist: 「VIP」 on NetEase VIP songs.
    var statusTags: [String] {
        netease?.isVIP == true ? ["VIP"] : isMissing == true ? ["文件不可用"] : []
    }

    private var libraryAudioInfoTagText: String? {
        let format = preferredAudioFormat
        let bitrate = preferredBitrate

        switch (format, bitrate) {
        case let (format?, bitrate?):
            return "\(format) \(bitrate.kilobitText)"
        case let (format?, nil):
            return format
        case let (nil, bitrate?):
            return bitrate.kilobitText
        default:
            return nil
        }
    }

    var audioCacheFileExtension: String {
        let rawValue = firstNonEmpty(
            container,
            mediaSources?.first?.container,
            mediaSources?.first?.audioStream?.codec
        )
        return rawValue.flatMap(Self.audioFileExtension) ?? "audio"
    }

    private var preferredAudioFormat: String? {
        let rawValue = firstNonEmpty(
            container,
            mediaSources?.first?.container,
            mediaSources?.first?.audioStream?.codec
        )
        return rawValue.map(Self.normalizedAudioFormat)
    }

    /// Bitrate of the original file in bits per second, when the server reported one.
    var sourceBitrate: Int? {
        preferredBitrate
    }

    private var preferredBitrate: Int? {
        firstPositive(
            bitrate,
            mediaSources?.first?.bitrate,
            mediaSources?.first?.audioStream?.bitRate
        )
    }

    private static func normalizedAudioFormat(_ value: String) -> String {
        let normalized = value
            .split(separator: ",")
            .first
            .map(String.init) ?? value
        return normalized
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private static func audioFileExtension(_ value: String) -> String? {
        let normalized = normalizedAudioFormat(value)
        switch normalized {
        case "mpeg", "mpga":
            return "mp3"
        case "alac":
            return "m4a"
        case "wave":
            return "wav"
        case "x-flac":
            return "flac"
        default:
            let allowed = CharacterSet.alphanumerics
            let sanitized = normalized.unicodeScalars.filter { allowed.contains($0) }
            guard !sanitized.isEmpty else { return nil }
            return String(String.UnicodeScalarView(sanitized))
        }
    }

    private func firstNonEmpty(_ values: String?...) -> String? {
        values.compactMap { value in
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed?.isEmpty == false ? trimmed : nil
        }.first
    }

    private func firstPositive(_ values: Int?...) -> Int? {
        for value in values {
            if let value, value > 0 {
                return value
            }
        }
        return nil
    }
}

struct EmbyMediaSource: Codable, Hashable {
    let id: String?
    let container: String?
    let bitrate: Int?
    let mediaStreams: [EmbyMediaStream]?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case container = "Container"
        case bitrate = "Bitrate"
        case mediaStreams = "MediaStreams"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        self.container = try container.decodeIfPresent(String.self, forKey: .container)
        bitrate = container.decodeIntIfPresent(forKey: .bitrate)
        mediaStreams = try container.decodeIfPresent([EmbyMediaStream].self, forKey: .mediaStreams)
    }

    var audioStream: EmbyMediaStream? {
        mediaStreams?.first { stream in
            stream.type?.localizedCaseInsensitiveCompare("Audio") == .orderedSame ||
                stream.codec != nil
        }
    }
}

struct EmbyMediaStream: Codable, Hashable {
    let type: String?
    let codec: String?
    let bitRate: Int?

    enum CodingKeys: String, CodingKey {
        case type = "Type"
        case codec = "Codec"
        case bitRate = "BitRate"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decodeIfPresent(String.self, forKey: .type)
        codec = try container.decodeIfPresent(String.self, forKey: .codec)
        bitRate = container.decodeIntIfPresent(forKey: .bitRate)
    }
}

struct EmbyUserData: Codable, Hashable {
    let playCount: Int?
    let lastPlayedDate: Date?
    let playbackPositionTicks: Int64?
    let played: Bool?
    let isFavorite: Bool?

    enum CodingKeys: String, CodingKey {
        case playCount = "PlayCount"
        case lastPlayedDate = "LastPlayedDate"
        case playbackPositionTicks = "PlaybackPositionTicks"
        case played = "Played"
        case isFavorite = "IsFavorite"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        playCount = container.decodeIntIfPresent(forKey: .playCount)
        lastPlayedDate = container.decodeEmbyDateIfPresent(forKey: .lastPlayedDate)
        playbackPositionTicks = container.decodeInt64IfPresent(forKey: .playbackPositionTicks)
        played = try container.decodeIfPresent(Bool.self, forKey: .played)
        isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite)
    }

    init(isFavorite: Bool, lastPlayedDate: Date?) {
        playCount = nil
        self.lastPlayedDate = lastPlayedDate
        playbackPositionTicks = nil
        played = nil
        self.isFavorite = isFavorite
    }

    var playbackPosition: TimeInterval {
        guard let playbackPositionTicks else { return 0 }
        return TimeInterval(playbackPositionTicks) / 10_000_000
    }
}

struct MusicAlbum: Identifiable, Hashable {
    let id: String
    let title: String
    let artist: String
    let songs: [AudioItem]

    var representativeSong: AudioItem? { songs.first }
    var yearText: String {
        songs.compactMap(\.productionYear).min().map(String.init) ?? ""
    }
}

struct MusicArtist: Identifiable, Hashable {
    let id: String
    let name: String
    let songs: [AudioItem]

    var representativeSong: AudioItem? { songs.first }
}

struct Audiobook: Identifiable, Codable, Hashable {
    let id: String
    let title: String
    let author: String
    let episodes: [AudioItem]

    var representativeEpisode: AudioItem? { episodes.first }
    var episodeCount: Int { episodes.count }
}

struct IndexedSection<Item: Identifiable>: Identifiable {
    let title: String
    let items: [Item]

    var id: String { title }
}

extension IndexedSection: Sendable where Item: Sendable {}

enum PinyinIndexer {
    /// Returns no sections once its task is cancelled: transliterating every title is the slow
    /// part of indexing a large library, and a cancelled build is dropped by its caller anyway.
    static func sections<Item>(for items: [Item], title: KeyPath<Item, String>) -> [IndexedSection<Item>] where Item: Identifiable {
        var grouped: [String: [Item]] = [:]
        for item in items {
            if Task.isCancelled { return [] }
            grouped[indexTitle(for: item[keyPath: title]), default: []].append(item)
        }

        return grouped.keys
            .sorted(by: sectionSort)
            .compactMap { key in
                guard let values = grouped[key] else { return nil }
                let sorted = values.sorted {
                    $0[keyPath: title].localizedCaseInsensitiveCompare($1[keyPath: title]) == .orderedAscending
                }
                return IndexedSection(title: key, items: sorted)
            }
    }

    private static func indexTitle(for value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "#" }

        let mutable = NSMutableString(string: trimmed) as CFMutableString
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)

        let latin = String(mutable).uppercased()
        guard let scalar = latin.unicodeScalars.first,
              CharacterSet.uppercaseLetters.contains(scalar) else {
            return "#"
        }

        return String(Character(scalar))
    }

    private static func sectionSort(_ left: String, _ right: String) -> Bool {
        if left == "#" { return false }
        if right == "#" { return true }
        return left < right
    }
}

struct MusicPlaylist: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    let description: String
    let songs: [AudioItem]
    let songCount: Int?

    init(
        id: String,
        name: String,
        description: String,
        songs: [AudioItem],
        songCount: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.songs = songs
        self.songCount = songCount
    }

    var displaySongCount: Int {
        songCount ?? songs.count
    }

    var hasCompleteSongList: Bool {
        // With no count from the server, an empty list means "not loaded yet", not "empty".
        songCount.map { $0 <= songs.count } ?? !songs.isEmpty
    }

    var isServerEditable: Bool {
        !["recent", "long", "short"].contains(id)
    }
}

extension Array where Element == AudioItem {
    /// The same songs in the same order, ignoring `userData` (see `AudioItem.hasSameMetadata(as:)`).
    func hasSameMetadata(as other: [AudioItem]) -> Bool {
        count == other.count && zip(self, other).allSatisfy { $0.hasSameMetadata(as: $1) }
    }

    var musicAlbums: [MusicAlbum] {
        let grouped = Dictionary(grouping: self, by: \.albumGroupId)

        return grouped.map { groupId, songs in
            let sortedSongs = songs.sorted(by: Self.trackOrderSort)
            let first = sortedSongs.first
            return MusicAlbum(
                id: groupId,
                title: first?.albumTitle ?? "Unknown Album",
                artist: first?.albumArtist ?? first?.artistLine ?? "Unknown Artist",
                songs: sortedSongs
            )
        }
        .sorted { left, right in
            let titleOrder = left.title.localizedCaseInsensitiveCompare(right.title)
            if titleOrder != .orderedSame {
                return titleOrder == .orderedAscending
            }
            return left.artist.localizedCaseInsensitiveCompare(right.artist) == .orderedAscending
        }
    }

    var musicArtists: [MusicArtist] {
        let pairs = flatMap { song -> [(String, AudioItem)] in
            let artists = song.artists?.isEmpty == false ? song.artists! : [song.albumArtist ?? "Unknown Artist"]
            return artists.map { ($0, song) }
        }
        let grouped = Dictionary(grouping: pairs, by: \.0)

        return grouped.map { name, values in
            MusicArtist(id: name, name: name, songs: values.map(\.1))
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var generatedPlaylists: [MusicPlaylist] {
        let recent = Array(prefix(30))
        let longSongs = filter { $0.duration >= 300 }
        let shortSongs = filter { $0.duration > 0 && $0.duration < 240 }

        return [
            MusicPlaylist(id: "recent", name: "最近播放", description: "按当前资料库生成", songs: recent),
            MusicPlaylist(id: "long", name: "沉浸聆听", description: "时长较长的曲目", songs: longSongs),
            MusicPlaylist(id: "short", name: "短歌精选", description: "适合快速播放", songs: shortSongs)
        ].filter { !$0.songs.isEmpty }
    }

    var audiobooks: [Audiobook] {
        let grouped = Dictionary(grouping: self) { episode in
            episode.audiobookGroupId
        }

        return grouped.map { groupId, episodes in
            let sortedEpisodes = episodes.sorted(by: Self.trackOrderSort)
            let first = sortedEpisodes.first
            return Audiobook(
                id: groupId,
                title: first?.audiobookTitle ?? "未知有声书",
                author: first?.audiobookAuthor ?? "未知作者",
                episodes: sortedEpisodes
            )
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// Disc number, then track number, then name — the order tracks appear on the album.
    private static func trackOrderSort(_ left: AudioItem, _ right: AudioItem) -> Bool {
        let leftParentIndex = left.parentIndexNumber ?? Int.max
        let rightParentIndex = right.parentIndexNumber ?? Int.max
        if leftParentIndex != rightParentIndex {
            return leftParentIndex < rightParentIndex
        }

        let leftIndex = left.indexNumber ?? Int.max
        let rightIndex = right.indexNumber ?? Int.max
        if leftIndex != rightIndex {
            return leftIndex < rightIndex
        }

        let leftSortName = left.sortName ?? left.name
        let rightSortName = right.sortName ?? right.name
        return leftSortName.localizedStandardCompare(rightSortName) == .orderedAscending
    }
}

extension AudioItem {
    var albumTitle: String {
        firstNonEmpty(album) ?? "Unknown Album"
    }

    /// Emby's AlbumId when available. Otherwise album title plus album artist, so that
    /// same-named albums ("Greatest Hits") by different artists stay separate.
    var albumGroupId: String {
        if let albumId = firstNonEmpty(albumId) {
            return albumId
        }
        return "\(albumTitle)\u{1F}\(firstNonEmpty(albumArtist) ?? "")"
    }

    func matchesSearch(_ term: String) -> Bool {
        name.localizedCaseInsensitiveContains(term) ||
            album?.localizedCaseInsensitiveContains(term) == true ||
            artistLine.localizedCaseInsensitiveContains(term)
    }

    /// Equal apart from `userData`. Play counts and last-played dates change whenever anything
    /// is played, so including them makes almost every library refresh look like a change.
    /// Compares every other stored property; keep it in step when adding one. `dateCreated` is
    /// compared to the second: Emby sends seven fractional digits, which a snapshot can't keep
    /// exactly (and older snapshots didn't keep at all).
    func hasSameMetadata(as other: AudioItem) -> Bool {
        // Separate conditions rather than one `&&` chain, which is slow to type-check.
        guard id == other.id, name == other.name, album == other.album, albumId == other.albumId,
              albumPrimaryImageTag == other.albumPrimaryImageTag, artists == other.artists,
              albumArtist == other.albumArtist, parentId == other.parentId,
              primaryImageItemId == other.primaryImageItemId, type == other.type,
              mediaType == other.mediaType, container == other.container, bitrate == other.bitrate,
              mediaSources == other.mediaSources, isFolder == other.isFolder,
              runTimeTicks == other.runTimeTicks, indexNumber == other.indexNumber,
              parentIndexNumber == other.parentIndexNumber, sortName == other.sortName,
              productionYear == other.productionYear, imageTags == other.imageTags,
              netease == other.netease, isCue == other.isCue, isMissing == other.isMissing else {
            return false
        }
        return Self.isSameSecond(dateCreated, other.dateCreated)
    }

    private static func isSameSecond(_ lhs: Date?, _ rhs: Date?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (left?, right?):
            return abs(left.timeIntervalSince(right)) < 1
        default:
            return false
        }
    }
}

private extension AudioItem {
    var audiobookGroupId: String {
        firstNonEmpty(albumId, album, parentId, primaryImageItemId) ?? id
    }

    var audiobookTitle: String {
        firstNonEmpty(album, name) ?? "未知有声书"
    }

    var audiobookAuthor: String {
        firstNonEmpty(albumArtist, artists?.joined(separator: ", ")) ?? "未知作者"
    }
}

private extension KeyedDecodingContainer {
    func decodeStringArrayIfPresent(forKey key: Key) -> [String]? {
        if let values = try? decodeIfPresent([String].self, forKey: key) {
            return values
        }
        if let value = try? decodeIfPresent(String.self, forKey: key), !value.isEmpty {
            return [value]
        }
        return nil
    }

    func decodeInt64IfPresent(forKey key: Key) -> Int64? {
        if let value = try? decodeIfPresent(Int64.self, forKey: key) {
            return value
        }
        if let value = try? decodeIfPresent(String.self, forKey: key) {
            return Int64(value)
        }
        return nil
    }

    func decodeIntIfPresent(forKey key: Key) -> Int? {
        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            return value
        }
        if let value = try? decodeIfPresent(String.self, forKey: key) {
            return Int(value)
        }
        return nil
    }

    func decodeEmbyDateIfPresent(forKey key: Key) -> Date? {
        // Emby and this app's snapshots both store ISO 8601 strings, so the string goes first:
        // decoding `Date` first threw (and was caught) for every item in the library.
        if let rawValue = try? decodeIfPresent(String.self, forKey: key) {
            guard !rawValue.isEmpty else { return nil }
            return embyFractionalDateFormatter.date(from: rawValue)
                ?? embyStandardDateFormatter.date(from: rawValue)
        }
        return try? decodeIfPresent(Date.self, forKey: key)
    }
}

private extension String {
    /// Case-insensitive equality for ASCII letters only; other characters must match exactly.
    func equalsIgnoringASCIICase(_ other: String) -> Bool {
        guard utf8.count == other.utf8.count else { return false }
        return zip(utf8, other.utf8).allSatisfy { left, right in
            // ASCII upper- and lowercase letters differ only in bit 0x20.
            if left == right { return true }
            let folded: UInt8 = left | 0x20
            return (left ^ right) == 0x20 && (0x61...0x7A).contains(folded)
        }
    }
}

// Shared because the library decode parses thousands of dates; creating formatters is costly.
// ISO8601DateFormatter is thread-safe for parsing once configured.
nonisolated(unsafe) private let embyFractionalDateFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
}()

nonisolated(unsafe) private let embyStandardDateFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter
}()

/// Dates in this app's snapshots: ISO 8601 with fractional seconds, like Emby's own, so a date
/// read back from a snapshot matches the same date fresh from the server. Without them every
/// item's `dateCreated` differed after a cached launch, and the first refresh rebuilt everything.
/// Snapshots written before, without fractional seconds, still read.
enum SnapshotDateCoding {
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, dateEncoder in
            var container = dateEncoder.singleValueContainer()
            try container.encode(embyFractionalDateFormatter.string(from: date))
        }
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dateDecoder in
            let container = try dateDecoder.singleValueContainer()
            let rawValue = try container.decode(String.self)
            guard let date = embyFractionalDateFormatter.date(from: rawValue)
                ?? embyStandardDateFormatter.date(from: rawValue) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Not an ISO 8601 date: \(rawValue)"
                )
            }
            return date
        }
        return decoder
    }
}

extension TimeInterval {
    var musicDurationText: String {
        guard isFinite, self > 0 else { return "--:--" }
        let totalSeconds = Int(self.rounded())
        return "\(totalSeconds / 60):\(String(format: "%02d", totalSeconds % 60))"
    }

    /// A playback position or length as "m:ss", rounded to the second. Minutes go past 59
    /// rather than adding an hour field; zero, negative and non-finite values read "0:00".
    var playbackClockText: String {
        guard isFinite, self > 0 else { return "0:00" }
        // Capped so a bogus huge value can't overflow `Int`.
        let totalSeconds = Int(Swift.min(self, 1e12).rounded())
        return "\(totalSeconds / 60):\(String(format: "%02d", totalSeconds % 60))"
    }
}

private extension Int {
    var kilobitText: String {
        "\(Swift.max(Int((Double(self) / 1_000).rounded()), 1))k"
    }
}
