import CryptoKit
import Foundation
import Observation

/// The tab the app opens on (设置 › 自定义首页).
enum StartPage: String, CaseIterable, Identifiable {
    case home
    case browse
    case netease

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home:
            return "主页"
        case .browse:
            return "发现"
        case .netease:
            return "云音乐"
        }
    }
}

/// The Emby side of the app: the session, the library and everything derived from it, and the
/// settings. Focused helpers keep the parts that stand on their own: `AccountContentPersistence`
/// the cached library, `FavoritesSync` the favourites, `AudiobookProgressTracker` where audiobooks
/// were left, `SessionVault` and `AccountPreferences` the session and per-account settings.
/// This type ties them to the session and forwards to them, so views see one API.
@MainActor
@Observable
final class AppStore {
    private(set) var session: ServerSession?
    /// Set through `applySongs(_:)` so derived data (albums, artists, index sections) is
    /// computed off the main thread and published together with the songs.
    private(set) var songs: [AudioItem] = []
    var searchResults: [AudioItem] = []
    private var isConnecting = false
    private var isRefreshingLibrary = false
    var isLoading: Bool { isConnecting || isRefreshingLibrary }
    /// True while cached content is being read at launch, so pages show their skeletons
    /// instead of an empty "暂无资料库" state for that moment.
    private(set) var isRestoringCachedContent = false

    /// Whether content is on its way, from the cache or from Emby. Drives skeleton screens.
    var isLoadingContent: Bool {
        isLoading || isRestoringCachedContent
    }
    var isSearching = false
    /// Why the last search failed. Kept apart from `errorMessage`, which is about the library.
    private(set) var searchErrorMessage: String?
    /// Terms searched on 搜索, newest first. Saved per Emby account, like the play history.
    private(set) var recentSearches: [String] = []
    /// The playlist ids in the order arranged on 我的歌单, kept on this device: Emby stores no
    /// order for a user's playlists. See `orderedPlaylists`.
    private(set) var playlistOrder: [String] = []
    private(set) var hasLoadedInitialContent = false
    var errorMessage: String?
    var favoriteErrorMessage: String?
    /// The server no longer accepts this session's token: it expired, or the session was signed
    /// out on the server. The cached library stays browsable; nothing that asks the server works
    /// until the user signs in again. Cleared by any sign-in or sign-out.
    private(set) var isSessionExpired = false
    /// Shows 「登录已过期」 with 「重新登录」.
    var isSessionExpiredPromptPresented = false
    /// 「重新登录」 was chosen: sign-in shows over the app, with the account's server and user
    /// filled in, until a sign-in succeeds or it's cancelled.
    var isReauthenticating = false
    private var libraryStatusState: LibraryStatus = .notConnected
    /// The library's state in a short sentence, for 设置 and empty pages.
    var libraryStatus: String { libraryStatusState.text }
    var favoriteSongIds: Set<String> { favorites.ids }
    var favoriteSongs: [AudioItem] { favorites.songs }
    var serverFavoriteSongs: [AudioItem] { favorites.serverSongs }
    /// Songs deleted from the server this session. Detail screens hold their own copies of song
    /// lists, so lists filter these out to drop a deleted row everywhere at once.
    private(set) var deletedSongIds: Set<String> = [] {
        didSet { netease.updateLibrary(songs, version: libraryVersion, deletedSongIds: deletedSongIds) }
    }
    /// The play history, newest first: library songs only (see `registerPlayback(song:)`).
    private(set) var recentSongIds: [String] = []
    var cellularOnlineQuality: OnlinePlaybackQuality = .standard {
        didSet {
            defaults.set(cellularOnlineQuality.rawValue, forKey: cellularOnlineQualityKey)
            player?.setPlaybackQualityPreferences(playbackQualityPreferences)
        }
    }
    /// 局域网: Wi-Fi with the server answering at its local address.
    var localNetworkOnlineQuality: OnlinePlaybackQuality = .lossless {
        didSet {
            defaults.set(localNetworkOnlineQuality.rawValue, forKey: localNetworkOnlineQualityKey)
            player?.setPlaybackQualityPreferences(playbackQualityPreferences)
        }
    }
    /// 外网 Wi-Fi: Wi-Fi away from the server's network, reaching it over the internet.
    var wifiOnlineQuality: OnlinePlaybackQuality = .veryHigh {
        didSet {
            defaults.set(wifiOnlineQuality.rawValue, forKey: wifiOnlineQualityKey)
            player?.setPlaybackQualityPreferences(playbackQualityPreferences)
        }
    }
    var startPage: StartPage = .home {
        didSet { defaults.set(startPage.rawValue, forKey: startPageKey) }
    }
    var keepsScreenAwakeOnPlayerPage = false {
        didSet { defaults.set(keepsScreenAwakeOnPlayerPage, forKey: keepsScreenAwakeKey) }
    }
    private(set) var isRefreshingDailyRecommendation = false

    // Cached derived data — recomputed only when source media changes
    private(set) var albums: [MusicAlbum] = []
    private(set) var artists: [MusicArtist] = []
    private(set) var artistSections: [IndexedSection<MusicArtist>] = []
    private(set) var playlists: [MusicPlaylist] = []
    @ObservationIgnored private var generatedPlaylists: [MusicPlaylist] = []
    /// Set through `applyAudiobookEpisodes(_:)` so grouping and indexing run off the main thread.
    private(set) var audiobookEpisodes: [AudioItem] = []
    private(set) var audiobooks: [Audiobook] = []
    private(set) var audiobookSections: [IndexedSection<Audiobook>] = []
    var audiobookProgress: [String: AudiobookPlaybackProgress] { audiobookTracker.progress }
    private(set) var recentSongs: [AudioItem] = []
    /// The songs actually played, newest first; `recentSongs` falls back to library songs when
    /// nothing has been played yet.
    private(set) var recentlyPlayedSongs: [AudioItem] = []
    private(set) var dailyRecommendedSongs: [AudioItem] = []
    private(set) var recentlyAddedSongs: [AudioItem] = []
    private(set) var mostPlayedSongs: [AudioItem] = []

    @ObservationIgnored private var activePlaylistCreates: Set<String> = []
    private let client: any MusicSource
    /// The NetEase Cloud Music account and lists; independent of the Emby session.
    let netease: NeteaseStore
    private let favorites: FavoritesSync
    private let audiobookTracker: AudiobookProgressTracker
    /// `.standard` in the app; tests pass a suite of their own.
    private let defaults: UserDefaults
    /// Where per-account data is kept: Application Support/PrivSong in the app.
    private let dataDirectory: URL
    /// For the server's public info, which keys the account (`EmbyServerIdentity`).
    private let serverInfoSession: URLSession
    private let sessionVault: SessionVault
    private let legacyAccountKey = "LegacyEmbyAccount"
    private let cellularOnlineQualityKey = "CellularOnlinePlaybackQuality"
    /// The single Wi-Fi setting of earlier versions, chosen for streaming at home, now the 局域网 one.
    private let localNetworkOnlineQualityKey = "WiFiOnlinePlaybackQuality"
    private let wifiOnlineQualityKey = "RemoteWiFiOnlinePlaybackQuality"
    private let startPageKey = "StartPage"
    /// The earlier 「发现页作为首页」 switch, replaced by `startPage`.
    private let startsOnBrowseKey = "StartsOnBrowse"
    private let keepsScreenAwakeKey = "KeepsScreenAwakeOnPlayerPage"
    private let highRefreshRateKey = "PrefersHighRefreshRate"
    private let audioCacheLimitKey = "AudioCacheLimitMB"
    private let searchResultLimit = 100
    private let recentSearchLimit = 10
    private let recentSongLimit = 50
    /// Coming back to the app refreshes a library last refreshed this long ago.
    private let libraryStaleInterval: TimeInterval = 4 * 3600
    /// The current time; tests move it to another day.
    @ObservationIgnored var now: () -> Date = { Date() }
    @ObservationIgnored private var activeSearchToken: UUID?
    /// Matches the term against the library off the main actor; cancelled by a newer search.
    @ObservationIgnored private var searchFilterTask: Task<[AudioItem], Never>?
    @ObservationIgnored private var sessionGeneration = UUID()
    @ObservationIgnored private var signInAttempt: UUID?
    @ObservationIgnored private var libraryRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var lastLibraryRefreshStart: Date?
    @ObservationIgnored private var playlistRevision = 0
    @ObservationIgnored private var libraryCacheSavedAt: Date?
    @ObservationIgnored private var dailyRecommendationDay: Int?
    @ObservationIgnored private var audiobookEpisodeBookIds: [String: String] = [:]
    @ObservationIgnored private var songsById: [String: AudioItem] = [:]
    @ObservationIgnored private var derivedDataGeneration = 0
    /// The library derivation in flight; a newer library or a session change cancels it.
    @ObservationIgnored private var libraryDerivationTask: Task<LibraryUpdate?, Never>?
    @ObservationIgnored private var dailyRecommendationTask: Task<[AudioItem], Never>?
    /// Changes whenever the songs' metadata does (not on play counts alone); see
    /// `NeteaseStore.updateLibrary`.
    private(set) var libraryVersion = 0
    /// Whether the whole song list has been loaded, from the server or a library snapshot. Library
    /// snapshots wait for it: one written before, without the songs, hid the home snapshot's
    /// 每日推荐 and 最近添加 at the next launch.
    @ObservationIgnored private var hasLoadedFullLibrary = false
    /// Songs or audiobook episodes changed since the library snapshot's items file was written.
    @ObservationIgnored private var libraryItemsNeedSaving = false
    /// When home content was last fetched from the server; a full refresh shortly after reuses it.
    @ObservationIgnored private var homeContentFetchedAt: Date?
    @ObservationIgnored private var audiobookDataGeneration = 0
    @ObservationIgnored private var audiobookDerivationTask: Task<AudiobookUpdate?, Never>?

    @ObservationIgnored weak var player: PlayerController? {
        didSet {
            player?.setPlaybackQualityPreferences(playbackQualityPreferences)
            player?.setSession(session, migratesLegacy: session.map { ownsLegacyData($0.account) } ?? false)
            player?.isAudiobookEpisode = { [weak self] item in
                self?.audiobookEpisodeBookIds[item.id] != nil
            }
            player?.netease = netease
            player?.onPlaybackPositionChanged = { [weak self] item, position, duration, isFinished, isCheckpoint in
                self?.recordAudiobookPlayback(
                    item: item,
                    position: position,
                    duration: duration,
                    isFinished: isFinished,
                    isCheckpoint: isCheckpoint
                )
            }
            // Every song that starts playing goes into 最近播放, however it was started: a tap,
            // next or previous, the queue running on, or a queue restored at launch.
            player?.onSongStarted = { [weak self] song in
                self?.registerPlayback(song: song)
            }
            // The saved play queue lists the library's songs by ID, to be looked up in the
            // library snapshot at the next launch. Only once the whole library has loaded: that's
            // what the snapshot holds.
            player?.libraryItemFilter = { [weak self] in
                guard let self, self.hasLoadedFullLibrary else { return nil }
                let songs = self.songsById
                let episodes = self.audiobookEpisodeBookIds
                return { id in songs[id] != nil || episodes[id] != nil }
            }
            // A track that failed for a token the server turns down asks to sign in again, even
            // when that was already said and put off.
            player?.onSessionUnauthorized = { [weak self] session, interruptedPlayback in
                self?.reportSessionExpired(session, prompts: interruptedPlayback)
            }
        }
    }

    /// The song played last, shown in the mini player before anything plays. Only a song that
    /// was really played: with no play history there's none, rather than an arbitrary library song.
    var lastPlayedSong: AudioItem? {
        recentlyPlayedSongs.first
    }

    /// The server can be browsed by folder.
    private(set) var hasFolders = true

    var playlistNameLimit: Int { session?.kind.playlistNameLimit ?? 120 }

    var hasHomeContent: Bool {
        !songs.isEmpty || !playlists.isEmpty || !audiobooks.isEmpty
    }

    var hasLibraryCategoryContent: Bool {
        !songs.isEmpty || !audiobooks.isEmpty
    }

    var hasBrowseContent: Bool {
        !dailyRecommendedSongs.isEmpty || !recentlyAddedSongs.isEmpty || !mostPlayedSongs.isEmpty
    }

    var playbackQualityPreferences: PlaybackQualityPreferences {
        PlaybackQualityPreferences(
            cellularQuality: cellularOnlineQuality,
            wifiQuality: wifiOnlineQuality,
            localNetworkQuality: localNetworkOnlineQuality
        )
    }

    /// 局域网 / 外网 Wi-Fi / 移动网络, in the order of the settings page.
    var playbackQualitySummary: String {
        "\(localNetworkOnlineQuality.title) / \(wifiOnlineQuality.title) / \(cellularOnlineQuality.title)"
    }

    func play(
        song: AudioItem,
        in songs: [AudioItem],
        selectedQueueIndex: Int? = nil,
        startPosition: TimeInterval = 0,
        durationOverride: TimeInterval? = nil,
        shuffle: Bool? = nil
    ) {
        guard let session, let queue = PlaybackQueue.playable(songs, from: song, at: selectedQueueIndex) else { return }
        // 最近播放 is recorded by the player's `onSongStarted` once the song really starts.
        player?.play(
            song: queue.song,
            in: queue.songs,
            selectedQueueIndex: queue.index,
            session: session,
            startPosition: startPosition,
            durationOverride: durationOverride,
            shuffle: shuffle
        )
    }

    func playAudiobook(_ audiobook: Audiobook) {
        guard let target = audiobookTracker.resumeTarget(for: audiobook) else { return }
        play(
            song: target.episode,
            in: audiobook.episodes,
            startPosition: target.position,
            durationOverride: target.duration,
            shuffle: false
        )
    }

    /// Audiobooks always play in order: `shuffle: false` also turns off the music's repeat mode.
    func restartAudiobook(_ audiobook: Audiobook) {
        guard let firstEpisode = audiobook.episodes.first else { return }
        play(song: firstEpisode, in: audiobook.episodes, startPosition: 0, shuffle: false)
    }

    func playAudiobookEpisode(_ episode: AudioItem, in audiobook: Audiobook) {
        play(
            song: episode,
            in: audiobook.episodes,
            startPosition: audiobookTracker.resumePosition(for: episode),
            durationOverride: audiobookTracker.resumeDuration(for: episode),
            shuffle: false
        )
    }

    func playNext(_ song: AudioItem) {
        guard song.isMissing != true else { return }
        player?.playNext(song)
    }

    func addToQueueEnd(_ song: AudioItem) {
        guard song.isMissing != true else { return }
        player?.addToQueueEnd(song)
    }

    init(
        client: any MusicSource = MusicClient(),
        restoresSession: Bool = true,
        defaults: UserDefaults = .standard,
        dataDirectory: URL = AccountStorage.legacyDirectory,
        serverInfoSession: URLSession = .shared,
        netease: NeteaseStore? = nil
    ) {
        self.client = client
        self.defaults = defaults
        self.dataDirectory = dataDirectory
        self.serverInfoSession = serverInfoSession
        self.netease = netease ?? NeteaseStore(defaults: defaults)
        favorites = FavoritesSync()
        audiobookTracker = AudiobookProgressTracker()
        sessionVault = SessionVault(defaults: defaults)
        favorites.onChange = { [weak self] ids in
            self?.persistFavoriteSongIds(ids)
        }
        audiobookTracker.onChange = { [weak self] progress in
            self?.saveAudiobookProgress(progress)
        }
        restoreLocalState()
        if restoresSession { restoreSession() }
        Task.detached(priority: .utility) {
            DiskCacheMaintenance.removeOrphanedFiles()
            ArtworkDiskCache.trimToLimit()
        }
    }

    // MARK: Session

    func signIn(kind: ServerKind = .emby, server: String, username: String, password: String) async {
        let attempt = UUID()
        signInAttempt = attempt
        isConnecting = true
        errorMessage = nil
        defer {
            if signInAttempt == attempt {
                signInAttempt = nil
                isConnecting = false
            }
        }
        do {
            let authenticated = try await client.authenticate(kind: kind, server: server, username: username, password: password)
            guard signInAttempt == attempt, !Task.isCancelled else { return }
            // Keyed by the server's own Id, so the same server at another address signs in to
            // the same account. Should the server not tell it now, the Id seen before for this
            // address stands in; with neither, the address keys the account as before.
            let addressAccount = authenticated.addressAccount
            let fetchedServerId: String?
            if kind == .emby {
                fetchedServerId = await EmbyServerIdentity.fetchServerId(at: authenticated.serverURL, session: serverInfoSession)
            } else {
                fetchedServerId = authenticated.serverId
            }
            guard signInAttempt == attempt, !Task.isCancelled else { return }
            if let fetchedServerId {
                sessionVault.rememberServerId(fetchedServerId, for: addressAccount)
            }
            let identified = authenticated.withServerId(fetchedServerId ?? sessionVault.knownServerId(for: addressAccount))
            if let folders = adoptAddressKeyedSettings(of: identified) {
                await moveAccountFolder(from: folders.from, to: folders.to)
                guard signInAttempt == attempt, !Task.isCancelled else { return }
            }
            let accountChanged = session?.account != identified.account
            activateSession(identified)
            persist(identified)
            let generation = sessionGeneration
            if accountChanged || !hasLoadedInitialContent {
                await restoreAccountContent(for: identified, generation: generation)
            }
            guard sessionGeneration == generation else { return }
            if !hasLoadedInitialContent {
                await loadInitialHomeContent(session: identified, generation: generation)
            }
            guard sessionGeneration == generation else { return }
            Task {
                guard sessionGeneration == generation else { return }
                await refreshLibrary()
            }
        } catch is CancellationError {
        } catch {
            guard signInAttempt == attempt else { return }
            let message = await Self.connectionError(error, kind: kind, server: server)
            guard signInAttempt == attempt else { return }
            errorMessage = message
        }
    }

    private static func connectionError(_ error: Error, kind: ServerKind, server: String) async -> String {
        guard let urlError = error as? URLError,
              let url = try? kind.normalizedServerURL(server), let host = url.host,
              isLocalHost(host) else {
            return error.localizedDescription
        }
        switch urlError.code {
        case .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .timedOut:
            if await EmbyClient.localNetworkAccessDenied(for: url) {
                return "本地网络访问被拒绝。请在系统设置中允许私音访问本地网络后重试。"
            }
            return "无法连接到局域网服务器。请检查服务器是否运行、地址是否正确，以及设备是否在同一网络。"
        default:
            return error.localizedDescription
        }
    }

    private static func isLocalHost(_ host: String) -> Bool {
        let name = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if name.contains(":") {
            return name == "::1" || name.hasPrefix("fe80:") || name.hasPrefix("fc") || name.hasPrefix("fd")
        }
        if name.hasSuffix(".local") || !name.contains(".") || name.hasPrefix("192.168.") ||
            name.hasPrefix("10.") || name.hasPrefix("127.") || name.hasPrefix("169.254.") {
            return true
        }
        let parts = name.split(separator: ".")
        return parts.first == "172" && parts.count == 4 && Int(parts[1]).map { (16...31).contains($0) } == true
    }

    /// The settings half of moving an account from its address-based key to its server-Id key:
    /// the "<name>.<account id>" values and the legacy-data owner move at once. Returns the
    /// account folders to move, or nil when the key didn't change.
    private func adoptAddressKeyedSettings(of session: ServerSession) -> (from: URL, to: URL)? {
        let previous = session.addressAccount
        let account = session.account
        guard previous != account else { return nil }
        accountPreferences(account).adopt(from: previous)
        if defaults.string(forKey: legacyAccountKey) == previous.id {
            defaults.set(account.id, forKey: legacyAccountKey)
        }
        return (previous.directory(in: dataDirectory), account.directory(in: dataDirectory))
    }

    /// Moves an account folder (library cache, audiobook progress, play queue) after the writes
    /// still queued for it.
    private func moveAccountFolder(from source: URL, to destination: URL) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            accountPersistenceQueue.async {
                _ = AccountStorage.moveFolder(from: source, to: destination)
                continuation.resume()
            }
        }
    }

    /// For a session saved before accounts were keyed by server Id: looks the Id up and saves it
    /// with the session, so the next launch moves the account to that key. Moving it now would
    /// pull the folder from under the library cache and the play queue in use.
    private func learnServerId(of session: ServerSession) {
        let urlSession = serverInfoSession
        Task { [weak self] in
            guard let serverId = await EmbyServerIdentity.fetchServerId(at: session.serverURL, session: urlSession),
                  let self, self.session?.account == session.account else { return }
            self.sessionVault.rememberServerId(serverId, for: session.addressAccount)
            self.sessionVault.saveServerId(of: session.withServerId(serverId))
        }
    }

    func signOut() {
        let account = session?.account
        // Not waited for: the server may be gone, or have dropped the login already.
        if let session { Task { [client] in await client.signOut(session) } }
        signInAttempt = nil
        isConnecting = false
        activateSession(nil, forgetPreviousAccount: true)
        sessionVault.clear()
        if let account {
            if ownsLegacyData(account) { defaults.set("", forKey: legacyAccountKey) }
            contentPersistence(for: account).clear()
            accountPreferences(account).removeAll()
            ArtworkLoader.shared.clear(scope: account.id)
        }
        URLCache.shared.removeAllCachedResponses()
    }

    private func activateSession(_ newSession: ServerSession?, forgetPreviousAccount: Bool = false) {
        let previousAccount = session?.account
        let accountChanged = newSession?.account != previousAccount
        // The stop callback checkpoints progress against the old session.
        player?.setSession(
            newSession,
            migratesLegacy: newSession.map { ownsLegacyData($0.account) } ?? false,
            forgetPreviousAccount: forgetPreviousAccount
        )
        // Saved under the previous account, before `session` changes.
        if accountChanged { flushAudiobookProgress() }
        session = newSession
        sessionGeneration = UUID()
        // A new token (signing in again keeps the account and its cached library) or none.
        isSessionExpired = false
        isSessionExpiredPromptPresented = false
        isReauthenticating = false
        libraryRefreshTask?.cancel()
        libraryRefreshTask = nil
        lastLibraryRefreshStart = nil
        isRefreshingLibrary = false
        isRestoringCachedContent = false
        activeSearchToken = nil
        searchFilterTask?.cancel()
        searchFilterTask = nil
        isSearching = false
        searchResults = []
        searchErrorMessage = nil
        favorites.dropPending()
        derivedDataGeneration += 1
        libraryDerivationTask?.cancel()
        libraryDerivationTask = nil
        dailyRecommendationTask?.cancel()
        dailyRecommendationTask = nil
        audiobookDataGeneration += 1
        audiobookDerivationTask?.cancel()
        audiobookDerivationTask = nil
        homeContentFetchedAt = nil
        if let newSession { checkFolderSupport(session: newSession, generation: sessionGeneration) }
        guard accountChanged else { return }

        clearSongs()
        audiobookTracker.reset()
        generatedPlaylists = []
        playlists = []
        clearAudiobooks()
        favorites.reset()
        recentSongIds = []
        recentSearches = newSession.map { storedRecentSearches(for: $0.account) } ?? []
        playlistOrder = newSession.map { accountPreferences($0.account).strings(.playlistOrder) } ?? []
        deletedSongIds = []
        dailyRecommendedSongs = []
        recentlyAddedSongs = []
        mostPlayedSongs = []
        dailyRecommendationDay = nil
        hasLoadedInitialContent = false
        hasLoadedFullLibrary = false
        libraryItemsNeedSaving = false
        libraryCacheSavedAt = nil
        errorMessage = nil
        favoriteErrorMessage = nil
        libraryStatusState = .notConnected
    }

    /// As last known until the server has answered.
    private func checkFolderSupport(session: ServerSession, generation: UUID) {
        let preferences = accountPreferences(session.account)
        hasFolders = !preferences.strings(.missingFeatures).contains("folders")
        Task {
            let supported = await client.supportsFolders(session: session)
            guard let supported, sessionGeneration == generation, supported != hasFolders else { return }
            hasFolders = supported
            preferences.set(supported ? [] : ["folders"], for: .missingFeatures)
        }
    }

    private func checkSession(_ generation: UUID) throws {
        try Task.checkCancellation()
        guard sessionGeneration == generation else { throw CancellationError() }
    }

    // MARK: Expired session

    /// The server turned `session`'s token down. Marks the session expired, keeping the cached
    /// library, and asks to sign in again: the first time, and again when `prompts` (a play that
    /// failed for it). A report for a session since replaced is ignored.
    func reportSessionExpired(_ session: ServerSession, prompts: Bool = false) {
        guard self.session == session else { return }
        let wasExpired = isSessionExpired
        isSessionExpired = true
        if (!wasExpired || prompts), !isReauthenticating {
            isSessionExpiredPromptPresented = true
        }
    }

    /// A request for `session` failed; when the token was what the server turned down, the
    /// session is marked expired.
    private func noteIfUnauthorized(_ error: Error, session: ServerSession) {
        guard case ServerError.unauthorized = error else { return }
        reportSessionExpired(session)
    }

    /// 「重新登录」: sign-in shows over the app for the same account. A sign-in that succeeds
    /// replaces the token and keeps the cached library.
    func beginReauthentication() {
        guard session != nil else { return }
        isSessionExpiredPromptPresented = false
        isReauthenticating = true
    }

    func cancelReauthentication() {
        isReauthenticating = false
    }

    private func persist(_ session: ServerSession) {
        sessionVault.save(session)
    }

    private func restoreSession() {
        guard let restored = sessionVault.restore() else {
            if defaults.string(forKey: legacyAccountKey) == nil {
                defaults.set("", forKey: legacyAccountKey)
            }
            return
        }
        if defaults.string(forKey: legacyAccountKey) == nil {
            defaults.set(restored.account.id, forKey: legacyAccountKey)
            accountPreferences(restored.account).adoptUnscopedValues([.favoriteSongIds, .recentSongIds])
        }
        if let folders = adoptAddressKeyedSettings(of: restored) {
            // Before the player or the library reads the folder; writes still queued go first.
            accountPersistenceQueue.sync {
                _ = AccountStorage.moveFolder(from: folders.from, to: folders.to)
            }
        }
        activateSession(restored)
        let generation = sessionGeneration
        isRestoringCachedContent = true
        if restored.serverId == nil, restored.kind == .emby {
            learnServerId(of: restored)
        }
        Task {
            await restoreAccountContent(for: restored, generation: generation)
            guard sessionGeneration == generation else { return }
            if !hasLoadedInitialContent {
                isRestoringCachedContent = true
                await loadInitialHomeContent(session: restored, generation: generation)
                guard sessionGeneration == generation else { return }
                isRestoringCachedContent = false
            }
            if libraryCacheSavedAt.map({ Calendar.current.isDateInToday($0) }) == true {
                async let favoriteRefresh: Void = refreshFavoritesFromServer(session: restored, generation: generation)
                async let mostPlayedRefresh: Void = refreshMostPlayedSongsFromServer(session: restored, generation: generation)
                _ = await (favoriteRefresh, mostPlayedRefresh)
            } else {
                await refreshLibrary()
            }
        }
    }

    private func restoreAccountContent(for session: ServerSession, generation: UUID) async {
        guard sessionGeneration == generation, !Task.isCancelled else { return }
        isRestoringCachedContent = true
        defer {
            if sessionGeneration == generation { isRestoringCachedContent = false }
        }
        let account = session.account
        let stored = accountPreferences(account)
        favorites.restore(Set(stored.strings(.favoriteSongIds)), library: songs)
        recentSongIds = stored.strings(.recentSongIds)
        let cached = await contentPersistence(for: account).load(
            migratingLegacyFilesFrom: ownsLegacyData(account) ? dataDirectory : nil
        )
        guard sessionGeneration == generation, !Task.isCancelled else { return }
        audiobookTracker.restore(cached.audiobookProgress)
        if let snapshot = cached.library, !snapshot.songs.isEmpty || cached.home == nil {
            guard await applySongs(snapshot.songs),
                  sessionGeneration == generation,
                  await applyAudiobookEpisodes(snapshot.audiobookEpisodes),
                  sessionGeneration == generation else { return }
            playlists = snapshot.playlists.isEmpty ? generatedPlaylists : snapshot.playlists
            // Snapshots from before 最常播放 was saved with the library fall back to the list
            // fetched at sign-in.
            mostPlayedSongs = snapshot.mostPlayedSongs ?? cached.home?.content.mostPlayedSongs ?? []
            hasLoadedInitialContent = true
            hasLoadedFullLibrary = true
            // What was just read is what's on disk.
            libraryItemsNeedSaving = false
            libraryCacheSavedAt = snapshot.savedAt
            updateLibraryStatus(fromCache: true)
        } else if let home = cached.home {
            // A library snapshot without songs was written before the first full load finished;
            // the home snapshot has 每日推荐 and 最近添加 for it.
            guard await applyInitialHomeContent(
                home.content, session: session, generation: generation, savesSnapshot: false
            ) else { return }
            if let partial = cached.library {
                if !partial.playlists.isEmpty { playlists = partial.playlists }
                if !partial.audiobookEpisodes.isEmpty {
                    guard await applyAudiobookEpisodes(partial.audiobookEpisodes),
                          sessionGeneration == generation else { return }
                }
            }
            libraryStatusState = .homeContentLoaded(fromCache: true)
        }
    }

    private func updateLibraryStatus(fromCache: Bool) {
        libraryStatusState = .libraryLoaded(songs: songs.count, audiobooks: audiobooks.count, fromCache: fromCache)
    }

    private func ownsLegacyData(_ account: AccountStorage) -> Bool {
        defaults.string(forKey: legacyAccountKey) == account.id
    }

    private func accountPreferences(_ account: AccountStorage) -> AccountPreferences {
        AccountPreferences(defaults: defaults, account: account)
    }

    func libraryCacheBytes(clear: Bool) async throws -> Int64 {
        guard let account = session?.account else { return 0 }
        return try await contentPersistence(for: account).cacheBytes(clear: clear)
    }

    private func contentPersistence(for account: AccountStorage) -> AccountContentPersistence {
        AccountContentPersistence(directory: account.directory(in: dataDirectory))
    }

    // MARK: Home content and library

    private func loadInitialHomeContent(session: ServerSession, generation: UUID) async {
        do {
            let content = try await client.fetchInitialHomeContent(session: session)
            guard sessionGeneration == generation, !Task.isCancelled else { return }
            guard await applyInitialHomeContent(content, session: session, generation: generation) else { return }
            if content.playlists != nil, content.audiobookEpisodes != nil, content.mostPlayedSongs != nil {
                homeContentFetchedAt = Date()
            }
        } catch is CancellationError {
        } catch {
            guard sessionGeneration == generation else { return }
            errorMessage = error.localizedDescription
            libraryStatusState = .failed(error.localizedDescription)
            noteIfUnauthorized(error, session: session)
        }
    }

    @discardableResult
    private func applyInitialHomeContent(
        _ content: InitialHomeContent,
        session: ServerSession,
        generation: UUID,
        savesSnapshot: Bool = true
    ) async -> Bool {
        if let episodes = content.audiobookEpisodes, !(await applyAudiobookEpisodes(episodes)) { return false }
        guard sessionGeneration == generation, !Task.isCancelled else { return false }
        if let loaded = content.playlists { playlists = loaded }
        if let loaded = content.recentlyAddedSongs { recentlyAddedSongs = loaded }
        if let loaded = content.mostPlayedSongs { mostPlayedSongs = loaded }

        let day = currentRecommendationDay()
        let dailySeed = firstNonEmptySongList(
            content.dailySeedSongs ?? [],
            recentlyAddedSongs,
            mostPlayedSongs
        )
        if !dailySeed.isEmpty || !hasLoadedInitialContent {
            dailyRecommendationDay = day
            dailyRecommendedSongs = DerivedLibraryData.dailyRecommendation(from: dailySeed, day: day, limit: 50)
        }
        hasLoadedInitialContent = true
        libraryStatusState = .homeContentLoaded(fromCache: false)

        if savesSnapshot {
            contentPersistence(for: session.account).saveHomeContent(content)
        }
        return true
    }

    private func firstNonEmptySongList(_ candidates: [AudioItem]...) -> [AudioItem] {
        candidates.first { !$0.isEmpty } ?? []
    }

    func refreshLibrary() async {
        guard let session, !isRestoringCachedContent else { return }
        if let running = libraryRefreshTask {
            await running.value
            return
        }
        let generation = sessionGeneration
        isRefreshingLibrary = true
        errorMessage = nil
        lastLibraryRefreshStart = now()
        let refresh = Task {
            await client.invalidateCachedLibraryViews()
            do {
                try checkSession(generation)
                try await fetchAndApplyFullLibrary(session: session, generation: generation)
            } catch is CancellationError {
            } catch {
                if sessionGeneration == generation {
                    errorMessage = error.localizedDescription
                    // Nothing was refreshed: coming back to the app tries again.
                    lastLibraryRefreshStart = nil
                    if !hasLoadedInitialContent { libraryStatusState = .failed(error.localizedDescription) }
                    noteIfUnauthorized(error, session: session)
                }
            }
            if sessionGeneration == generation {
                libraryRefreshTask = nil
                isRefreshingLibrary = false
            }
        }
        libraryRefreshTask = refresh
        await refresh.value
    }

    /// For the app coming back to the foreground: 每日推荐 moves on to a new day (worked out here,
    /// without the network), and a library last refreshed `libraryStaleInterval` or longer ago is
    /// refreshed.
    func refreshIfStale() {
        guard session != nil, hasLoadedInitialContent, !isConnecting, !isRestoringCachedContent else { return }
        if dailyRecommendationDay != currentRecommendationDay(), !isRefreshingDailyRecommendation {
            Task { await recomputeDailyRecommendation() }
        }
        let lastRefresh = [libraryCacheSavedAt, lastLibraryRefreshStart].compactMap { $0 }.max() ?? .distantPast
        guard libraryRefreshTask == nil, now().timeIntervalSince(lastRefresh) >= libraryStaleInterval else { return }
        Task { await refreshLibrary() }
    }

    private func fetchAndApplyFullLibrary(session: ServerSession, generation: UUID) async throws {
        // Right after the home content was fetched (sign-in, or a launch without cache), its
        // playlists, audiobooks, most-played list and favorites are current. Reuse them rather
        // than downloading all of it a second time.
        let reusesHomeContent = homeContentFetchedAt.map { Date().timeIntervalSince($0) < 120 } ?? false
        homeContentFetchedAt = nil

        let api = client
        let revision = playlistRevision
        async let songsRequest = api.fetchSongs(session: session)
        let cachedPlaylists = playlists.filter(\.isServerEditable)
        let cachedEpisodes = audiobookEpisodes
        let cachedMostPlayed = mostPlayedSongs
        async let playlistsRequest: [MusicPlaylist]? = reusesHomeContent ? cachedPlaylists
            : (try? await api.fetchPlaylistSummaries(session: session))
        async let audiobookRequest: [AudioItem]? = reusesHomeContent ? cachedEpisodes
            : (try? await api.fetchAudiobookEpisodes(session: session))
        async let mostPlayedRequest: [AudioItem]? = reusesHomeContent ? cachedMostPlayed
            : (try? await api.fetchMostPlayedSongs(session: session, limit: 50))

        let loadedSongs = try await songsRequest
        let (summaries, episodes, mostPlayed) = await (playlistsRequest, audiobookRequest, mostPlayedRequest)
        try checkSession(generation)
        let filteredSongs = deletedSongIds.isEmpty ? loadedSongs : loadedSongs.filter { !deletedSongIds.contains($0.id) }
        // Superseded by a newer library or a sign-out: apply nothing more, and leave the cache
        // date alone so the next launch still refreshes.
        guard await applySongs(filteredSongs) else { return }
        try checkSession(generation)
        hasLoadedFullLibrary = true
        if let episodes, !(await applyAudiobookEpisodes(episodes)) { return }
        try checkSession(generation)
        var appliedPlaylists = false
        if let summaries {
            appliedPlaylists = try await applyPlaylistSummaries(
                summaries, session: session, generation: generation, revision: revision
            )
        }
        if let mostPlayed { mostPlayedSongs = mostPlayed.filter { !deletedSongIds.contains($0.id) } }
        hasLoadedInitialContent = true
        if summaries == nil || episodes == nil {
            errorMessage = "部分资料库同步失败，已保留已有的歌单和有声书。"
            lastLibraryRefreshStart = nil
        } else if appliedPlaylists {
            // Not when a playlist edit kept the server's list out: the cache would then pass as
            // fresh for the rest of the day with a list that may be out of date.
            libraryCacheSavedAt = Date()
        }
        saveLibrarySnapshot()
        updateLibraryStatus(fromCache: false)
        await refreshFavoritesFromServer(session: session, generation: generation)
    }

    /// Applies the server's playlist list. Summaries come without songs: playlists whose track
    /// count is unchanged keep the songs already loaded, and the rest get a few cover songs,
    /// instead of every playlist's full track list being downloaded on each refresh.
    /// Returns false, leaving the playlists as they are, when the user edited a playlist after
    /// `revision` was taken; the edit is newer than this list.
    private func applyPlaylistSummaries(
        _ summaries: [MusicPlaylist],
        session: ServerSession,
        generation: UUID,
        revision: Int
    ) async throws -> Bool {
        guard playlistRevision == revision else { return false }
        let provisional = mergedPlaylists(summaries, covers: [:])
        playlists = provisional.isEmpty ? generatedPlaylists : provisional
        let idsNeedingCovers = orderedPlaylists
            .filter { $0.isServerEditable && $0.songs.isEmpty && $0.displaySongCount > 0 }
            .map(\.id)
        // The home shelf shows twelve playlists. Publish those covers before waiting for
        // the rest, and keep any full track lists loaded while the requests were in flight.
        let shelfIDs = Set(orderedPlaylists.prefix(12).map(\.id))
        let groups = [
            idsNeedingCovers.filter { shelfIDs.contains($0) },
            idsNeedingCovers.filter { !shelfIDs.contains($0) }
        ]
        var covers: [String: [AudioItem]] = [:]
        for ids in groups where !ids.isEmpty {
            let loaded = await client.fetchPlaylistCoverSongs(playlistIds: ids, session: session, limit: 4)
            try checkSession(generation)
            guard playlistRevision == revision else { return false }
            covers.merge(loaded) { _, latest in latest }
            playlists = mergedPlaylists(summaries, covers: covers)
        }
        return true
    }

    private func mergedPlaylists(
        _ summaries: [MusicPlaylist],
        covers: [String: [AudioItem]]
    ) -> [MusicPlaylist] {
        let existingById = Dictionary(playlists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return summaries.map { summary -> MusicPlaylist in
            // These tracks are provisional. Opening the playlist fetches the latest entries. Until
            // then an unopened playlist holds only its covers, kept while its song count stands.
            let songs: [AudioItem]
            if let existing = existingById[summary.id],
               !existing.songs.isEmpty,
               let count = summary.songCount,
               existing.songs.count == count || existing.songCount == count {
                songs = existing.songs
            } else if let coverSongs = covers[summary.id], !coverSongs.isEmpty {
                songs = coverSongs
            } else {
                return summary
            }
            return MusicPlaylist(
                id: summary.id,
                name: summary.name,
                description: summary.description,
                songs: songs,
                songCount: summary.songCount
            )
        }
    }

    private func refreshMostPlayedSongsFromServer(session: ServerSession, generation: UUID) async {
        do {
            let fresh = try await client.fetchMostPlayedSongs(session: session, limit: 50)
            try checkSession(generation)
            let mostPlayed = fresh.filter { !deletedSongIds.contains($0.id) }
            // Play counts change on every play; the list only needs replacing (and saving, so
            // the next launch shows it) when its songs or their order did.
            guard !mostPlayed.hasSameMetadata(as: mostPlayedSongs) else { return }
            mostPlayedSongs = mostPlayed
            saveLibrarySnapshot()
        } catch is CancellationError {
        } catch {
            print("[AppStore] Failed to refresh most played songs: \(error.localizedDescription)")
            if sessionGeneration == generation { noteIfUnauthorized(error, session: session) }
        }
    }

    /// Replaces the song library. Grouping, pinyin indexing and sorting run off the main thread;
    /// the songs and everything derived from them are then published together.
    /// Returns false when a newer library (or a sign-out) superseded this one while it was being
    /// processed; callers must then stop applying the rest of their now-stale content.
    @discardableResult
    private func applySongs(_ newSongs: [AudioItem]) async -> Bool {
        guard !newSongs.isEmpty else {
            clearSongs()
            return true
        }

        derivedDataGeneration += 1
        let generation = derivedDataGeneration
        let day = currentRecommendationDay()
        let previousSongs = songs
        let requiresDailyRecommendation = dailyRecommendationDay != day
        libraryDerivationTask?.cancel()
        let derivation = Task.detached(priority: .userInitiated) {
            LibraryUpdate.make(from: previousSongs, to: newSongs, day: day)
        }
        libraryDerivationTask = derivation
        let update = await awaitCancellably(derivation)
        guard generation == derivedDataGeneration, !Task.isCancelled, let update else { return false }
        libraryDerivationTask = nil

        switch update {
        case .changed(let derived):
            songs = newSongs
            songsById = derived.songsById
            albums = derived.albums
            artists = derived.artists
            artistSections = derived.artistSections
            dailyRecommendationDay = day
            dailyRecommendedSongs = derived.dailyRecommendedSongs
            recentlyAddedSongs = derived.recentlyAddedSongs
            generatedPlaylists = derived.generatedPlaylists
            if !playlists.contains(where: \.isServerEditable) {
                playlists = derived.generatedPlaylists
            }
            libraryVersion += 1
            libraryItemsNeedSaving = true
            refreshRecentSongs()
            favorites.rebuildSongs(library: songs)
            netease.updateLibrary(songs, version: libraryVersion, deletedSongIds: deletedSongIds)
            return true
        case .playDataOnly(let songsById):
            // Only play counts and dates differ, which nothing derived depends on: take the
            // fresh items and keep albums, artists, indexes, recommendations and the NetEase
            // matcher (`libraryVersion` stays).
            songs = newSongs
            self.songsById = songsById
            libraryItemsNeedSaving = true
            refreshRecentSongs()
            favorites.rebuildSongs(library: songs)
        case .unchanged:
            break
        }

        guard requiresDailyRecommendation else { return true }
        let recommendation = await dailyRecommendation(from: newSongs, day: day)
        guard generation == derivedDataGeneration, !Task.isCancelled else { return false }
        dailyRecommendationDay = day
        dailyRecommendedSongs = recommendation
        return true
    }

    private func clearSongs() {
        derivedDataGeneration += 1
        libraryDerivationTask?.cancel()
        libraryDerivationTask = nil
        dailyRecommendationTask?.cancel()
        dailyRecommendationTask = nil
        if !songs.isEmpty { libraryItemsNeedSaving = true }
        songs = []
        songsById = [:]
        albums = []
        artists = []
        artistSections = []
        generatedPlaylists = []
        recentSongs = []
        recentlyPlayedSongs = []
        dailyRecommendedSongs = []
        recentlyAddedSongs = []
        dailyRecommendationDay = nil
        favorites.rebuildSongs(library: [])
        libraryVersion += 1
        netease.updateLibrary([], version: libraryVersion, deletedSongIds: deletedSongIds)
    }

    /// Replaces the audiobook episodes; grouping into books and pinyin indexing run off the
    /// main thread. Returns false when superseded by a newer call while processing.
    @discardableResult
    private func applyAudiobookEpisodes(_ episodes: [AudioItem]) async -> Bool {
        guard !episodes.isEmpty else {
            clearAudiobooks()
            return true
        }

        audiobookDataGeneration += 1
        let generation = audiobookDataGeneration
        let previousEpisodes = audiobookEpisodes
        audiobookDerivationTask?.cancel()
        let derivation = Task.detached(priority: .userInitiated) { () -> AudiobookUpdate? in
            if previousEpisodes == episodes { return .unchanged }
            return DerivedAudiobookData.make(episodes: episodes).map { AudiobookUpdate.changed($0) }
        }
        audiobookDerivationTask = derivation
        let update = await awaitCancellably(derivation)
        guard generation == audiobookDataGeneration, !Task.isCancelled, let update else { return false }
        audiobookDerivationTask = nil
        guard case .changed(let derived) = update else { return true }

        audiobookEpisodes = episodes
        audiobooks = derived.audiobooks
        audiobookSections = derived.sections
        audiobookEpisodeBookIds = derived.episodeBookIds
        libraryItemsNeedSaving = true
        audiobookTracker.mergeServerProgress(
            from: episodes,
            updatesExisting: false,
            currentEpisodeId: player?.currentSong?.id
        )
        return true
    }

    private func clearAudiobooks() {
        audiobookDataGeneration += 1
        audiobookDerivationTask?.cancel()
        audiobookDerivationTask = nil
        if !audiobookEpisodes.isEmpty { libraryItemsNeedSaving = true }
        audiobookEpisodes = []
        audiobooks = []
        audiobookSections = []
        audiobookEpisodeBookIds = [:]
    }

    /// Queues a write of the library cache: the items file only when the songs or audiobook
    /// episodes changed since it was last written, the small metadata file every time. Nothing
    /// is written before a full library load: a snapshot without the songs would hide the home
    /// snapshot at the next launch.
    private func saveLibrarySnapshot() {
        guard let account = session?.account, hasLoadedFullLibrary else { return }
        let snapshot = LibrarySnapshot(
            savedAt: libraryCacheSavedAt ?? Date(timeIntervalSince1970: 0),
            songs: songs,
            playlists: playlists,
            audiobookEpisodes: audiobookEpisodes,
            mostPlayedSongs: mostPlayedSongs
        )
        contentPersistence(for: account).saveLibrary(snapshot, includingItems: libraryItemsNeedSaving)
        libraryItemsNeedSaving = false
    }

    // MARK: Playlists

    func loadPlaylistSongsIfNeeded(playlistId: String) async throws -> [AudioItem] {
        guard let session,
              let index = playlists.firstIndex(where: { $0.id == playlistId }) else {
            return []
        }

        let playlist = playlists[index]
        guard playlist.isServerEditable else {
            return playlist.songs
        }

        let generation = sessionGeneration
        let revision = playlistRevision
        let loaded: [AudioItem]
        do {
            loaded = try await client.fetchPlaylistSongs(playlistId: playlistId, session: session)
        } catch {
            try checkSession(generation)
            noteIfUnauthorized(error, session: session)
            if playlist.hasCompleteSongList { return playlist.songs }
            throw error
        }
        try checkSession(generation)
        guard let currentIndex = playlists.firstIndex(where: { $0.id == playlistId }) else { return [] }
        let current = playlists[currentIndex]
        // An edit made while this was loading is newer than what was fetched.
        guard playlistRevision == revision else { return current.songs }
        // Reading leaves `playlistRevision` alone; it marks user edits. Bumping it here made a
        // library refresh running at the same time drop the server's playlist list.
        let entriesChanged = current.songs.map(\.id) != loaded.map(\.id) || current.songCount != loaded.count
        // Play counts change whenever anything is played; they alone aren't worth an update.
        guard entriesChanged || !current.songs.hasSameMetadata(as: loaded) else { return loaded }
        let updatedPlaylist = MusicPlaylist(
            id: current.id,
            name: current.name,
            description: "\(loaded.count) 首歌曲",
            songs: loaded,
            songCount: loaded.count
        )
        playlists[currentIndex] = updatedPlaylist
        // The snapshot stores playlist songs by ID, so only a change of entries needs a write.
        if entriesChanged { saveLibrarySnapshot() }
        return loaded
    }

    func fetchRealtimeMusicFolders() async throws -> [MusicFolder] {
        guard let session else { return [] }
        return try await client.fetchMusicFolders(session: session)
    }

    /// `refreshes` looks for songs that came to the folder since the library was last loaded.
    func fetchRealtimeFolderSongs(folderId: String, refreshes: Bool = false) async throws -> [AudioItem] {
        guard let session else { return [] }
        if refreshes { await client.invalidateCachedLibraryViews() }
        return try await client.fetchFolderSongs(folderId: folderId, session: session)
    }

    func fetchRealtimePlaylistSummaries() async throws -> [MusicPlaylist] {
        guard let session else { return [] }
        return try await client.fetchPlaylistSummaries(session: session)
    }

    func createRealtimePlaylist(name: String, songs: [AudioItem]) async throws -> MusicPlaylist {
        guard let session else { throw ServerError.invalidResponse }
        let generation = sessionGeneration
        let storageKey = accountPreferences(session.account).name(.unfinishedPlaylistWrites)
        // Identify the same ordered selection even if the sheet or app was closed between attempts.
        let selection = try JSONEncoder().encode([name] + songs.map(\.id))
        let key = Data(SHA256.hash(data: selection)).base64EncodedString()
        let operation = storageKey + key
        guard activePlaylistCreates.insert(operation).inserted else { throw ServerError.playlistBusy }
        defer { activePlaylistCreates.remove(operation) }
        func pendingWrites() -> [String: String] {
            defaults.dictionary(forKey: storageKey) as? [String: String] ?? [:]
        }
        let playlist: MusicPlaylist
        do {
            playlist = try await client.createPlaylist(
                name: name, songs: songs, resumingId: pendingWrites()[key], session: session
            )
        } catch ServerError.incompletePlaylist(let id, let reason) {
            guard sessionGeneration == generation else { throw CancellationError() }
            var pending = pendingWrites()
            pending[key] = id
            defaults.set(pending, forKey: storageKey)
            throw ServerError.incompletePlaylist(id: id, reason: reason)
        }
        try checkSession(generation)
        var pending = pendingWrites()
        pending.removeValue(forKey: key)
        defaults.set(pending, forKey: storageKey)
        playlistRevision += 1
        playlists.removeAll { !$0.isServerEditable || $0.id == playlist.id }
        playlists.append(playlist)
        saveLibrarySnapshot()
        return playlist
    }

    func replaceRealtimePlaylist(playlistId: String, songs: [AudioItem]) async throws {
        guard let session else { throw ServerError.invalidResponse }
        let generation = sessionGeneration
        do {
            try await client.replacePlaylistSongs(playlistId: playlistId, songs: songs, session: session)
        } catch let error as ServerError {
            try checkSession(generation)
            if case .playlistReplacementFailed(_, false) = error {
                _ = try? await loadPlaylistSongsIfNeeded(playlistId: playlistId)
            }
            throw error
        }
        try checkSession(generation)
        playlistRevision += 1
        if let index = playlists.firstIndex(where: { $0.id == playlistId }) {
            playlists[index] = MusicPlaylist(
                id: playlistId, name: playlists[index].name, description: "\(songs.count) 首歌曲",
                songs: songs, songCount: songs.count
            )
            saveLibrarySnapshot()
        }
    }

    /// Adds a song to a playlist, leaving the rest of it alone. False when the playlist has it already.
    func addToPlaylist(_ song: AudioItem, playlistId: String) async throws -> Bool {
        guard let session else { throw ServerError.invalidResponse }
        let generation = sessionGeneration
        do {
            // What the server has now: another device may have changed it since it was last loaded.
            let before = try await client.fetchPlaylistSongs(playlistId: playlistId, session: session)
            try checkSession(generation)
            guard !before.contains(where: { $0.id == song.id }) else { return false }
            try await client.addPlaylistSongs(playlistId: playlistId, songs: [song], session: session)
            try checkSession(generation)
            // The server may answer 2xx without adding it. Not being able to look isn't a failure to add.
            let after = try? await client.fetchPlaylistSongs(playlistId: playlistId, session: session)
            try checkSession(generation)
            guard after?.contains(where: { $0.id == song.id }) != false else {
                throw ServerError.rejected("服务器没有把这首歌加进歌单，请检查当前用户能否修改它。")
            }
            let songs = after ?? before + [song]
            playlistRevision += 1
            if let index = playlists.firstIndex(where: { $0.id == playlistId }) {
                playlists[index] = MusicPlaylist(
                    id: playlistId, name: playlists[index].name, description: "\(songs.count) 首歌曲",
                    songs: songs, songCount: songs.count
                )
                saveLibrarySnapshot()
            }
            return true
        } catch {
            if sessionGeneration == generation { noteIfUnauthorized(error, session: session) }
            throw error
        }
    }

    func deletePlaylist(playlistId: String) async throws {
        guard let session else { throw ServerError.invalidResponse }
        let generation = sessionGeneration
        try await client.deletePlaylist(playlistId: playlistId, session: session)
        try checkSession(generation)
        playlistRevision += 1
        playlists.removeAll { $0.id == playlistId }
        if playlists.isEmpty { playlists = generatedPlaylists }
        if playlistOrder.contains(playlistId) {
            savePlaylistOrder(playlistOrder.filter { $0 != playlistId })
        }
        saveLibrarySnapshot()
    }

    func renamePlaylist(playlistId: String, name: String) async throws {
        guard let session else { throw ServerError.invalidResponse }
        let generation = sessionGeneration
        try await client.renamePlaylist(playlistId: playlistId, name: name, session: session)
        try checkSession(generation)
        playlistRevision += 1
        if let index = playlists.firstIndex(where: { $0.id == playlistId }) {
            let playlist = playlists[index]
            playlists[index] = MusicPlaylist(
                id: playlist.id, name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                description: playlist.description, songs: playlist.songs, songCount: playlist.songCount
            )
            saveLibrarySnapshot()
        }
    }

    /// The playlists in the order arranged on 我的歌单; playlists added since come after them, in
    /// the server's order.
    var orderedPlaylists: [MusicPlaylist] {
        guard !playlistOrder.isEmpty else { return playlists }
        let rank = Dictionary(playlistOrder.enumerated().map { ($0.element, $0.offset) }) { first, _ in first }
        return playlists.enumerated()
            .sorted { lhs, rhs in
                switch (rank[lhs.element.id], rank[rhs.element.id]) {
                case let (left?, right?):
                    return left < right
                case (.some, nil):
                    return true
                case (nil, .some):
                    return false
                case (nil, nil):
                    return lhs.offset < rhs.offset
                }
            }
            .map(\.element)
    }

    /// Drag to reorder on 我的歌单. Offsets are positions in `orderedPlaylists`.
    func movePlaylists(fromOffsets source: IndexSet, toOffset destination: Int) {
        let ids = orderedPlaylists.map(\.id)
        let moving = source.sorted().filter { ids.indices.contains($0) }.map { ids[$0] }
        guard !moving.isEmpty else { return }
        var remaining = ids.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let insertionIndex = min(max(destination - source.filter { $0 < destination }.count, 0), remaining.count)
        remaining.insert(contentsOf: moving, at: insertionIndex)
        savePlaylistOrder(remaining)
    }

    private func savePlaylistOrder(_ order: [String]) {
        playlistOrder = order
        guard let account = session?.account else { return }
        accountPreferences(account).set(order, for: .playlistOrder)
    }

    // MARK: Songs

    /// Deletes the song on the server — its audio file is removed from disk — and then
    /// drops it from everything held locally. Irreversible.
    func deleteSong(_ song: AudioItem) async throws {
        guard let session else { throw ServerError.invalidResponse }
        let generation = sessionGeneration
        try await client.deleteSong(itemId: song.id, session: session)
        try checkSession(generation)

        let id = song.id
        deletedSongIds.insert(id)
        playlistRevision += 1
        player?.removeDeletedSong(song)

        playlists = playlists.map { playlist in
            let remaining = playlist.songs.filter { $0.id != id }
            // A song can be in a playlist more than once; every entry of it is gone.
            let removed = playlist.songs.count - remaining.count
            guard removed > 0 else { return playlist }
            let count = playlist.songCount.map { max($0 - removed, 0) }
            return MusicPlaylist(
                id: playlist.id,
                name: playlist.name,
                description: "\(count ?? remaining.count) 首歌曲",
                songs: remaining,
                songCount: count
            )
        }
        searchResults.removeAll { $0.id == id }
        mostPlayedSongs.removeAll { $0.id == id }
        favorites.remove(id, library: songs)
        if recentSongIds.contains(id) {
            recentSongIds.removeAll { $0 == id }
            accountPreferences(session.account).set(recentSongIds, for: .recentSongIds)
        }

        if songs.contains(where: { $0.id == id }) {
            // Rebuilds albums, artists, recommendations and recents without the song.
            guard await applySongs(songs.filter { $0.id != id }) else { return }
        } else {
            dailyRecommendedSongs.removeAll { $0.id == id }
            recentlyAddedSongs.removeAll { $0.id == id }
            refreshRecentSongs()
        }
        if sessionGeneration == generation { saveLibrarySnapshot() }
    }

    func imageURL(for song: AudioItem, size: Int = 600) -> AuthenticatedURL? {
        guard let session else { return nil }
        return client.imageURL(for: song, session: session, size: size)
    }

    /// Puts a song that started playing at the top of 最近播放; the player calls this for every
    /// song that starts. Audiobook episodes and NetEase songs aren't recorded: 最近播放 lists
    /// library songs, and episodes would crowd them out of its places.
    func registerPlayback(song: AudioItem) {
        guard song.netease == nil, !isAudiobookEpisode(song), let account = session?.account else { return }
        var ids = recentSongIds.filter { $0 != song.id && audiobookEpisodeBookIds[$0] == nil }
        ids.insert(song.id, at: 0)
        recentSongIds = Array(ids.prefix(recentSongLimit))
        accountPreferences(account).set(recentSongIds, for: .recentSongIds)
        refreshRecentSongs()
    }

    /// The book `item` is an episode of, if it is one.
    func audiobookID(for item: AudioItem) -> Audiobook.ID? {
        audiobookEpisodeBookIds[item.id]
    }

    private func isAudiobookEpisode(_ item: AudioItem) -> Bool {
        item.isAudiobookAudio || audiobookEpisodeBookIds[item.id] != nil
    }

    private func refreshRecentSongs() {
        guard !songs.isEmpty else {
            recentSongs = []
            recentlyPlayedSongs = []
            return
        }

        let ordered = recentSongIds.compactMap { songsById[$0] }
        recentlyPlayedSongs = ordered
        recentSongs = ordered.isEmpty ? Array(songs.prefix(20)) : ordered
    }

    // MARK: Favorites

    func isFavorite(_ song: AudioItem) -> Bool {
        if song.netease != nil {
            return netease.isLiked(song)
        }
        return favorites.ids.contains(song.id)
    }

    func toggleFavorite(_ song: AudioItem) {
        // A NetEase song's like goes to its "我喜欢的音乐" on NetEase.
        if song.netease != nil {
            favoriteErrorMessage = nil
            Task {
                if let message = await netease.toggleLike(song) {
                    favoriteErrorMessage = "收藏同步失败：\(message)"
                }
            }
            return
        }
        guard let session, !favorites.isPending(song.id) else { return }

        let generation = sessionGeneration
        favoriteErrorMessage = nil
        let change = favorites.begin(toggling: song, library: songs)

        Task {
            do {
                try checkSession(generation)
                try await client.setFavorite(itemId: song.id, isFavorite: change.isFavorite, session: session)
                guard sessionGeneration == generation else { return }
                favorites.finish(change)
            } catch is CancellationError {
                guard sessionGeneration == generation else { return }
                favorites.rollback(change, library: songs)
            } catch {
                guard sessionGeneration == generation else { return }
                favorites.rollback(change, library: songs)
                favoriteErrorMessage = "收藏同步失败：\(error.localizedDescription)"
                noteIfUnauthorized(error, session: session)
            }
        }
    }

    private func refreshFavoritesFromServer(session: ServerSession, generation: UUID) async {
        let revision = favorites.revision
        do {
            let fetched = try await client.fetchFavoriteSongs(session: session)
            try checkSession(generation)
            guard favorites.revision == revision else { return }
            // The fetch covers the music library: its songs are the IDs it can speak for.
            let library = songsById
            favorites.applyServerFavorites(fetched, library: songs, deletedIds: deletedSongIds) { id in
                library[id] != nil
            }
        } catch is CancellationError {
        } catch {
            print("[AppStore] Failed to refresh favorite songs: \(error.localizedDescription)")
            if sessionGeneration == generation { noteIfUnauthorized(error, session: session) }
        }
    }

    private func persistFavoriteSongIds(_ ids: Set<String>) {
        guard let account = session?.account else { return }
        accountPreferences(account).set(Array(ids).sorted(), for: .favoriteSongIds)
    }

    // MARK: Search

    func search(_ term: String) async {
        searchErrorMessage = nil
        guard let session else {
            searchResults = []
            return
        }
        let normalized = term.trimmingCharacters(in: .whitespacesAndNewlines)
        searchFilterTask?.cancel()
        searchFilterTask = nil
        guard !normalized.isEmpty else {
            activeSearchToken = nil
            isSearching = false
            searchResults = []
            return
        }

        let token = UUID()
        activeSearchToken = token
        isSearching = true
        // Results for the previous term would otherwise sit under the new one until it returns.
        searchResults = []
        defer {
            // Every exit ends this search's spinner, unless a newer search has taken over.
            if activeSearchToken == token {
                isSearching = false
                activeSearchToken = nil
            }
        }

        do {
            let serverMatches = try await client.searchSongs(
                session: session,
                searchTerm: normalized,
                limit: searchResultLimit
            )
            guard activeSearchToken == token, !Task.isCancelled else { return }

            // Emby's SearchTerm only matches song titles; album and artist matches come from
            // the library already in memory instead of extra server round trips.
            let library = songs
            let limit = searchResultLimit
            let filter = Task.detached(priority: .userInitiated) {
                var seen = Set(serverMatches.map(\.id))
                var merged = serverMatches
                for song in library {
                    // A newer search or the session ending cancels this one.
                    if merged.count >= limit || Task.isCancelled { break }
                    guard !song.isAudiobookAudio,
                          song.matchesSearch(normalized),
                          seen.insert(song.id).inserted else { continue }
                    merged.append(song)
                }
                return merged
            }
            searchFilterTask = filter
            let results = await awaitCancellably(filter)
            if searchFilterTask == filter { searchFilterTask = nil }
            guard activeSearchToken == token, !Task.isCancelled else { return }
            searchResults = results
        } catch {
            // A cancelled search was superseded or abandoned; that's not a failure to show.
            guard activeSearchToken == token, !Self.isCancellation(error) else { return }
            searchErrorMessage = error.localizedDescription
            noteIfUnauthorized(error, session: session)
        }
    }

    /// URLSession reports a cancelled request as `URLError(.cancelled)`, not `CancellationError`.
    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    /// Puts a submitted search at the top of 最近搜索. A term searched again moves up instead of
    /// being listed twice; a different case or surrounding spaces don't make it a new term.
    func addRecentSearch(_ term: String) {
        let normalized = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        let others = recentSearches.filter { $0.caseInsensitiveCompare(normalized) != .orderedSame }
        saveRecentSearches(Array(([normalized] + others).prefix(recentSearchLimit)))
    }

    func removeRecentSearch(_ term: String) {
        saveRecentSearches(recentSearches.filter { $0 != term })
    }

    func clearRecentSearches() {
        saveRecentSearches([])
    }

    private func saveRecentSearches(_ terms: [String]) {
        guard terms != recentSearches else { return }
        recentSearches = terms
        guard let account = session?.account else { return }
        accountPreferences(account).set(terms, for: .recentSearches)
    }

    private func storedRecentSearches(for account: AccountStorage) -> [String] {
        Array(accountPreferences(account).strings(.recentSearches).prefix(recentSearchLimit))
    }

    // MARK: Audiobooks

    func currentEpisodeIndex(for audiobook: Audiobook) -> Int? {
        if let currentSong = player?.currentSong,
           let index = audiobook.episodes.firstIndex(where: { $0.id == currentSong.id }) {
            return index
        }

        return audiobookTracker.recordedEpisodeIndex(for: audiobook)
    }

    func audiobookListSubtitle(for audiobook: Audiobook) -> String {
        if let index = currentEpisodeIndex(for: audiobook) {
            return "听到第 \(index + 1)/\(audiobook.episodeCount) 集"
        }
        return "\(audiobook.episodeCount) 集"
    }

    func audiobookProgressText(for episode: AudioItem) -> String? {
        audiobookTracker.progressText(for: episode)
    }

    func refreshAudiobookProgress(for audiobook: Audiobook) async {
        guard let session else { return }
        let generation = sessionGeneration
        let episodeIds = audiobook.episodes.map(\.id)
        guard !episodeIds.isEmpty else { return }

        do {
            let refreshedEpisodes = try await client.fetchItems(itemIds: episodeIds, session: session, includesMediaSources: false)
            try checkSession(generation)
            audiobookTracker.mergeServerProgress(
                from: refreshedEpisodes,
                updatesExisting: true,
                currentEpisodeId: player?.currentSong?.id
            )
        } catch is CancellationError {
        } catch {
            print("[AppStore] Failed to refresh audiobook progress: \(error.localizedDescription)")
        }
    }

    private func recordAudiobookPlayback(
        item: AudioItem,
        position: TimeInterval,
        duration: TimeInterval,
        isFinished: Bool,
        isCheckpoint: Bool
    ) {
        guard audiobookEpisodeBookIds[item.id] != nil else { return }
        audiobookTracker.record(
            episode: item,
            position: position,
            duration: duration,
            isFinished: isFinished,
            isCheckpoint: isCheckpoint
        )
    }

    /// Writes the in-flight audiobook position, e.g. when the app moves to the background.
    func flushAudiobookProgress() {
        audiobookTracker.flush()
    }

    private func saveAudiobookProgress(_ progress: [String: AudiobookPlaybackProgress]) {
        guard let account = session?.account else { return }
        contentPersistence(for: account).saveAudiobookProgress(progress)
    }

    // MARK: Settings

    private func restoreLocalState() {
        if let rawValue = defaults.string(forKey: cellularOnlineQualityKey),
           let quality = OnlinePlaybackQuality(rawValue: rawValue) {
            cellularOnlineQuality = quality
        }
        if let rawValue = defaults.string(forKey: localNetworkOnlineQualityKey),
           let quality = OnlinePlaybackQuality(rawValue: rawValue) {
            localNetworkOnlineQuality = quality
        }
        if let rawValue = defaults.string(forKey: wifiOnlineQualityKey),
           let quality = OnlinePlaybackQuality(rawValue: rawValue) {
            wifiOnlineQuality = quality
        }
        if let rawValue = defaults.string(forKey: startPageKey),
           let page = StartPage(rawValue: rawValue) {
            startPage = page
        } else if defaults.bool(forKey: startsOnBrowseKey) {
            startPage = .browse
            defaults.set(StartPage.browse.rawValue, forKey: startPageKey)
        }
        defaults.removeObject(forKey: startsOnBrowseKey)
        keepsScreenAwakeOnPlayerPage = defaults.bool(forKey: keepsScreenAwakeKey)
        // The 120Hz toggle was removed: the Info.plist key already enables ProMotion everywhere.
        defaults.removeObject(forKey: highRefreshRateKey)
        // Song caching was removed (it downloaded each song twice), and with it this setting.
        defaults.removeObject(forKey: audioCacheLimitKey)
    }

    // MARK: Daily recommendation

    /// 刷新 on 每日推荐: another 50 songs from the library.
    func refreshDailyRecommendation() async {
        guard !songs.isEmpty, !isRefreshingDailyRecommendation else { return }
        isRefreshingDailyRecommendation = true
        defer { isRefreshingDailyRecommendation = false }
        Self.recordDailyRecommendationRefresh(on: calendarDay(), defaults: defaults)
        await recomputeDailyRecommendation()
    }

    /// Works out 每日推荐 for the current seed: from the library, or before it has loaded, from
    /// the home page's lists.
    private func recomputeDailyRecommendation() async {
        let seed = currentRecommendationDay()
        let source = songs.isEmpty ? firstNonEmptySongList(recentlyAddedSongs, mostPlayedSongs) : songs
        guard !source.isEmpty else { return }
        let generation = derivedDataGeneration
        let recommendation = await dailyRecommendation(from: source, day: seed)
        // A library update meanwhile derives its own list; a 刷新 meanwhile moved the seed on.
        guard generation == derivedDataGeneration, !Task.isCancelled,
              seed == currentRecommendationDay() else { return }
        dailyRecommendationDay = seed
        dailyRecommendedSongs = recommendation
    }

    /// 每日推荐 worked out off the main actor. A newer request cancels the one in flight.
    private func dailyRecommendation(from source: [AudioItem], day: Int) async -> [AudioItem] {
        dailyRecommendationTask?.cancel()
        let task = Task.detached(priority: .userInitiated) {
            DerivedLibraryData.dailyRecommendation(from: source, day: day, limit: 50)
        }
        dailyRecommendationTask = task
        let recommendation = await awaitCancellably(task)
        if dailyRecommendationTask == task { dailyRecommendationTask = nil }
        return recommendation
    }

    /// The seed of 每日推荐 today (see `dailyRecommendationSeed(day:defaults:)`).
    private func currentRecommendationDay() -> Int {
        Self.dailyRecommendationSeed(day: calendarDay(), defaults: defaults)
    }

    private func calendarDay() -> Int {
        Calendar.current.ordinality(of: .day, in: .era, for: now()) ?? 0
    }

    private static let dailyRecommendationRefreshKey = "DailyRecommendationRefresh"

    /// The seed of 每日推荐 on `day`: the day itself, moved on by each 刷新 made that day, so a
    /// refreshed list stays for the rest of the day, across launches, and a new day starts afresh.
    static func dailyRecommendationSeed(day: Int, defaults: UserDefaults) -> Int {
        let refreshes = dailyRecommendationRefreshCount(on: day, defaults: defaults)
        // Unrefreshed days keep the plain day, so a day's first list doesn't depend on 刷新.
        return refreshes == 0 ? day : day &* 1_000 &+ refreshes
    }

    /// Counts a 刷新 of 每日推荐 on `day`. Saved as `[day, count]`; another day starts at zero.
    static func recordDailyRecommendationRefresh(on day: Int, defaults: UserDefaults) {
        defaults.set(
            [day, dailyRecommendationRefreshCount(on: day, defaults: defaults) + 1],
            forKey: dailyRecommendationRefreshKey
        )
    }

    private static func dailyRecommendationRefreshCount(on day: Int, defaults: UserDefaults) -> Int {
        let stored = defaults.array(forKey: dailyRecommendationRefreshKey) as? [Int] ?? []
        guard stored.count == 2, stored[0] == day else { return 0 }
        return stored[1]
    }
}

/// Waits for `task`, cancelling it should the waiting task be cancelled.
func awaitCancellably<Value: Sendable>(_ task: Task<Value, Never>) async -> Value {
    await withTaskCancellationHandler {
        await task.value
    } onCancel: {
        task.cancel()
    }
}

/// How new audiobook episodes differ from the current ones. Worked out off the main thread.
private enum AudiobookUpdate: Sendable {
    case unchanged
    case changed(DerivedAudiobookData)
}

/// Audiobooks grouped from their episodes. Pure and nonisolated so it can be built off the main thread.
private struct DerivedAudiobookData: Sendable {
    let audiobooks: [Audiobook]
    let sections: [IndexedSection<Audiobook>]
    let episodeBookIds: [String: String]

    /// Nil when its task is cancelled part way: newer episodes or a sign-out replaced it.
    static func make(episodes: [AudioItem]) -> DerivedAudiobookData? {
        let audiobooks = episodes.audiobooks
        guard !Task.isCancelled else { return nil }
        let sections = PinyinIndexer.sections(for: audiobooks, title: \.title)
        guard !Task.isCancelled else { return nil }
        var episodeBookIds: [String: String] = [:]
        for audiobook in audiobooks {
            for episode in audiobook.episodes {
                episodeBookIds[episode.id] = audiobook.id
            }
        }
        return DerivedAudiobookData(audiobooks: audiobooks, sections: sections, episodeBookIds: episodeBookIds)
    }
}

/// How a new song list differs from the current one. Worked out off the main thread.
enum LibraryUpdate: Sendable {
    case unchanged
    /// The same songs and metadata; only `userData` (play counts, last played) differs.
    case playDataOnly(songsById: [String: AudioItem])
    case changed(DerivedLibraryData)

    /// Nil when its task is cancelled part way: a newer library or a sign-out replaced it.
    static func make(from previous: [AudioItem], to new: [AudioItem], day: Int) -> LibraryUpdate? {
        // Compared without `userData` first: it changes whenever anything is played, and
        // nothing derived from the library depends on it.
        guard previous.hasSameMetadata(as: new) else {
            return DerivedLibraryData.make(songs: new, day: day).map { LibraryUpdate.changed($0) }
        }
        if zip(previous, new).allSatisfy({ $0.userData == $1.userData }) {
            return .unchanged
        }
        return .playDataOnly(songsById: DerivedLibraryData.songsById(for: new))
    }
}

/// Everything computed from the song library. Pure and nonisolated so it can be built off the main thread.
struct DerivedLibraryData: Sendable {
    let songsById: [String: AudioItem]
    let albums: [MusicAlbum]
    let artists: [MusicArtist]
    let artistSections: [IndexedSection<MusicArtist>]
    let dailyRecommendedSongs: [AudioItem]
    let recentlyAddedSongs: [AudioItem]
    let generatedPlaylists: [MusicPlaylist]

    /// Nil when its task is cancelled part way; checked between the steps, and while indexing.
    static func make(songs: [AudioItem], day: Int) -> DerivedLibraryData? {
        let songsById = Self.songsById(for: songs)
        guard !Task.isCancelled else { return nil }
        let albums = songs.musicAlbums
        guard !Task.isCancelled else { return nil }
        let artists = songs.musicArtists
        guard !Task.isCancelled else { return nil }
        let artistSections = PinyinIndexer.sections(for: artists, title: \.name)
        guard !Task.isCancelled else { return nil }
        let dailyRecommendedSongs = Self.dailyRecommendation(from: songs, day: day, limit: 50)
        let recentlyAddedSongs = Self.recentlyAdded(from: songs, limit: 50)
        let generatedPlaylists = songs.generatedPlaylists
        guard !Task.isCancelled else { return nil }
        return DerivedLibraryData(
            songsById: songsById,
            albums: albums,
            artists: artists,
            artistSections: artistSections,
            dailyRecommendedSongs: dailyRecommendedSongs,
            recentlyAddedSongs: recentlyAddedSongs,
            generatedPlaylists: generatedPlaylists
        )
    }

    static func songsById(for songs: [AudioItem]) -> [String: AudioItem] {
        // Servers can return the same item twice; keep the first instead of trapping.
        Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    static func dailyRecommendation(from songs: [AudioItem], day: Int, limit: Int) -> [AudioItem] {
        // Hash each id once rather than inside the sort comparator.
        songs
            .map { (score: deterministicScore(for: $0.id, day: day), song: $0) }
            .sorted { $0.score < $1.score }
            .prefix(limit)
            .map(\.song)
    }

    private static func recentlyAdded(from songs: [AudioItem], limit: Int) -> [AudioItem] {
        let sorted = songs.sorted {
            ($0.dateCreated ?? .distantPast) > ($1.dateCreated ?? .distantPast)
        }
        if sorted.first?.dateCreated != nil {
            return Array(sorted.prefix(limit))
        }
        return Array(songs.prefix(limit))
    }

    private static func deterministicScore(for id: String, day: Int) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for scalar in id.unicodeScalars {
            hash ^= UInt64(scalar.value)
            hash &*= 1_099_511_628_211
        }
        hash ^= UInt64(bitPattern: Int64(day)) &* 0x9E37_79B9_7F4A_7C15
        return avalanche(hash)
    }

    private static func avalanche(_ value: UInt64) -> UInt64 {
        var hash = value
        hash = (hash ^ (hash >> 30)) &* 0xBF58_476D_1CE4_E5B9
        hash = (hash ^ (hash >> 27)) &* 0x94D0_49BB_1331_11EB
        return hash ^ (hash >> 31)
    }
}

/// What `libraryStatus` says, kept as a value so nothing has to parse the text back.
private enum LibraryStatus: Equatable {
    case notConnected
    case homeContentLoaded(fromCache: Bool)
    case libraryLoaded(songs: Int, audiobooks: Int, fromCache: Bool)
    case failed(String)

    var text: String {
        switch self {
        case .notConnected:
            return "未连接"
        case .homeContentLoaded(let fromCache):
            return fromCache ? "已从缓存加载主页内容" : "已加载主页内容"
        case let .libraryLoaded(songs, audiobooks, fromCache):
            if songs == 0, audiobooks == 0, !fromCache {
                return "已连接，但服务器未返回音频内容"
            }
            let loaded = fromCache ? "已从缓存加载" : "已加载"
            if audiobooks == 0 {
                return "\(loaded) \(songs) 首歌曲"
            }
            if songs == 0 {
                return "\(loaded) \(audiobooks) 本有声书"
            }
            return "\(loaded) \(songs) 首歌曲和 \(audiobooks) 本有声书"
        case .failed(let message):
            return message
        }
    }
}
