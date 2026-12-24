import Foundation
import Observation
import Security

/// The NetEase Cloud Music account and its recommendation lists. Separate from the Emby account:
/// it has its own QR login and stays signed in when the Emby connection changes.
@MainActor
@Observable
final class NeteaseStore {
    struct SourceState: Equatable {
        var songs: [EmbyAudioItem] = []
        var isLoading = false
        var hasLoaded = false
        var errorMessage: String?
        /// The update period the list was loaded in (see `refreshPeriod`); it's reloaded once
        /// that period is over.
        var loadedPeriod: String?
    }

    enum LoginStatus: Equatable {
        case waitingForScan
        case waitingForConfirmation(nickname: String?)
        case expired
        case signedIn
    }

    struct LoginQRCode: Equatable {
        let key: String
        let url: URL
    }

    /// A like or unlike made here. Kept until NetEase answers, and after that while a list or ID
    /// request that left before the answer is still out, so that request's result can be corrected.
    private struct LikeChange {
        /// The song as 我喜欢的 lists it.
        let song: EmbyAudioItem
        let liked: Bool
        /// `likeClock` when the change was made; changes are re-applied in this order.
        let madeAt: Int
        /// `likeClock` when NetEase accepted the change; nil while it's pending.
        var acceptedAt: Int?
        /// Where the song sat in 我喜欢的 before the change, so a refused change can put it back.
        var previousEntry: (index: Int, song: EmbyAudioItem)?
    }

    private(set) var isSignedIn = false
    var loginNotice: String?
    private(set) var profile: NeteaseProfile?
    private(set) var sources: [NeteaseSource: SourceState] = [:]
    /// Song IDs in the account's "我喜欢的音乐". Nil until loaded.
    private(set) var likedSongIds: Set<String>?
    /// 「VIP 歌曲用 Emby 音源」: 我喜欢的 plays its VIP songs from the Emby library (`songList(for:)`).
    var playsVIPLikesFromEmby = false {
        didSet {
            defaults.set(playsVIPLikesFromEmby, forKey: Self.vipLikesFromEmbyKey)
            buildLibraryMatcherIfNeeded()
            resolveLikedList()
        }
    }
    /// 我喜欢的 as `songList(for:)` returns it with 「VIP 歌曲用 Emby 音源」 on. Resolved when the
    /// list, the switch, the library or its deleted songs change, not on every render.
    private var likedSongList = NeteaseSongList(songs: [])
    /// Likes and unlikes made here, by NetEase song ID.
    private var likeChanges: [String: LikeChange] = [:]

    private let client: NeteaseClient
    private let vault: any NeteaseCredentialStorage
    private let defaults: UserDefaults
    @ObservationIgnored private var credentials: NeteaseCredentials?
    @ObservationIgnored private var device: NeteaseDevice
    @ObservationIgnored private var likedPlaylistId: Int64?
    /// Changes on sign-in and sign-out so results for the previous account are dropped.
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var likedIdsTask: Task<Void, Never>?
    /// The account request in flight, shared by everything that needs the profile at once.
    @ObservationIgnored private var profileTask: Task<NeteaseProfile, Error>?
    /// Ticks whenever a like is made or accepted here; see `LikeChange`.
    @ObservationIgnored private var likeClock = 0
    /// `likeClock` when the 我喜欢的 request in flight left.
    @ObservationIgnored private var likesRequestClock: Int?
    /// `likeClock` when the liked-ID request in flight left.
    @ObservationIgnored private var likedIdsRequestClock: Int?

    /// The Emby library 我喜欢的 is matched against, from `updateLibrary`.
    @ObservationIgnored private var librarySongs: [EmbyAudioItem] = []
    /// `AppStore`'s version of `librarySongs`; nil before the first library arrives.
    @ObservationIgnored private var libraryVersion: Int?
    @ObservationIgnored private var deletedLibrarySongIds: Set<String> = []
    /// Built off the main actor. The previous one stays in use while one for a newer library builds.
    @ObservationIgnored private var libraryMatcher: NeteaseLibraryMatcher?
    /// Whether `libraryMatcher`, or the build in flight, is for the current `librarySongs`.
    @ObservationIgnored private var isLibraryMatcherCurrent = false
    @ObservationIgnored private var libraryMatcherGeneration = 0
    @ObservationIgnored private var libraryMatcherTask: Task<Void, Never>?
    /// What liked VIP songs are matched by, by song ID. Worked out off the main actor in bulk.
    @ObservationIgnored private var likedSongKeys: [String: NeteaseLibraryMatcher.SongKeys] = [:]
    @ObservationIgnored private var likedSongKeysTask: Task<Void, Never>?

    private static let deviceKey = "NeteaseDevice"
    private static let profileKey = "NeteaseProfile"
    private static let vipLikesFromEmbyKey = "NeteasePlaysVIPLikesFromEmby"
    /// Tracks the 我喜欢的 playlist detail asks for in full. NetEase may send fewer; the rest are
    /// looked up by ID.
    private static let likedDetailTrackCount = 1000
    private static let detailBatchSize = 500
    /// Song-detail batches requested at once.
    private static let detailConcurrency = 4
    /// Up to this many songs new to 我喜欢的 get their match keys on the main actor; more are
    /// worked out off it.
    private static let inlineKeyLimit = 20

    init(
        client: NeteaseClient = NeteaseClient(),
        vault: any NeteaseCredentialStorage = NeteaseCredentialVault(),
        defaults: UserDefaults = .standard
    ) {
        self.client = client
        self.vault = vault
        self.defaults = defaults
        device = Self.loadDevice(from: defaults)
        do {
            credentials = try vault.load()
        } catch {
            print("[Netease] Failed to read saved login: \(error.localizedDescription)")
        }
        isSignedIn = credentials?.musicU != nil
        if isSignedIn {
            profile = Self.loadCachedProfile(from: defaults)
        }
        playsVIPLikesFromEmby = defaults.bool(forKey: Self.vipLikesFromEmbyKey)
    }

    func state(for source: NeteaseSource) -> SourceState {
        sources[source] ?? SourceState()
    }

    // MARK: Login

    func createLoginQRCode() async throws -> LoginQRCode {
        let key = try await client.loginQRKey(context: anonymousContext)
        var components = URLComponents(string: "https://music.163.com/login")
        components?.queryItems = [URLQueryItem(name: "codekey", value: key)]
        guard let url = components?.url else { throw NeteaseError.invalidResponse }
        return LoginQRCode(key: key, url: url)
    }

    func checkLoginQRCode(_ code: LoginQRCode) async throws -> LoginStatus {
        let result = try await client.checkLoginQR(key: code.key, context: anonymousContext)
        switch result.code {
        case 800:
            return .expired
        case 801:
            return .waitingForScan
        case 802:
            return .waitingForConfirmation(nickname: result.nickname)
        case 803:
            guard result.cookies["MUSIC_U"]?.isEmpty == false else { throw NeteaseError.invalidResponse }
            try completeSignIn(cookies: result.cookies)
            await loadProfile()
            return .signedIn
        default:
            throw NeteaseError.server(code: result.code, message: nil)
        }
    }

    private func completeSignIn(cookies: [String: String]) throws {
        let saved = NeteaseCredentials(cookies: cookies.filter { !$0.value.isEmpty })
        try vault.save(saved)
        resetAccountState()
        credentials = saved
        isSignedIn = true
    }

    func signOut() {
        do {
            try vault.delete()
        } catch {
            print("[Netease] Failed to delete saved login: \(error.localizedDescription)")
        }
        credentials = nil
        isSignedIn = false
        resetAccountState()
    }

    private func resetAccountState() {
        loginNotice = nil
        generation = UUID()
        likedIdsTask?.cancel()
        likedIdsTask = nil
        profileTask?.cancel()
        profileTask = nil
        likedSongKeysTask?.cancel()
        likedSongKeysTask = nil
        profile = nil
        defaults.removeObject(forKey: Self.profileKey)
        sources = [:]
        likedSongIds = nil
        likedPlaylistId = nil
        likeChanges = [:]
        likesRequestClock = nil
        likedIdsRequestClock = nil
        likedSongKeys = [:]
        resolveLikedList()
    }

    /// NetEase rejected the saved login: forget it so the UI asks for a new one.
    private func expireSession() {
        guard isSignedIn else { return }
        signOut()
        loginNotice = NeteaseError.notSignedIn.errorDescription
    }

    func loadProfile() async {
        guard let context else { return }
        let generation = self.generation
        do {
            _ = try await fetchProfile(context: context)
        } catch {
            guard generation == self.generation else { return }
            handle(error)
        }
    }

    /// The account's profile, saved for the next launch. Everything that asks while a request is
    /// out shares it; a profile that arrives after the account changed is dropped.
    private func fetchProfile(context: NeteaseClient.Context) async throws -> NeteaseProfile {
        let generation = self.generation
        let task: Task<NeteaseProfile, Error>
        if let profileTask {
            task = profileTask
        } else {
            let client = self.client
            task = Task { try await client.account(context: context) }
            profileTask = task
        }
        defer {
            if generation == self.generation, profileTask == task {
                profileTask = nil
            }
        }
        let profile = try await task.value
        guard generation == self.generation else { throw CancellationError() }
        if self.profile != profile {
            self.profile = profile
            if let data = try? JSONEncoder().encode(profile) {
                defaults.set(data, forKey: Self.profileKey)
            }
        }
        return profile
    }

    // MARK: Lists

    func loadIfNeeded(_ source: NeteaseSource) async {
        let state = state(for: source)
        guard !state.isLoading else { return }
        let isStale = state.loadedPeriod != Self.refreshPeriod(for: source)
        guard !state.hasLoaded || isStale else { return }
        await refresh(source)
    }

    func refresh(_ source: NeteaseSource) async {
        guard let context else {
            updateSource(source) { $0.errorMessage = "请先登录云音乐。" }
            return
        }
        guard !state(for: source).isLoading else { return }
        let generation = self.generation
        // Taken before the request, so a list fetched just before an update isn't kept past it.
        let period = Self.refreshPeriod(for: source)
        let likesSince = likeClock
        if source == .likes {
            likesRequestClock = likesSince
        }
        updateSource(source) {
            $0.isLoading = true
            $0.errorMessage = nil
        }
        do {
            let loaded = try await loadSongs(source, context: context)
            var songs = Self.songList(loaded, source: source)
            if source == .likes, playsVIPLikesFromEmby {
                // Before the list shows, so its VIP songs don't flash as unavailable.
                await cacheMatchKeys(for: songs)
            }
            guard generation == self.generation else { return }
            if source == .likes {
                loginNotice = nil
                songs = reapplyLikeChanges(since: likesSince, to: songs)
                likedSongIds = Set(songs.compactMap { $0.netease?.songId })
                likesRequestClock = nil
            }
            updateSource(source) {
                $0.songs = songs
                $0.isLoading = false
                $0.hasLoaded = true
                $0.loadedPeriod = period
            }
            if source == .likes {
                pruneLikeChanges()
            } else {
                loadLikedIdsIfNeeded()
            }
        } catch {
            guard generation == self.generation else { return }
            // Leaving the page cancels the load; that's not a failure to show.
            let isCancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
            updateSource(source) {
                $0.isLoading = false
                $0.errorMessage = isCancelled ? nil : Self.message(for: error)
            }
            if source == .likes {
                likesRequestClock = nil
                pruneLikeChanges()
            }
            handle(error)
            if source == .likes {
                // 我喜欢的 would have brought the liked IDs that the hearts on the other lists need.
                loadLikedIdsIfNeeded()
            }
        }
    }

    /// Every list that hasn't been loaded or is out of date, side by side.
    func loadAllIfNeeded() async {
        guard isSignedIn else { return }
        let checkProfile = state(for: .likes).hasLoaded && !state(for: .likes).isLoading
        await withDiscardingTaskGroup { group in
            if checkProfile { group.addTask { await self.loadProfile() } }
            for source in NeteaseSource.allCases {
                group.addTask { await self.loadIfNeeded(source) }
            }
        }
    }

    func refreshAll() async {
        guard isSignedIn else { return }
        await withDiscardingTaskGroup { group in
            for source in NeteaseSource.allCases {
                group.addTask { await self.refresh(source) }
            }
        }
    }

    private func updateSource(_ source: NeteaseSource, _ change: (inout SourceState) -> Void) {
        var state = sources[source] ?? SourceState()
        let previousSongs = state.songs
        change(&state)
        sources[source] = state
        if source == .likes, state.songs != previousSongs {
            resolveLikedList()
        }
    }

    private func loadSongs(_ source: NeteaseSource, context: NeteaseClient.Context) async throws -> [NeteaseSongDTO] {
        switch source {
        case .daily:
            return try await client.dailySongs(context: context)
        case .radar:
            let detail = try await client.playlistDetail(
                id: NeteaseClient.radarPlaylistId,
                trialMode: NeteaseSource.radar.trialMode,
                context: context
            )
            return detail.tracks ?? []
        case .likes:
            return try await likedSongs(context: context)
        }
    }

    /// The whole "我喜欢的音乐" playlist. Its detail only carries the first tracks in full, so
    /// the rest are looked up by ID, a few batches at a time.
    private func likedSongs(context: NeteaseClient.Context) async throws -> [NeteaseSongDTO] {
        // A cached profile or playlist ID cannot establish whether the session still works.
        _ = try await fetchProfile(context: context)
        guard let playlistId = try await fetchLikedPlaylistId(context: context) else {
            throw NeteaseError.missingLikes
        }
        let detail = try await client.playlistDetail(
            id: playlistId,
            trackCount: Self.likedDetailTrackCount,
            context: context
        )
        let tracks = detail.tracks ?? []
        let ids = detail.trackIds ?? tracks.map(\.id)
        var songs = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let missing = ids.filter { songs[$0] == nil }
        let batchSize = Self.detailBatchSize
        let batches = stride(from: 0, to: missing.count, by: batchSize).map {
            Array(missing[$0..<min($0 + batchSize, missing.count)])
        }
        let client = self.client
        let concurrency = Self.detailConcurrency
        let fetched = try await withThrowingTaskGroup(of: [NeteaseSongDTO].self, returning: [NeteaseSongDTO].self) { group in
            var pending = batches.makeIterator()
            for _ in 0..<concurrency {
                guard let batch = pending.next() else { break }
                group.addTask { try await client.songDetails(ids: batch, context: context) }
            }
            var results: [NeteaseSongDTO] = []
            while let batchSongs = try await group.next() {
                results += batchSongs
                if let batch = pending.next() {
                    group.addTask { try await client.songDetails(ids: batch, context: context) }
                }
            }
            return results
        }
        for song in fetched {
            songs[song.id] = song
        }
        // Batches finish in any order; the playlist's order comes from `ids`.
        return ids.compactMap { songs[$0] }
    }

    private func fetchUserId(context: NeteaseClient.Context) async throws -> Int64 {
        if let userId = profile?.userId {
            return userId
        }
        return try await fetchProfile(context: context).userId
    }

    private func fetchLikedPlaylistId(context: NeteaseClient.Context) async throws -> Int64? {
        if let likedPlaylistId {
            return likedPlaylistId
        }
        let generation = self.generation
        let userId = try await fetchUserId(context: context)
        let playlists = try await client.userPlaylists(userId: userId, context: context)
        // Signed in as someone else meanwhile: this playlist isn't theirs.
        guard generation == self.generation else { throw CancellationError() }
        let liked = playlists.first { $0.specialType == 5 && $0.ownerId == userId }
        likedPlaylistId = liked?.id
        return liked?.id
    }

    nonisolated static func songList(_ songs: [NeteaseSongDTO], source: NeteaseSource) -> [EmbyAudioItem] {
        var seen = Set<Int64>()
        return songs.compactMap { song in
            guard seen.insert(song.id).inserted else { return nil }
            return EmbyAudioItem(netease: song, source: source)
        }
    }

    // MARK: Likes

    func isLiked(_ song: EmbyAudioItem) -> Bool {
        guard let songId = song.netease?.songId else { return false }
        // Changes made here come first: until the liked IDs load, they're all that's known.
        return likeChanges[songId]?.liked ?? likedSongIds?.contains(songId) ?? false
    }

    /// The liked IDs the hearts on 每日推荐 and 私人雷达 need. Loading 我喜欢的 brings them too, so
    /// they aren't asked for while it loads.
    private func loadLikedIdsIfNeeded() {
        guard likedSongIds == nil,
              !state(for: .likes).isLoading,
              sources.contains(where: { $0.key != .likes && $0.value.hasLoaded }) else { return }
        refreshLikedIds()
    }

    private func refreshLikedIds() {
        guard likedIdsTask == nil, let context else { return }
        let generation = self.generation
        let since = likeClock
        likedIdsRequestClock = since
        likedIdsTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if generation == self.generation {
                    self.likedIdsTask = nil
                    self.likedIdsRequestClock = nil
                    self.pruneLikeChanges()
                }
            }
            do {
                let userId = try await self.fetchUserId(context: context)
                let ids = try await self.client.likedSongIds(userId: userId, context: context)
                guard generation == self.generation else { return }
                self.likedSongIds = self.reapplyLikeChanges(since: since, to: ids)
            } catch {
                guard generation == self.generation else { return }
                self.handle(error)
            }
        }
    }

    /// Likes or unlikes the song on NetEase. Returns an error message when NetEase refused.
    func toggleLike(_ song: EmbyAudioItem) async -> String? {
        guard let track = song.netease, let context else { return "请先登录云音乐。" }
        let songId = track.songId
        let earlier = likeChanges[songId]
        // One request per song at a time.
        if let earlier, earlier.acceptedAt == nil {
            return nil
        }
        let generation = self.generation
        likeClock += 1
        var change = LikeChange(song: song.withNeteaseSource(.likes), liked: !isLiked(song), madeAt: likeClock)
        apply(&change, songId: songId)
        likeChanges[songId] = change

        do {
            let userId = try await fetchUserId(context: context)
            try await client.setLiked(change.liked, songId: songId, userId: userId, context: context)
            guard generation == self.generation else { return nil }
            likeClock += 1
            likeChanges[songId]?.acceptedAt = likeClock
            pruneLikeChanges()
            return nil
        } catch {
            guard generation == self.generation else { return nil }
            undoLike(songId)
            // A list request still out may yet need the earlier change.
            likeChanges[songId] = earlier
            handle(error)
            return Self.message(for: error)
        }
    }

    /// Applies a change to the liked IDs and, once it's loaded, to 我喜欢的.
    private func apply(_ change: inout LikeChange, songId: String) {
        if change.liked {
            likedSongIds?.insert(songId)
        } else {
            likedSongIds?.remove(songId)
        }
        guard sources[.likes]?.hasLoaded == true else { return }
        updateSource(.likes) { state in
            let previousEntry = Self.apply(change, songId: songId, to: &state.songs)
            change.previousEntry = previousEntry
        }
    }

    /// Takes back a change NetEase refused, for this song only: likes made meanwhile stay, and an
    /// unliked song goes back where it was.
    private func undoLike(_ songId: String) {
        guard let change = likeChanges[songId] else { return }
        if change.liked {
            likedSongIds?.remove(songId)
        } else {
            likedSongIds?.insert(songId)
        }
        guard sources[.likes]?.hasLoaded == true else { return }
        updateSource(.likes) { state in
            state.songs.removeAll { $0.netease?.songId == songId }
            if let previous = change.previousEntry {
                state.songs.insert(previous.song, at: min(previous.index, state.songs.count))
            }
        }
    }

    /// Puts a liked song at the top of 我喜欢的, or takes an unliked one out. Returns where the
    /// song was before.
    private static func apply(
        _ change: LikeChange,
        songId: String,
        to songs: inout [EmbyAudioItem]
    ) -> (index: Int, song: EmbyAudioItem)? {
        let index = songs.firstIndex { $0.netease?.songId == songId }
        let previous = index.map { (index: $0, song: songs[$0]) }
        songs.removeAll { $0.netease?.songId == songId }
        if change.liked {
            songs.insert(change.song, at: 0)
        }
        return previous
    }

    /// The changes a list or ID request that left at `since` may have missed, oldest first: the
    /// pending ones and those NetEase accepted after it left.
    private func likeChangesMissed(since: Int) -> [(songId: String, change: LikeChange)] {
        likeChanges
            .filter { $0.value.acceptedAt.map { $0 > since } ?? true }
            .sorted { $0.value.madeAt < $1.value.madeAt }
            .map { (songId: $0.key, change: $0.value) }
    }

    /// 我喜欢的 as NetEase sent it, with the changes it may have missed applied on top.
    private func reapplyLikeChanges(since: Int, to songs: [EmbyAudioItem]) -> [EmbyAudioItem] {
        var songs = songs
        for (songId, change) in likeChangesMissed(since: since) {
            let previousEntry = Self.apply(change, songId: songId, to: &songs)
            // Should NetEase refuse it after all, the song goes back where this list had it.
            if change.acceptedAt == nil {
                likeChanges[songId]?.previousEntry = previousEntry
            }
        }
        return songs
    }

    /// The liked IDs as NetEase sent them, with the changes they may have missed applied on top.
    private func reapplyLikeChanges(since: Int, to ids: Set<String>) -> Set<String> {
        var ids = ids
        for (songId, change) in likeChangesMissed(since: since) {
            if change.liked {
                ids.insert(songId)
            } else {
                ids.remove(songId)
            }
        }
        return ids
    }

    /// Forgets the accepted changes that no request in flight can have missed. All are kept while
    /// the liked IDs are unknown, since `isLiked` then reads them.
    private func pruneLikeChanges() {
        guard likedSongIds != nil else { return }
        let oldestRequest = [likesRequestClock, likedIdsRequestClock].compactMap { $0 }.min()
        let settled = likeChanges.filter { _, change in
            guard let acceptedAt = change.acceptedAt else { return false }
            return oldestRequest.map { acceptedAt <= $0 } ?? true
        }
        for songId in settled.keys {
            likeChanges[songId] = nil
        }
    }

    // MARK: Songs from the Emby library

    /// A list as it's shown and played. With 「VIP 歌曲用 Emby 音源」 on, 我喜欢的 plays its VIP
    /// songs from the Emby library, and those the library doesn't have can't be played. Cheap:
    /// 我喜欢的 is resolved when something it depends on changes, not here.
    func songList(for source: NeteaseSource) -> NeteaseSongList {
        guard source == .likes, playsVIPLikesFromEmby else {
            return NeteaseSongList(songs: state(for: source).songs)
        }
        return likedSongList
    }

    /// The Emby library 我喜欢的 is matched against. `AppStore` calls this whenever its songs are
    /// applied or cleared and whenever its deleted songs change. `version` changes only when the
    /// songs' metadata did: a refresh that brings new play counts alone keeps the matcher, and
    /// the main actor never compares two whole libraries to find out.
    func updateLibrary(_ songs: [EmbyAudioItem], version: Int, deletedSongIds: Set<String>) {
        let deletedChanged = deletedSongIds != deletedLibrarySongIds
        deletedLibrarySongIds = deletedSongIds
        if version != libraryVersion {
            libraryVersion = version
            librarySongs = songs
            isLibraryMatcherCurrent = false
            buildLibraryMatcherIfNeeded()
        }
        if deletedChanged {
            resolveLikedList()
        }
    }

    /// Builds the matcher for `librarySongs` off the main actor, while 「VIP 歌曲用 Emby 音源」 is
    /// on. A build that a newer library superseded is cancelled and never lands.
    private func buildLibraryMatcherIfNeeded() {
        guard playsVIPLikesFromEmby, !isLibraryMatcherCurrent else { return }
        isLibraryMatcherCurrent = true
        libraryMatcherTask?.cancel()
        libraryMatcherGeneration += 1
        let generation = libraryMatcherGeneration
        let songs = librarySongs
        guard !songs.isEmpty else {
            libraryMatcherTask = nil
            libraryMatcher = NeteaseLibraryMatcher(library: [])
            resolveLikedList()
            return
        }
        libraryMatcherTask = Task.detached(priority: .userInitiated) { [weak self] in
            let matcher = NeteaseLibraryMatcher(library: songs)
            guard !Task.isCancelled else { return }
            await self?.applyLibraryMatcher(matcher, generation: generation)
        }
    }

    private func applyLibraryMatcher(_ matcher: NeteaseLibraryMatcher, generation: Int) {
        guard generation == libraryMatcherGeneration else { return }
        libraryMatcherTask = nil
        libraryMatcher = matcher
        resolveLikedList()
    }

    /// Resolves 我喜欢的 into `likedSongList`. Lookups only: the matcher and the songs' match keys
    /// are worked out off the main actor, and until they are, VIP songs count as unavailable.
    private func resolveLikedList() {
        guard playsVIPLikesFromEmby else { return }
        let songs = state(for: .likes).songs
        let missing = songs.filter { $0.netease?.isVIP == true && likedSongKeys[$0.id] == nil }
        if missing.count > Self.inlineKeyLimit {
            cacheLikedSongKeysInBackground()
        } else {
            // A few new songs, such as one just liked, are quicker done here.
            for song in missing {
                likedSongKeys[song.id] = NeteaseLibraryMatcher.SongKeys(song)
            }
        }
        let matcher = libraryMatcher
        let keys = likedSongKeys
        likedSongList = NeteaseSongList(resolving: songs, excluding: deletedLibrarySongIds) { song in
            guard let matcher, let songKeys = keys[song.id] else { return nil }
            return matcher.librarySong(for: songKeys)
        }
    }

    /// Works out, off the main actor, the match keys of the VIP songs among `songs` not seen before.
    private func cacheMatchKeys(for songs: [EmbyAudioItem]) async {
        let missing = songs.filter { $0.netease?.isVIP == true && likedSongKeys[$0.id] == nil }
        guard !missing.isEmpty else { return }
        let generation = self.generation
        let keys = await Task.detached(priority: .userInitiated) {
            missing.map { (id: $0.id, keys: NeteaseLibraryMatcher.SongKeys($0)) }
        }.value
        guard generation == self.generation else { return }
        for entry in keys {
            likedSongKeys[entry.id] = entry.keys
        }
    }

    /// `cacheMatchKeys` for 我喜欢的 without holding anything up; resolves it again when done,
    /// which picks up any songs added meanwhile.
    private func cacheLikedSongKeysInBackground() {
        guard likedSongKeysTask == nil else { return }
        let generation = self.generation
        likedSongKeysTask = Task { [weak self] in
            guard let self else { return }
            await self.cacheMatchKeys(for: self.state(for: .likes).songs)
            guard generation == self.generation else { return }
            self.likedSongKeysTask = nil
            self.resolveLikedList()
        }
    }

    // MARK: Playback

    /// A stream for the track, requested under the scene of the list it came from.
    ///
    /// Asks for `NeteaseStreamLevel.preferred`. Should NetEase answer with only a clip or nothing
    /// there, 标准 is tried too, in case a scene grants the full song only at that quality.
    func playback(for song: EmbyAudioItem) async throws -> NeteasePlayback {
        guard let track = song.netease else { return .unavailable }
        guard let context else { throw NeteaseError.notSignedIn }
        let songDurationMs = Int64(song.duration * 1000)
        do {
            let item = try await client.songURL(songId: track.songId, trialMode: track.source.trialMode, context: context)
            let playback = NeteasePlayback.classify(item, songDurationMs: songDurationMs)
            guard playback.kind == .trial || playback.kind == .unavailable,
                  NeteaseStreamLevel.preferred != .standard,
                  let standardItem = try? await client.songURL(
                      songId: track.songId,
                      trialMode: track.source.trialMode,
                      level: .standard,
                      context: context
                  ) else { return playback }
            let standard = NeteasePlayback.classify(standardItem, songDurationMs: songDurationMs)
            return standard.kind == .full ? standard : playback
        } catch {
            handle(error)
            throw error
        }
    }

    func lyrics(for song: EmbyAudioItem) async -> String? {
        guard let songId = song.netease?.songId, let context else { return nil }
        do {
            return try await client.lyrics(songId: songId, context: context)
        } catch {
            print("[Netease] Failed to load lyrics: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: Helpers

    private var context: NeteaseClient.Context? {
        guard let credentials, credentials.musicU != nil else { return nil }
        return NeteaseClient.Context(credentials: credentials, device: device)
    }

    /// Login requests go out before there's an account.
    private var anonymousContext: NeteaseClient.Context {
        NeteaseClient.Context(credentials: NeteaseCredentials(cookies: [:]), device: device)
    }

    private func handle(_ error: Error) {
        guard let error = error as? NeteaseError else { return }
        switch error {
        case .notSignedIn: expireSession()
        case .accountUnavailable, .missingLikes:
            if isSignedIn { loginNotice = error.errorDescription }
        default: break
        }
    }

    nonisolated static func message(for error: Error) -> String {
        if let error = error as? LocalizedError, let description = error.errorDescription {
            return description
        }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost:
                return "网络不可用，请检查网络连接。"
            case .timedOut:
                return "连接云音乐超时，请稍后重试。"
            default:
                break
            }
        }
        return error.localizedDescription
    }

    /// The update period a list loaded at `date` belongs to. A list loaded in an earlier period
    /// is reloaded the next time its page shows or the app comes back to the foreground.
    ///
    /// - 每日推荐 changes at 06:00 Beijing time, so its period runs from 06:00 to 06:00. Before
    ///   then, NetEase still returns the previous day's list.
    /// - 私人雷达 is updated daily, but NetEase doesn't say when, so it's checked again after
    ///   both midnight and 06:00.
    /// - 我喜欢的 only changes when the account likes a song; likes made here update it directly.
    nonisolated static func refreshPeriod(for source: NeteaseSource, at date: Date = Date()) -> String? {
        switch source {
        case .daily:
            return beijingDay(date.addingTimeInterval(-Double(dailyUpdateHour) * 3600))
        case .radar:
            let hour = beijingCalendar.component(.hour, from: date)
            let start = hour < dailyUpdateHour ? 0 : dailyUpdateHour
            return beijingDay(date) + String(format: " %02ld:00", start)
        case .likes:
            return nil
        }
    }

    /// The Beijing hour 每日推荐 changes at.
    nonisolated static let dailyUpdateHour = 6

    nonisolated static func beijingDay(_ date: Date = Date()) -> String {
        let parts = beijingCalendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04ld-%02ld-%02ld", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private nonisolated static var beijingCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        return calendar
    }

    private static func loadDevice(from defaults: UserDefaults) -> NeteaseDevice {
        if let data = defaults.data(forKey: deviceKey),
           let device = try? JSONDecoder().decode(NeteaseDevice.self, from: data) {
            return device
        }
        let device = NeteaseDevice.generate()
        if let data = try? JSONEncoder().encode(device) {
            defaults.set(data, forKey: deviceKey)
        }
        return device
    }

    private static func loadCachedProfile(from defaults: UserDefaults) -> NeteaseProfile? {
        guard let data = defaults.data(forKey: profileKey) else { return nil }
        return try? JSONDecoder().decode(NeteaseProfile.self, from: data)
    }
}

extension EmbyAudioItem {
    /// The same NetEase song as listed under another entry point, which changes the scene
    /// its stream is requested under.
    func withNeteaseSource(_ source: NeteaseSource) -> EmbyAudioItem {
        guard let netease, netease.source != source else { return self }
        var copy = self
        copy.netease = NeteaseTrack(
            songId: netease.songId,
            source: source,
            coverURL: netease.coverURL,
            isVIP: netease.isVIP,
            bitrate: netease.bitrate
        )
        return copy
    }
}

/// Where the NetEase login is kept: the Keychain, or memory in tests.
protocol NeteaseCredentialStorage: Sendable {
    func load() throws -> NeteaseCredentials?
    func save(_ credentials: NeteaseCredentials) throws
    func delete() throws
}

/// The NetEase login cookies, in the Keychain since `MUSIC_U` signs the account in.
struct NeteaseCredentialVault: NeteaseCredentialStorage {
    private let item = KeychainItem(service: "PrivSong.Netease", account: "login-cookies")

    func load() throws -> NeteaseCredentials? {
        guard let data = try reportingVaultErrors({ try item.read() }) else { return nil }
        return try JSONDecoder().decode(NeteaseCredentials.self, from: data)
    }

    func save(_ credentials: NeteaseCredentials) throws {
        let data = try JSONEncoder().encode(credentials)
        try reportingVaultErrors { try item.write(data) }
    }

    func delete() throws {
        try reportingVaultErrors { try item.delete() }
    }

    /// Keychain failures as the message the NetEase pages show.
    private func reportingVaultErrors<Value>(_ operation: () throws -> Value) throws -> Value {
        do {
            return try operation()
        } catch let error as KeychainError {
            throw NeteaseVaultError(status: error.status)
        }
    }
}

struct NeteaseVaultError: LocalizedError {
    let status: OSStatus

    var errorDescription: String? {
        "无法保存云音乐登录信息（钥匙串错误 \(status)）。"
    }
}

// MARK: - NetEase songs from the Emby library

/// A NetEase list ready to show: `songs` in order, with `unavailableIds` marking the rows that
/// can't be played and `libraryIds` the songs swapped in from the Emby library.
struct NeteaseSongList {
    private(set) var songs: [EmbyAudioItem]
    private(set) var unavailableIds: Set<String> = []
    private(set) var libraryIds: Set<String> = []
    /// What plays when the list is played: everything but the unavailable songs.
    private(set) var playableSongs: [EmbyAudioItem]

    /// The songs as they are, all playable.
    init(songs: [EmbyAudioItem]) {
        self.songs = songs
        playableSongs = songs
    }

    /// VIP songs are swapped for their library song, or kept and marked unavailable when
    /// `librarySong` has none; other songs are left alone. A library song two NetEase songs match
    /// is listed once, and `excluded` songs (deleted from the server) count as missing.
    init(
        resolving songs: [EmbyAudioItem],
        excluding excluded: Set<String>,
        librarySong: (EmbyAudioItem) -> EmbyAudioItem?
    ) {
        var list: [EmbyAudioItem] = []
        var unavailableIds = Set<String>()
        var libraryIds = Set<String>()
        var listedIds = Set<String>()
        for song in songs {
            guard song.netease?.isVIP == true else {
                if listedIds.insert(song.id).inserted {
                    list.append(song)
                }
                continue
            }
            if let match = librarySong(song), !excluded.contains(match.id) {
                if listedIds.insert(match.id).inserted {
                    list.append(match)
                    libraryIds.insert(match.id)
                }
            } else if listedIds.insert(song.id).inserted {
                list.append(song)
                unavailableIds.insert(song.id)
            }
        }
        self.songs = list
        self.unavailableIds = unavailableIds
        self.libraryIds = libraryIds
        playableSongs = unavailableIds.isEmpty ? list : list.filter { !unavailableIds.contains($0.id) }
    }
}

/// Finds NetEase songs in the Emby library: the same title (ignoring case, width, spaces,
/// punctuation and Traditional versus Simplified Chinese, then also bracketed parts such as
/// 「(Live)」) and at least one shared artist.
///
/// Building one folds every title and artist in the library, so it's built off the main actor;
/// lookups are then cheap.
struct NeteaseLibraryMatcher: Sendable {
    /// What a song is matched by.
    struct SongKeys: Sendable {
        let title: String
        /// `title` without bracketed parts.
        let baseTitle: String
        let artists: Set<String>

        init(_ song: EmbyAudioItem) {
            title = NeteaseLibraryMatcher.key(song.name)
            let base = NeteaseLibraryMatcher.withoutBrackets(song.name)
            baseTitle = base == song.name ? title : NeteaseLibraryMatcher.key(base)
            artists = NeteaseLibraryMatcher.artistKeys((song.artists ?? []) + [song.albumArtist].compactMap { $0 })
        }
    }

    private struct Candidate: Sendable {
        let song: EmbyAudioItem
        let artists: Set<String>
    }

    private var byTitle: [String: [Candidate]] = [:]
    private var byBaseTitle: [String: [Candidate]] = [:]

    /// Stops early once its task is cancelled: a newer library replaced it, so it's dropped anyway.
    init(library: [EmbyAudioItem]) {
        for song in library where song.netease == nil && !song.isAudiobookAudio {
            if Task.isCancelled { break }
            let keys = SongKeys(song)
            guard !keys.title.isEmpty else { continue }
            let candidate = Candidate(song: song, artists: keys.artists)
            byTitle[keys.title, default: []].append(candidate)
            if !keys.baseTitle.isEmpty {
                byBaseTitle[keys.baseTitle, default: []].append(candidate)
            }
        }
    }

    /// The library's copy of a NetEase song, or nil when the library doesn't have it.
    func librarySong(for keys: SongKeys) -> EmbyAudioItem? {
        Self.match(byTitle[keys.title], keys) ?? Self.match(byBaseTitle[keys.baseTitle], keys)
    }

    /// `NeteaseSongList(resolving:)` with this library, working out each song's keys on the spot.
    func resolve(_ songs: [EmbyAudioItem], excluding excluded: Set<String> = []) -> NeteaseSongList {
        NeteaseSongList(resolving: songs, excluding: excluded) { librarySong(for: SongKeys($0)) }
    }

    private static func match(_ candidates: [Candidate]?, _ keys: SongKeys) -> EmbyAudioItem? {
        guard let candidates else { return nil }
        if let match = candidates.first(where: { sharesArtist($0.artists, keys.artists) }) {
            return match.song
        }
        // Without artists to compare, only a title the library has once is trusted.
        return keys.artists.isEmpty && candidates.count == 1 ? candidates[0].song : nil
    }

    private static func sharesArtist(_ libraryArtists: Set<String>, _ artists: Set<String>) -> Bool {
        libraryArtists.contains { libraryArtist in
            artists.contains { artist in
                artist == libraryArtist
                    || (min(artist.count, libraryArtist.count) >= 2
                        && (artist.contains(libraryArtist) || libraryArtist.contains(artist)))
            }
        }
    }

    private static let artistSeparators = CharacterSet(charactersIn: "/&,，、;；")
    private static let keyCharacters = CharacterSet.alphanumerics
    private static let openingBrackets: Set<Character> = ["(", "[", "（", "【"]
    private static let closingBrackets: Set<Character> = [")", "]", "）", "】"]

    /// Emby often keeps several artists in one string: 「周杰伦/费玉清」, 「A & B」.
    static func artistKeys(_ names: [String]) -> Set<String> {
        var keys = Set<String>()
        for name in Set(names) {
            let parts = name.components(separatedBy: artistSeparators)
            for part in parts.count > 1 ? [name] + parts : parts {
                let partKey = key(part)
                if !partKey.isEmpty {
                    keys.insert(partKey)
                }
            }
        }
        return keys
    }

    /// Lower-cased, half-width letters and digits only, with Traditional Chinese made Simplified.
    static func key(_ text: String) -> String {
        var folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        // Only non-ASCII text can hold Traditional characters, and the transform is slow.
        if folded.unicodeScalars.contains(where: { !$0.isASCII }),
           let simplified = folded.applyingTransform(StringTransform("Hant-Hans"), reverse: false) {
            folded = simplified
        }
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: folded.unicodeScalars.filter { keyCharacters.contains($0) })
        return String(scalars)
    }

    /// The title with each bracketed part, such as 「(Live)」 or 「【伴奏】」, taken out.
    static func withoutBrackets(_ title: String) -> String {
        guard title.contains(where: { openingBrackets.contains($0) }) else { return title }
        var result = ""
        var rest = Substring(title)
        while let open = rest.firstIndex(where: { openingBrackets.contains($0) }),
              let close = rest[rest.index(after: open)...].firstIndex(where: { closingBrackets.contains($0) }) {
            result.append(contentsOf: rest[..<open])
            rest = rest[rest.index(after: close)...]
        }
        result.append(contentsOf: rest)
        return result
    }
}
