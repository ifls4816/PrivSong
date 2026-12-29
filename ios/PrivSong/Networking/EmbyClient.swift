import Foundation
import Network

struct InitialHomeContent: Codable, Sendable {
    let playlists: [MusicPlaylist]?
    let audiobookEpisodes: [AudioItem]?
    let dailySeedSongs: [AudioItem]?
    let recentlyAddedSongs: [AudioItem]?
    let mostPlayedSongs: [AudioItem]?
}

private struct EmbyServerInfo: Decodable {
    let id: String?
    let localAddress: String?
    let localAddresses: [String]?

    private enum CodingKeys: String, CodingKey {
        case id = "Id"
        case localAddress = "LocalAddress"
        case localAddresses = "LocalAddresses"
    }

    var localDiscovery: (serverId: String, addresses: [URL])? {
        guard let id, !id.isEmpty else { return nil }
        let reported = (localAddresses ?? []) + [localAddress].compactMap { $0 }
        var seen = Set<URL>()
        let addresses = reported.compactMap { address -> URL? in
            let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmed), url.host() != nil,
                  seen.insert(url).inserted else { return nil }
            return url
        }
        return addresses.isEmpty ? nil : (id, addresses)
    }
}

struct EmbyClient: Sendable {
    private let session: URLSession
    private let jsonDecoder: JSONDecoder
    private let deviceIdKey = "EmbyDeviceId"
    private let itemFields = "Album,AlbumId,AlbumArtist,AlbumPrimaryImageTag,Artists,Bitrate,Container,DateCreated,ImageTags,IndexNumber,MediaType,ParentId,ParentIndexNumber,PrimaryImageItemId,ProductionYear,RunTimeTicks,SortName,UserData"

    init(session: URLSession = .shared) {
        self.session = session
        self.jsonDecoder = JSONDecoder()
    }

    func authenticate(server: String, username: String, password: String) async throws -> ServerSession {
        let baseURL = try Self.normalizedServerURL(server)
        var request = try makeRequest("Users/AuthenticateByName", server: baseURL, accessToken: nil, method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "Username": username,
            "Pw": password
        ])

        let response: EmbyAuthResponse
        do {
            response = try await send(request)
        } catch ServerError.unauthorized {
            // Here a 401 turns down the name and password, not a session.
            throw ServerError.invalidCredentials
        }
        return ServerSession(
            serverURL: baseURL,
            userId: response.user.id,
            username: response.user.name,
            accessToken: response.accessToken,
            kind: .emby
        )
    }

    func fetchSongs(session embySession: ServerSession) async throws -> [AudioItem] {
        let views = try await fetchViews(session: embySession)
        let musicViews = views.filter(\.isMusicLibrary)
        guard !musicViews.isEmpty else { return [] }

        let scopedSongs = try await fetchAudio(in: musicViews, includeItemTypes: "Audio", session: embySession).items
        if !scopedSongs.isEmpty {
            return scopedSongs.filter { !$0.isAudiobookAudio }
        }

        // Nothing in the music libraries: look for audio anywhere the user can see, with the type
        // filters only. The unfiltered listing that used to follow downloaded every movie and
        // episode on the server, only to keep items these two queries already match.
        let primary = try await fetchSongs(
            session: embySession,
            parentId: nil,
            filterName: "IncludeItemTypes",
            filterValue: "Audio"
        )
        if !primary.isEmpty {
            return primary.filter { !$0.isAudiobookAudio }
        }

        let mediaTypeMatches = try await fetchSongs(
            session: embySession,
            parentId: nil,
            filterName: "MediaTypes",
            filterValue: "Audio"
        )
        return mediaTypeMatches.filter { !$0.isAudiobookAudio }
    }

    /// One capped title-search request per music library. Unlike `fetchSongs`, it never falls back
    /// to walking the directory tree, which turned every search without title hits into a full crawl.
    func searchSongs(session embySession: ServerSession, searchTerm: String, limit: Int) async throws -> [AudioItem] {
        let musicViews = try await fetchViews(session: embySession).filter(\.isMusicLibrary)
        var songs: [AudioItem] = []

        for view in musicViews {
            let response = try await fetchSongPage(
                session: embySession,
                searchTerm: searchTerm,
                parentId: view.id,
                filterName: "IncludeItemTypes",
                filterValue: "Audio",
                startIndex: 0,
                limit: limit,
                sortBy: "SortName",
                sortOrder: "Ascending"
            )
            songs.append(contentsOf: response.items.filter { $0.isAudio && !$0.isAudiobookAudio })
        }

        return Array(uniqueSongs(songs).prefix(limit))
    }

    func fetchInitialHomeContent(session embySession: ServerSession) async throws -> InitialHomeContent {
        let views = try await fetchViews(session: embySession)
        let musicViews = views.filter(\.isMusicLibrary)
        let audiobookViews = views.filter(\.isAudiobookLibrary)
        guard !musicViews.isEmpty || !audiobookViews.isEmpty else {
            throw ServerError.noPlayableLibrary(views.map { "\($0.name)(\($0.collectionType ?? "unknown"))" })
        }

        async let playlists = fetchPlaylistSummaries(session: embySession)
        async let audiobookEpisodes = fetchAudiobookEpisodesWithoutCrawling(from: audiobookViews, session: embySession)
        async let dailySeedSongs = fetchSongSample(
            from: musicViews,
            session: embySession,
            sortBy: "Random",
            sortOrder: "Ascending",
            limit: 50
        )
        async let recentlyAddedSongs = fetchSongSample(
            from: musicViews,
            session: embySession,
            sortBy: "DateCreated",
            sortOrder: "Descending",
            limit: 50
        )
        async let mostPlayedSongs = fetchSongSample(
            from: musicViews,
            session: embySession,
            sortBy: "PlayCount",
            sortOrder: "Descending",
            limit: 50
        )

        return InitialHomeContent(
            playlists: try? await playlists,
            audiobookEpisodes: try? await audiobookEpisodes,
            dailySeedSongs: try? await dailySeedSongs,
            recentlyAddedSongs: try? await recentlyAddedSongs,
            mostPlayedSongs: try? await mostPlayedSongs
        )
    }

    func fetchMostPlayedSongs(session embySession: ServerSession, limit: Int = 50) async throws -> [AudioItem] {
        let views = try await fetchViews(session: embySession)
        let musicViews = views.filter(\.isMusicLibrary)
        guard !musicViews.isEmpty else { return [] }

        return try await fetchSongSample(
            from: musicViews,
            session: embySession,
            sortBy: "PlayCount",
            sortOrder: "Descending",
            limit: limit
        )
    }

    func fetchFavoriteSongs(session embySession: ServerSession) async throws -> [AudioItem] {
        let views = try await fetchViews(session: embySession)
        let musicViews = views.filter(\.isMusicLibrary)

        if musicViews.isEmpty {
            return uniqueSongs(try await fetchFavoriteSongs(parentId: nil, session: embySession))
                .filter { $0.isAudio && !$0.isAudiobookAudio }
        }

        var songs: [AudioItem] = []
        for view in musicViews {
            let viewSongs = try await fetchFavoriteSongs(parentId: view.id, session: embySession)
            songs.append(contentsOf: viewSongs)
        }
        return uniqueSongs(songs).filter { $0.isAudio && !$0.isAudiobookAudio }
    }

    func setFavorite(itemId: String, isFavorite: Bool, session embySession: ServerSession) async throws {
        let request = try makeRequest(
            "Users/\(embySession.userId)/FavoriteItems/\(itemId)",
            session: embySession,
            method: isFavorite ? "POST" : "DELETE"
        )
        try await sendEmpty(request)
    }

    func fetchAudiobookEpisodes(session embySession: ServerSession) async throws -> [AudioItem] {
        let views = try await fetchViews(session: embySession)
        return try await fetchAudiobookEpisodes(from: views.filter(\.isAudiobookLibrary), session: embySession)
    }

    func fetchItems(
        itemIds: [String],
        session embySession: ServerSession,
        includesMediaSources: Bool = false
    ) async throws -> [AudioItem] {
        let ids = itemIds
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !ids.isEmpty else { return [] }

        let chunkSize = 80
        var items: [AudioItem] = []
        var startIndex = ids.startIndex

        while startIndex < ids.endIndex {
            let endIndex = ids.index(startIndex, offsetBy: chunkSize, limitedBy: ids.endIndex) ?? ids.endIndex
            let chunk = Array(ids[startIndex..<endIndex])
            var request = try makeRequest("Users/\(embySession.userId)/Items", session: embySession, query: [
                URLQueryItem(name: "Ids", value: chunk.joined(separator: ",")),
                URLQueryItem(name: "Fields", value: includesMediaSources ? "\(itemFields),MediaSources" : itemFields),
                URLQueryItem(name: "Limit", value: "\(chunk.count)")
            ])
            if includesMediaSources { request.timeoutInterval = 3 }

            let response: EmbyItemsResponse = try await send(request)
            items.append(contentsOf: response.items)
            startIndex = endIndex
        }

        return items
    }

    func fetchPlaylistSummaries(session embySession: ServerSession) async throws -> [MusicPlaylist] {
        try await fetchPlaylistItems(session: embySession)
            .map { item in
                let count = item.childCount ?? 0
                return MusicPlaylist(
                    id: item.id,
                    name: item.name,
                    description: "\(count) 首歌曲",
                    songs: [],
                    songCount: item.childCount
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The first few songs of each playlist, enough for cover artwork. Fetched concurrently;
    /// playlists that fail are simply left out of the result.
    func fetchPlaylistCoverSongs(
        playlistIds: [String],
        session embySession: ServerSession,
        limit: Int = 4
    ) async -> [String: [AudioItem]] {
        await withTaskGroup(of: (String, [AudioItem]?).self) { group in
            var pending = playlistIds.makeIterator()
            @Sendable func fetchCover(_ id: String) async -> (String, [AudioItem]?) {
                let songs = try? await fetchPlaylistSongPage(
                    playlistId: id, startIndex: 0, limit: limit, session: embySession
                ).items.filter(\.isAudio)
                return (id, songs)
            }
            for _ in 0..<4 {
                guard let id = pending.next() else { break }
                group.addTask { await fetchCover(id) }
            }
            var covers: [String: [AudioItem]] = [:]
            for await (playlistId, songs) in group {
                if !Task.isCancelled, let id = pending.next() {
                    group.addTask { await fetchCover(id) }
                }
                if let songs {
                    covers[playlistId] = songs
                }
            }
            return covers
        }
    }

    func fetchPlaylistSongs(playlistId: String, session embySession: ServerSession) async throws -> [AudioItem] {
        do {
            return try await fetchPlaylistSongsFromPlaylistEndpoint(playlistId: playlistId, session: embySession)
        } catch {
            // Fall back only when the server says the playlist endpoint isn't usable (an
            // unexpected payload). A timeout or lost connection would just fail again.
            guard Self.isUnsupportedEndpoint(error) else { throw error }
            return try await fetchSongs(
                session: embySession,
                parentId: playlistId,
                filterName: "IncludeItemTypes",
                filterValue: "Audio"
            )
        }
    }

    func fetchMusicFolders(session embySession: ServerSession) async throws -> [MusicFolder] {
        let views = try await fetchViews(session: embySession)
        let musicViews = views.filter(\.isMusicLibrary)
        guard !musicViews.isEmpty else { return [] }

        var folders: [MusicFolder] = []
        var seen = Set<String>()
        for view in musicViews {
            let children = try await fetchDirectoryItems(parentId: view.id, session: embySession)
            for child in children where child.canContainAudio && seen.insert(child.id).inserted {
                folders.append(MusicFolder(id: child.id, name: child.name))
            }
        }

        return folders.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func fetchFolderSongs(folderId: String, session embySession: ServerSession) async throws -> [AudioItem] {
        let children = try await fetchDirectoryItems(parentId: folderId, session: embySession)
        return uniqueSongs(children.filter { $0.isAudio && !$0.isAudiobookAudio })
    }

    func createPlaylist(name: String, songs: [AudioItem], resumingId: String? = nil, session embySession: ServerSession) async throws -> MusicPlaylist {
        let playlistName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !playlistName.isEmpty else { throw ServerError.invalidPlaylistName }

        let songIds = songs.map(\.id)
        let playlistId: String
        let savedCount: Int
        if let resumingId {
            playlistId = resumingId
            let existing = try await fetchPlaylistEntries(playlistId: playlistId, session: embySession)
            guard songIds.starts(with: existing.map(\.itemId)) else { throw ServerError.playlistContentsMismatch }
            savedCount = existing.count
        } else {
            let initialItems = Array(songIds.prefix(80))
            playlistId = try await createPlaylistRecord(playlistName, initialItemIds: initialItems, session: embySession)
            savedCount = initialItems.count
        }
        do {
            try await addPlaylistItems(playlistId: playlistId, itemIds: Array(songIds.dropFirst(savedCount)), session: embySession)
        } catch {
            throw ServerError.incompletePlaylist(id: playlistId, reason: error.localizedDescription)
        }
        return MusicPlaylist(
            id: playlistId,
            name: playlistName,
            description: "\(songs.count) 首歌曲",
            songs: songs,
            songCount: songs.count
        )
    }

    private func createPlaylistRecord(_ playlistName: String, initialItemIds: [String], session embySession: ServerSession) async throws -> String {
        var queryItems = [
            URLQueryItem(name: "UserId", value: embySession.userId),
            URLQueryItem(name: "Name", value: playlistName),
            URLQueryItem(name: "MediaType", value: "Audio")
        ]
        if !initialItemIds.isEmpty {
            queryItems.append(URLQueryItem(name: "Ids", value: initialItemIds.joined(separator: ",")))
        }
        let request = try makeRequest("Playlists", session: embySession, query: queryItems, method: "POST")

        let response: EmbyPlaylistCreationResponse = try await send(request)
        guard let playlistId = response.id, !playlistId.isEmpty else {
            throw ServerError.invalidResponse
        }
        return playlistId
    }

    func replacePlaylistSongs(playlistId: String, songs: [AudioItem], session embySession: ServerSession) async throws {
        let key = "\(embySession.account.id)/\(playlistId)"
        try await PlaylistReplacementGate.shared.run(key: key) {
            let original = try await fetchPlaylistEntries(playlistId: playlistId, session: embySession)
            let originalIds = original.map(\.itemId)
            let replacementIds = songs.map(\.id)
            guard originalIds != replacementIds else { return }
            let entryIds = try editableEntryIds(from: original)
            try Task.checkCancellation()
            do {
                try await removePlaylistItems(playlistId: playlistId, entryIds: entryIds, session: embySession)
                try await addPlaylistItems(playlistId: playlistId, itemIds: replacementIds, session: embySession)
                let verified = try await fetchPlaylistEntries(playlistId: playlistId, session: embySession)
                guard verified.map(\.itemId) == replacementIds else {
                    throw ServerError.playlistContentsMismatch
                }
            } catch {
                // A rejected response can follow a successful mutation. Re-read the server,
                // and keep restoration alive even if the original caller was cancelled.
                let restored = await Task.detached {
                    await restorePlaylist(playlistId: playlistId, originalIds: originalIds, session: embySession)
                }.value
                throw ServerError.playlistReplacementFailed(reason: error.localizedDescription, restored: restored)
            }
        }
    }

    func addPlaylistSongs(playlistId: String, songs: [AudioItem], session embySession: ServerSession) async throws {
        // Not into a playlist that is being replaced: it is empty for a moment, and checked afterwards.
        try await PlaylistReplacementGate.shared.run(key: "\(embySession.account.id)/\(playlistId)") {
            try await addPlaylistItems(playlistId: playlistId, itemIds: songs.map(\.id), session: embySession)
        }
    }

    private func restorePlaylist(playlistId: String, originalIds: [String], session: ServerSession) async -> Bool {
        do {
            let current = try await fetchPlaylistEntries(playlistId: playlistId, session: session)
            if current.map(\.itemId) == originalIds { return true }
            let entryIds = try editableEntryIds(from: current)
            try await removePlaylistItems(playlistId: playlistId, entryIds: entryIds, session: session)
            try await addPlaylistItems(playlistId: playlistId, itemIds: originalIds, session: session)
        } catch {
            // Verify the final state even when a write returned an error.
        }
        guard let verified = try? await fetchPlaylistEntries(playlistId: playlistId, session: session) else {
            return false
        }
        return verified.map(\.itemId) == originalIds
    }

    func deletePlaylist(playlistId: String, session embySession: ServerSession) async throws {
        let request = try makeRequest(
            "Items/Delete",
            session: embySession,
            query: [URLQueryItem(name: "Ids", value: playlistId)],
            method: "POST"
        )
        try await sendEmpty(request)

        let playlists = try await fetchPlaylistSummaries(session: embySession)
        guard !playlists.contains(where: { $0.id == playlistId }) else {
            throw ServerError.playlistDeleteFailed
        }
    }

    /// Deletes a song from the Emby library, including its audio file on the server's disk.
    /// Requires the user to have media deletion permission in Emby. Irreversible.
    func deleteSong(itemId: String, session embySession: ServerSession) async throws {
        let request = try makeRequest(
            "Items/Delete",
            session: embySession,
            query: [URLQueryItem(name: "Ids", value: itemId)],
            method: "POST"
        )
        try await sendEmpty(request)

        // Emby can answer 2xx without deleting (e.g. missing permission); confirm it's gone.
        let remaining = try await fetchItems(itemIds: [itemId], session: embySession)
        guard !remaining.contains(where: { $0.id == itemId }) else {
            throw ServerError.songDeleteFailed
        }
    }

    func renamePlaylist(playlistId: String, name: String, session embySession: ServerSession) async throws {
        let playlistName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !playlistName.isEmpty else { throw ServerError.invalidPlaylistName }

        let itemRequest = try makeRequest("Users/\(embySession.userId)/Items/\(playlistId)", session: embySession)
        let itemData = try await sendData(itemRequest)

        guard var item = try JSONSerialization.jsonObject(with: itemData) as? [String: Any] else {
            throw ServerError.invalidResponse
        }
        item["Name"] = playlistName
        item["SortName"] = playlistName

        var updateRequest = try makeRequest("Items/\(playlistId)", session: embySession, method: "POST")
        updateRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        updateRequest.httpBody = try JSONSerialization.data(withJSONObject: item)
        try await sendEmpty(updateRequest)
    }

    /// Library views barely change, but nearly every fetch starts by listing them (six times in a
    /// single sign-in before this). They're cached per user for a few minutes, and concurrent
    /// callers share one request.
    private func fetchViews(session embySession: ServerSession) async throws -> [EmbyLibraryView] {
        try await LibraryViewsCache.shared.views(for: viewsCacheKey(embySession)) {
            try await requestViews(session: embySession)
        }
    }

    private func viewsCacheKey(_ embySession: ServerSession) -> String {
        "\(embySession.serverURL.absoluteString)#\(embySession.userId)"
    }

    private static func isUnsupportedEndpoint(_ error: Error) -> Bool {
        switch error as? ServerError {
        case .server(let statusCode):
            return [400, 404, 405, 501].contains(statusCode)
        case .decoding:
            return true
        default:
            return false
        }
    }

    /// Drops cached library views so the next fetch asks the server again (explicit refresh).
    func invalidateCachedLibraryViews() async {
        await LibraryViewsCache.shared.invalidateAll()
    }

    private func requestViews(session embySession: ServerSession) async throws -> [EmbyLibraryView] {
        let request = try makeRequest("Users/\(embySession.userId)/Views", session: embySession, query: [
            URLQueryItem(name: "IncludeExternalContent", value: "false")
        ])
        let response: EmbyViewsResponse = try await send(request)
        return response.items
    }

    /// Audio in each of `views`, scoped to that library, found with the type filters first. Only a
    /// library whose collection type doesn't say what it holds (`hasGenericCollectionType`) goes on
    /// to the slow fallbacks for audio the filters miss: listing every item in it, then walking its
    /// folders. A typed library (music, books) without filtered matches has no audio; crawling an
    /// ebook-only "books" library cost over a thousand requests on every refresh. A library the
    /// fallbacks find empty is remembered, so later refreshes skip it.
    /// With `crawls` false the fallbacks don't run, and `skippedCrawl` says whether one was due.
    private func fetchAudio(
        in views: [EmbyLibraryView],
        includeItemTypes: String,
        crawls: Bool = true,
        session embySession: ServerSession
    ) async throws -> (items: [AudioItem], skippedCrawl: Bool) {
        let cacheKey = viewsCacheKey(embySession)
        let knownWithoutAudio = await LibraryViewsCache.shared.viewsWithoutAudio(for: cacheKey)
        var songs: [AudioItem] = []
        var skippedCrawl = false

        for view in views {
            let primary = try await fetchSongs(
                session: embySession,
                parentId: view.id,
                filterName: "IncludeItemTypes",
                filterValue: includeItemTypes
            )
            if !primary.isEmpty {
                songs.append(contentsOf: primary)
                continue
            }

            let mediaTypeMatches = try await fetchSongs(
                session: embySession,
                parentId: view.id,
                filterName: "MediaTypes",
                filterValue: "Audio"
            )
            if !mediaTypeMatches.isEmpty {
                songs.append(contentsOf: mediaTypeMatches)
                continue
            }

            guard view.hasGenericCollectionType, !knownWithoutAudio.contains(view.id) else { continue }
            guard crawls else {
                skippedCrawl = true
                continue
            }

            let visibleItems = try await fetchSongs(
                session: embySession,
                parentId: view.id,
                filterName: nil,
                filterValue: nil
            ).filter(\.isAudio)
            if !visibleItems.isEmpty {
                songs.append(contentsOf: visibleItems)
                continue
            }

            let walkedItems = try await fetchAudioByWalkingFolders(from: view.id, session: embySession)
            if walkedItems.isEmpty {
                await LibraryViewsCache.shared.markWithoutAudio(view.id, for: cacheKey)
            }
            songs.append(contentsOf: walkedItems)
        }

        return (uniqueSongs(songs), skippedCrawl)
    }

    private func fetchAudiobookEpisodes(
        from views: [EmbyLibraryView],
        session embySession: ServerSession
    ) async throws -> [AudioItem] {
        guard !views.isEmpty else { return [] }
        return try await fetchAudio(in: views, includeItemTypes: "Audio,AudioBook", session: embySession).items
    }

    /// The audiobook episodes for the first screen, which sign-in waits for, so without the slow
    /// crawl of untyped libraries. nil when a library still needs that crawl: the full refresh
    /// that follows sign-in does it, and a nil here keeps that refresh from reusing this result.
    private func fetchAudiobookEpisodesWithoutCrawling(
        from views: [EmbyLibraryView],
        session embySession: ServerSession
    ) async throws -> [AudioItem]? {
        guard !views.isEmpty else { return [] }
        let found = try await fetchAudio(
            in: views,
            includeItemTypes: "Audio,AudioBook",
            crawls: false,
            session: embySession
        )
        return found.skippedCrawl ? nil : found.items
    }

    /// Audio under `rootId`, found by listing it folder by folder, at most 12 levels deep. Up to
    /// four folders are listed at once: one after another, a large library took over a thousand
    /// requests in a row.
    private func fetchAudioByWalkingFolders(
        from rootId: String,
        session embySession: ServerSession
    ) async throws -> [AudioItem] {
        let maxDepth = 12
        let maxConcurrentRequests = 4
        var childrenByFolder: [String: [AudioItem]] = [:]
        var pending: [(id: String, depth: Int)] = [(id: rootId, depth: 0)]
        var nextPending = 0
        var queued: Set<String> = [rootId]

        try await withThrowingTaskGroup(of: (String, Int, [AudioItem]).self) { group in
            var running = 0
            repeat {
                while running < maxConcurrentRequests, nextPending < pending.count {
                    let folder = pending[nextPending]
                    nextPending += 1
                    running += 1
                    group.addTask {
                        let children = try await fetchDirectoryItems(parentId: folder.id, session: embySession)
                        return (folder.id, folder.depth, children)
                    }
                }
                guard let (folderId, depth, children) = try await group.next() else { break }
                running -= 1
                childrenByFolder[folderId] = children
                if depth + 1 < maxDepth {
                    for child in children where child.canContainAudio && queued.insert(child.id).inserted {
                        pending.append((id: child.id, depth: depth + 1))
                    }
                }
            } while running > 0 || nextPending < pending.count
        }

        // Put back in the order of a sequential depth-first walk, so an unchanged library comes
        // back in the same order however the requests finished.
        var songs: [AudioItem] = []
        var collected: Set<String> = []
        func collect(_ folderId: String) {
            guard collected.insert(folderId).inserted, let children = childrenByFolder[folderId] else { return }
            songs.append(contentsOf: children.filter(\.isAudio))
            for child in children where child.canContainAudio {
                collect(child.id)
            }
        }
        collect(rootId)
        return songs
    }

    private func fetchDirectoryItems(
        parentId: String,
        session embySession: ServerSession
    ) async throws -> [AudioItem] {
        try await paginate(pageSize: 200) { (startIndex, limit) -> EmbyItemsResponse in
            let request = try makeRequest("Users/\(embySession.userId)/Items", session: embySession, query: [
                URLQueryItem(name: "ParentId", value: parentId),
                URLQueryItem(name: "EnableImageTypes", value: "Primary,Backdrop,Thumb"),
                URLQueryItem(name: "ImageTypeLimit", value: "1"),
                URLQueryItem(name: "SortBy", value: "IsFolder,Filename"),
                URLQueryItem(name: "StartIndex", value: "\(startIndex)"),
                URLQueryItem(name: "Limit", value: "\(limit)"),
                URLQueryItem(name: "Fields", value: itemFields)
            ])
            return try await send(request)
        }
    }

    private func fetchSongs(
        session embySession: ServerSession,
        parentId: String?,
        filterName: String?,
        filterValue: String?
    ) async throws -> [AudioItem] {
        let pageLimit = 200
        let maxConcurrentPages = 4

        @Sendable func page(at startIndex: Int) async throws -> EmbyItemsResponse {
            try await fetchSongPage(
                session: embySession,
                parentId: parentId,
                filterName: filterName,
                filterValue: filterValue,
                startIndex: startIndex,
                limit: pageLimit,
                sortBy: "SortName",
                sortOrder: "Ascending"
            )
        }

        let firstPage = try await page(at: 0)
        var songs = firstPage.items
        guard firstPage.items.count == pageLimit else { return songs }

        guard let totalRecordCount = firstPage.totalRecordCount else {
            // No total reported: page sequentially until a short page.
            var startIndex = songs.count
            while true {
                let response = try await page(at: startIndex)
                songs.append(contentsOf: response.items)
                guard response.items.count == pageLimit else { break }
                startIndex += response.items.count
            }
            return songs
        }

        // The total is known, so fetch the remaining pages a few at a time instead of one after
        // another, then reassemble them in order.
        let remainingStarts = Array(stride(from: pageLimit, to: totalRecordCount, by: pageLimit))
        var pages: [Int: [AudioItem]] = [:]
        try await withThrowingTaskGroup(of: (Int, [AudioItem]).self) { group in
            var starts = remainingStarts.makeIterator()
            for _ in 0..<maxConcurrentPages {
                guard let start = starts.next() else { break }
                group.addTask {
                    let items = try await page(at: start).items
                    return (start, items)
                }
            }
            while let (start, items) = try await group.next() {
                pages[start] = items
                if let next = starts.next() {
                    group.addTask {
                        let items = try await page(at: next).items
                        return (next, items)
                    }
                }
            }
        }
        for start in remainingStarts {
            songs.append(contentsOf: pages[start] ?? [])
        }
        return songs
    }

    private func fetchSongSample(
        from views: [EmbyLibraryView],
        session embySession: ServerSession,
        sortBy: String,
        sortOrder: String,
        limit: Int
    ) async throws -> [AudioItem] {
        var songs: [AudioItem] = []
        var lastError: Error?
        let perViewLimit = max(limit, 1)

        for view in views {
            do {
                let response = try await fetchSongPage(
                    session: embySession,
                    parentId: view.id,
                    filterName: "IncludeItemTypes",
                    filterValue: "Audio",
                    startIndex: 0,
                    limit: perViewLimit,
                    sortBy: sortBy,
                    sortOrder: sortOrder
                )
                songs.append(contentsOf: response.items.filter { $0.isAudio && !$0.isAudiobookAudio })
            } catch {
                lastError = error
            }
        }

        if songs.isEmpty, let lastError {
            throw lastError
        }

        let unique = uniqueSongs(songs)
        return Array(sortSampleSongs(unique, sortBy: sortBy, sortOrder: sortOrder).prefix(limit))
    }

    private func fetchFavoriteSongs(parentId: String?, session embySession: ServerSession) async throws -> [AudioItem] {
        try await paginate(pageSize: 200) { (startIndex, limit) in
            try await fetchSongPage(
                session: embySession,
                parentId: parentId,
                filterName: "IncludeItemTypes",
                filterValue: "Audio",
                startIndex: startIndex,
                limit: limit,
                sortBy: "SortName",
                sortOrder: "Ascending",
                extraQueryItems: [
                    URLQueryItem(name: "Filters", value: "IsFavorite")
                ]
            )
        }
    }

    private func sortSampleSongs(
        _ songs: [AudioItem],
        sortBy: String,
        sortOrder: String
    ) -> [AudioItem] {
        let descending = sortOrder.localizedCaseInsensitiveCompare("Descending") == .orderedSame

        switch sortBy.lowercased() {
        case "datecreated":
            return songs.sorted {
                let left = $0.dateCreated ?? .distantPast
                let right = $1.dateCreated ?? .distantPast
                return descending ? left > right : left < right
            }
        case "playcount":
            return songs.sorted {
                let left = $0.userData?.playCount ?? 0
                let right = $1.userData?.playCount ?? 0
                if left != right {
                    return descending ? left > right : left < right
                }
                let leftDate = $0.userData?.lastPlayedDate ?? .distantPast
                let rightDate = $1.userData?.lastPlayedDate ?? .distantPast
                return descending ? leftDate > rightDate : leftDate < rightDate
            }
        default:
            return songs
        }
    }

    private func fetchSongPage(
        session embySession: ServerSession,
        searchTerm: String? = nil,
        parentId: String?,
        filterName: String?,
        filterValue: String?,
        startIndex: Int,
        limit: Int,
        sortBy: String,
        sortOrder: String,
        extraQueryItems: [URLQueryItem] = []
    ) async throws -> EmbyItemsResponse {
        var queryItems = [
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "Fields", value: itemFields),
            URLQueryItem(name: "SortBy", value: sortBy),
            URLQueryItem(name: "SortOrder", value: sortOrder),
            URLQueryItem(name: "StartIndex", value: "\(startIndex)"),
            URLQueryItem(name: "Limit", value: "\(limit)")
        ]
        if let filterName, let filterValue {
            queryItems.insert(URLQueryItem(name: filterName, value: filterValue), at: 0)
        }
        if let parentId {
            queryItems.append(URLQueryItem(name: "ParentId", value: parentId))
        }
        queryItems.append(contentsOf: extraQueryItems)
        if let searchTerm, !searchTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            queryItems.append(URLQueryItem(name: "SearchTerm", value: searchTerm))
        }

        let request = try makeRequest("Users/\(embySession.userId)/Items", session: embySession, query: queryItems)
        return try await send(request)
    }

    private func fetchPlaylistItems(session embySession: ServerSession) async throws -> [EmbyPlaylistItem] {
        try await paginate(pageSize: 100) { (startIndex, limit) -> EmbyPlaylistItemsResponse in
            let request = try makeRequest("Users/\(embySession.userId)/Items", session: embySession, query: [
                URLQueryItem(name: "Recursive", value: "true"),
                URLQueryItem(name: "IncludeItemTypes", value: "Playlist"),
                URLQueryItem(name: "Fields", value: "ChildCount,DateCreated,ImageTags"),
                URLQueryItem(name: "SortBy", value: "SortName"),
                URLQueryItem(name: "SortOrder", value: "Ascending"),
                URLQueryItem(name: "StartIndex", value: "\(startIndex)"),
                URLQueryItem(name: "Limit", value: "\(limit)")
            ])
            return try await send(request)
        }
    }

    private func fetchPlaylistSongsFromPlaylistEndpoint(
        playlistId: String,
        session embySession: ServerSession
    ) async throws -> [AudioItem] {
        let items = try await paginate(pageSize: 200) { (startIndex, limit) in
            try await fetchPlaylistSongPage(
                playlistId: playlistId,
                startIndex: startIndex,
                limit: limit,
                session: embySession
            )
        }
        return items.filter(\.isAudio)
    }

    private func fetchPlaylistSongPage(
        playlistId: String,
        startIndex: Int,
        limit: Int,
        session embySession: ServerSession
    ) async throws -> EmbyItemsResponse {
        let request = try makeRequest(
            "Playlists/\(playlistId)/Items",
            session: embySession,
            query: [
                URLQueryItem(name: "UserId", value: embySession.userId),
                URLQueryItem(name: "Fields", value: itemFields),
                URLQueryItem(name: "StartIndex", value: "\(startIndex)"),
                URLQueryItem(name: "Limit", value: "\(limit)")
            ],
            cachePolicy: .reloadIgnoringLocalCacheData
        )
        return try await send(request)
    }

    private func fetchPlaylistEntries(playlistId: String, session embySession: ServerSession) async throws -> [EmbyPlaylistEntry] {
        try await paginate(pageSize: 200) { (startIndex, limit) -> EmbyPlaylistEntriesResponse in
            let request = try makeRequest(
                "Playlists/\(playlistId)/Items",
                session: embySession,
                query: [
                    URLQueryItem(name: "UserId", value: embySession.userId),
                    URLQueryItem(name: "Fields", value: "\(itemFields),PlaylistItemId"),
                    URLQueryItem(name: "StartIndex", value: "\(startIndex)"),
                    URLQueryItem(name: "Limit", value: "\(limit)")
                ],
                cachePolicy: .reloadIgnoringLocalCacheData
            )
            return try await send(request)
        }
    }

    private func addPlaylistItems(playlistId: String, itemIds: [String], session embySession: ServerSession) async throws {
        for chunk in chunks(from: itemIds, size: 80) {
            let request = try makeRequest(
                "Playlists/\(playlistId)/Items",
                session: embySession,
                query: [
                    URLQueryItem(name: "UserId", value: embySession.userId),
                    URLQueryItem(name: "Ids", value: chunk.joined(separator: ","))
                ],
                method: "POST"
            )
            try await sendEmpty(request)
        }
    }

    private func removePlaylistItems(playlistId: String, entryIds: [String], session embySession: ServerSession) async throws {
        for chunk in chunks(from: entryIds, size: 80) {
            let request = try makeRequest(
                "Playlists/\(playlistId)/Items",
                session: embySession,
                query: [
                    URLQueryItem(name: "UserId", value: embySession.userId),
                    URLQueryItem(name: "EntryIds", value: chunk.joined(separator: ","))
                ],
                method: "DELETE"
            )
            try await sendEmpty(request)
        }
    }

    private func editableEntryIds(from entries: [EmbyPlaylistEntry]) throws -> [String] {
        let ids = entries.compactMap(\.playlistItemId)
        guard ids.count == entries.count else { throw ServerError.missingPlaylistItemIds }
        return ids
    }

    private func chunks(from values: [String], size: Int) -> [[String]] {
        guard size > 0, !values.isEmpty else { return [] }

        var result: [[String]] = []
        var startIndex = values.startIndex
        while startIndex < values.endIndex {
            let endIndex = values.index(startIndex, offsetBy: size, limitedBy: values.endIndex) ?? values.endIndex
            result.append(Array(values[startIndex..<endIndex]))
            startIndex = endIndex
        }
        return result
    }

    private func uniqueSongs(_ songs: [AudioItem]) -> [AudioItem] {
        var seen = Set<String>()
        return songs.filter { song in
            seen.insert(song.id).inserted
        }
    }

    /// Whether playing `item` under `maxBitrate` needs server transcoding. Files already at or
    /// below the limit stream as-is; files with an unknown bitrate are transcoded to be safe.
    func shouldTranscode(_ item: AudioItem, maxBitrate: Int) -> Bool {
        guard let sourceBitrate = item.sourceBitrate else { return true }
        return sourceBitrate > maxBitrate
    }

    /// The URLs to try for `item`, best first. With `transcodeBitrate`, Emby's HLS transcode comes
    /// first and the original file stays as a fallback should the transcode fail. With
    /// `localServerURL` (the server's own address on this network) the same URLs on that address
    /// come first, and the session's address follows should the local one stop answering.
    func playbackURLCandidates(
        for item: AudioItem,
        session embySession: ServerSession,
        playSessionId requestedPlaySessionId: String? = nil,
        transcodeBitrate: Int? = nil,
        localServerURL: URL? = nil
    ) -> [AuthenticatedURL] {
        let playSessionId = requestedPlaySessionId ?? UUID().uuidString
        let localSession = localServerURL.map { url in
            embySession.at(url)
        }

        var candidates: [AuthenticatedURL?] = []
        for server in [localSession, embySession].compactMap({ $0 }) {
            candidates.append(transcodeBitrate.flatMap { bitrate in
                transcodedAudioHLSURL(
                    for: item,
                    session: server,
                    playSessionId: playSessionId,
                    bitrate: bitrate
                )
            })
            candidates.append(directAudioStreamURL(
                for: item,
                session: server,
                playSessionId: playSessionId
            ))
            candidates.append(downloadURL(for: item, session: server))
        }

        var seen = Set<String>()
        return candidates.compactMap { $0 }.filter { seen.insert($0.url.absoluteString).inserted }
    }

    /// The server's own address on the current network, when it answers there; nil otherwise.
    /// The address that last answered for this account is asked first, so coming home takes one
    /// quick request. Otherwise get local addresses through the signed-in server, since Emby
    /// may omit them from anonymous responses. The probes compare server IDs without sending
    /// credentials to the reported addresses.
    func reachableLocalAddress(for embySession: ServerSession) async -> URL? {
        let memory = LocalServerAddressMemory(account: embySession.account)
        if let remembered = memory.load(),
           let answer = try? await serverInfo(at: remembered.address, timeout: 2),
           answer.id == remembered.serverId {
            return remembered.address
        }
        guard !Task.isCancelled else { return nil }

        var discovery = (try? await serverInfo(
            at: embySession.serverURL, accessToken: embySession.accessToken, timeout: 5
        ))?.localDiscovery
        if discovery == nil, !Task.isCancelled {
            discovery = (try? await serverInfo(at: embySession.serverURL, timeout: 3))?.localDiscovery
        }
        guard let discovery, !Task.isCancelled,
              let found = await firstAddress(answeringAs: discovery.serverId, among: discovery.addresses),
              !Task.isCancelled else { return nil }
        memory.save(serverId: discovery.serverId, address: found)
        return found
    }

    /// The first of `addresses` where the server with `serverId` answers. They're asked at once:
    /// one after another, each address that isn't on this network cost its full timeout.
    private func firstAddress(answeringAs serverId: String, among addresses: [URL]) async -> URL? {
        await withTaskGroup(of: URL?.self, returning: URL?.self) { group in
            for address in addresses {
                group.addTask {
                    let answer = try? await serverInfo(at: address, timeout: 2)
                    return answer?.id == serverId ? address : nil
                }
            }
            while let answer = await group.next() {
                if let answer {
                    group.cancelAll()
                    return answer
                }
            }
            return nil
        }
    }

    /// Whether the server still accepts the session's token, asked with one light signed-in
    /// request: the user's own record, which any signed-in user may read. False when the server
    /// turns the token down (expired, or signed out on the server), nil when it couldn't be
    /// reached or answered something else, which says nothing about the token.
    func isSessionAuthorized(_ embySession: ServerSession) async -> Bool? {
        do {
            var request = try makeRequest(
                "Users/\(embySession.userId)",
                session: embySession,
                cachePolicy: .reloadIgnoringLocalCacheData
            )
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 10
            _ = try await sendData(request)
            return true
        } catch ServerError.unauthorized {
            return false
        } catch ServerError.server(let statusCode) where statusCode == 403 {
            // Some servers answer a revoked token, or a disabled user, with 403. For the user's
            // own record nothing else would forbid it.
            return false
        } catch {
            return nil
        }
    }

    private func serverInfo(
        at server: URL, accessToken: String? = nil, timeout: TimeInterval
    ) async throws -> EmbyServerInfo {
        var request = try makeRequest(
            accessToken == nil ? "System/Info/Public" : "System/Info",
            server: server,
            accessToken: accessToken,
            cachePolicy: .reloadIgnoringLocalCacheData
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = timeout
        return try await send(request)
    }

    func originalAudioStreamURL(for item: AudioItem, session embySession: ServerSession) -> AuthenticatedURL? {
        directAudioStreamURL(
            for: item,
            session: embySession,
            playSessionId: UUID().uuidString
        )
    }

    func reportPlaybackStarted(
        item: AudioItem,
        session embySession: ServerSession,
        playSessionId: String,
        playMethod: PlaybackReportMethod,
        position: TimeInterval,
        isPaused: Bool = false
    ) async throws {
        try await sendPlaybackReport(
            path: "Sessions/Playing",
            item: item,
            session: embySession,
            playSessionId: playSessionId,
            playMethod: playMethod,
            position: position,
            isPaused: isPaused,
            includeStartFields: true
        )
    }

    func reportPlaybackProgress(
        item: AudioItem,
        session embySession: ServerSession,
        playSessionId: String,
        playMethod: PlaybackReportMethod,
        position: TimeInterval,
        isPaused: Bool
    ) async throws {
        try await sendPlaybackReport(
            path: "Sessions/Playing/Progress",
            item: item,
            session: embySession,
            playSessionId: playSessionId,
            playMethod: playMethod,
            position: position,
            isPaused: isPaused,
            includeStartFields: false
        )
    }

    func reportPlaybackStopped(
        item: AudioItem,
        session embySession: ServerSession,
        playSessionId: String,
        playMethod: PlaybackReportMethod,
        position: TimeInterval
    ) async throws {
        try await sendPlaybackReport(
            path: "Sessions/Playing/Stopped",
            item: item,
            session: embySession,
            playSessionId: playSessionId,
            playMethod: playMethod,
            position: position,
            isPaused: true,
            includeStartFields: false
        )
    }

    /// Ends the transcode running for `playSessionId` on this device, for a stream that was opened
    /// but won't be played (a next track prepared ahead and then dropped). Unlike a stopped report
    /// it leaves the play history alone: nothing was reported as playing.
    func stopTranscoding(playSessionId: String, session embySession: ServerSession) async throws {
        var request = try makeRequest(
            "Videos/ActiveEncodings",
            session: embySession,
            query: [
                URLQueryItem(name: "DeviceId", value: deviceId),
                URLQueryItem(name: "PlaySessionId", value: playSessionId)
            ],
            method: "DELETE"
        )
        request.timeoutInterval = 15
        try await sendEmpty(request)
    }

    private func directAudioStreamURL(
        for item: AudioItem,
        session embySession: ServerSession,
        playSessionId: String
    ) -> AuthenticatedURL? {
        var components = URLComponents(
            url: embySession.serverURL.appending(path: "Audio/\(item.id)/stream"),
            resolvingAgainstBaseURL: false
        )
        let queryItems = [
            URLQueryItem(name: "Static", value: "true"),
            URLQueryItem(name: "PlaySessionId", value: playSessionId)
        ]
        components?.queryItems = queryItems
        return components?.url.map { authenticatedURL($0, session: embySession) }
    }

    /// Emby's universal audio endpoint forced into an AAC HLS transcode at `bitrate`. AVPlayer
    /// handles the HLS playlist natively, including seeking, which Emby serves by restarting
    /// the transcode at the requested segment.
    private func transcodedAudioHLSURL(
        for item: AudioItem,
        session embySession: ServerSession,
        playSessionId: String,
        bitrate: Int
    ) -> AuthenticatedURL? {
        var components = URLComponents(
            url: embySession.serverURL.appending(path: "Audio/\(item.id)/universal"),
            resolvingAgainstBaseURL: false
        )
        var queryItems = [
            URLQueryItem(name: "UserId", value: embySession.userId),
            URLQueryItem(name: "DeviceId", value: deviceId),
            URLQueryItem(name: "PlaySessionId", value: playSessionId),
            URLQueryItem(name: "Static", value: "false"),
            URLQueryItem(name: "Container", value: "ts"),
            URLQueryItem(name: "TranscodingContainer", value: "ts"),
            URLQueryItem(name: "TranscodingProtocol", value: "hls"),
            URLQueryItem(name: "AudioCodec", value: "aac"),
            URLQueryItem(name: "AudioBitRate", value: "\(bitrate)"),
            URLQueryItem(name: "MaxAudioBitrate", value: "\(bitrate)"),
            URLQueryItem(name: "MaxStreamingBitrate", value: "\(bitrate)"),
            URLQueryItem(name: "EnableAutoStreamCopy", value: "false"),
            URLQueryItem(name: "EnableDirectPlay", value: "false"),
            URLQueryItem(name: "EnableDirectStream", value: "false"),
            // HLS segment requests are generated by Emby from this URL's query string, so the
            // token must travel in the URL as well as in the header.
            URLQueryItem(name: "api_key", value: embySession.accessToken)
        ]
        if let mediaSourceId = item.mediaSources?.first?.id, !mediaSourceId.isEmpty {
            queryItems.append(URLQueryItem(name: "MediaSourceId", value: mediaSourceId))
        }
        components?.queryItems = queryItems
        return components?.url.map { authenticatedURL($0, session: embySession) }
    }

    private func downloadURL(for item: AudioItem, session embySession: ServerSession) -> AuthenticatedURL? {
        let components = URLComponents(
            url: embySession.serverURL.appending(path: "Items/\(item.id)/Download"),
            resolvingAgainstBaseURL: false
        )
        return components?.url.map { authenticatedURL($0, session: embySession) }
    }

    private func sendPlaybackReport(
        path: String,
        item: AudioItem,
        session embySession: ServerSession,
        playSessionId: String,
        playMethod: PlaybackReportMethod,
        position: TimeInterval,
        isPaused: Bool,
        includeStartFields: Bool
    ) async throws {
        var request = try makeRequest(path, session: embySession, method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Reports are sent one at a time; one that hangs mustn't hold up those behind it for long.
        request.timeoutInterval = 15

        var body: [String: Any] = [
            "ItemId": item.id,
            "PlaySessionId": playSessionId,
            "PlayMethod": playMethod.rawValue,
            "PositionTicks": position.embyPositionTicks,
            "IsPaused": isPaused,
            "IsMuted": false,
            "VolumeLevel": 100
        ]
        if let mediaSourceId = item.mediaSources?.first?.id, !mediaSourceId.isEmpty {
            body["MediaSourceId"] = mediaSourceId
        }
        if includeStartFields {
            body["CanSeek"] = true
            body["QueueableMediaTypes"] = ["Audio"]
        }

        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        try await sendEmpty(request)
    }

    func imageURL(for item: AudioItem, session embySession: ServerSession, size: Int = 600) -> AuthenticatedURL? {
        if let netease = item.netease {
            return netease.artworkURL(size: size)
        }
        let imageItemId: String?
        let imageTag: String?
        if let tag = item.imageTags?["Primary"], !tag.isEmpty {
            imageItemId = item.id
            imageTag = tag
        } else if let primaryImageItemId = item.primaryImageItemId, !primaryImageItemId.isEmpty {
            imageItemId = primaryImageItemId
            imageTag = primaryImageItemId == item.albumId ? item.albumPrimaryImageTag : nil
        } else if let albumId = item.albumId,
                  !albumId.isEmpty,
                  item.albumPrimaryImageTag?.isEmpty == false {
            imageItemId = albumId
            imageTag = item.albumPrimaryImageTag
        } else {
            imageItemId = nil
            imageTag = nil
        }

        guard let imageItemId else { return nil }
        var components = URLComponents(
            url: embySession.serverURL.appending(path: "Items/\(imageItemId)/Images/Primary"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [
            URLQueryItem(name: "maxHeight", value: "\(size)"),
            URLQueryItem(name: "maxWidth", value: "\(size)"),
            URLQueryItem(name: "quality", value: "90")
        ]
        if let imageTag, !imageTag.isEmpty {
            components?.queryItems?.append(URLQueryItem(name: "Tag", value: imageTag))
        }
        return components?.url.map { url in
            let resource = authenticatedURL(url, session: embySession)
            return AuthenticatedURL(url: url, httpHeaders: resource.httpHeaders, artworkCacheScope: embySession.account.id)
        }
    }

    private func authenticatedURL(_ url: URL, session embySession: ServerSession) -> AuthenticatedURL {
        AuthenticatedURL(
            url: url,
            httpHeaders: [
                "X-Emby-Authorization": authorizationHeader(accessToken: embySession.accessToken)
            ]
        )
    }

    /// Every Emby API request is built here, with the auth header set. URLComponents leaves "+"
    /// in query values as is, and Emby decodes it as a space: searching "C++" looked for "C  "
    /// and a playlist named "Rock+Pop" was saved as "Rock Pop". So it's escaped explicitly.
    private func makeRequest(
        _ path: String,
        server: URL,
        accessToken: String?,
        query: [URLQueryItem] = [],
        method: String = "GET",
        cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy
    ) throws -> URLRequest {
        var components = URLComponents(url: server.appending(path: path), resolvingAgainstBaseURL: false)
        if !query.isEmpty {
            components?.queryItems = query
            let encodedQuery = components?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            components?.percentEncodedQuery = encodedQuery
        }
        guard let url = components?.url else { throw ServerError.invalidURL }

        var request = URLRequest(url: url, cachePolicy: cachePolicy)
        request.httpMethod = method
        request.setValue(authorizationHeader(accessToken: accessToken), forHTTPHeaderField: "X-Emby-Authorization")
        return request
    }

    private func makeRequest(
        _ path: String,
        session embySession: ServerSession,
        query: [URLQueryItem] = [],
        method: String = "GET",
        cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy
    ) throws -> URLRequest {
        try makeRequest(
            path,
            server: embySession.serverURL,
            accessToken: embySession.accessToken,
            query: query,
            method: method,
            cachePolicy: cachePolicy
        )
    }

    /// Pages through a StartIndex/Limit listing one page after another until a short page or
    /// the reported total, keeping the server's order.
    private func paginate<Page: EmbyPagedResponse>(
        pageSize: Int,
        fetchPage: (_ startIndex: Int, _ limit: Int) async throws -> Page
    ) async throws -> [Page.Item] {
        var items: [Page.Item] = []
        var startIndex = 0
        while true {
            let page = try await fetchPage(startIndex, pageSize)
            items.append(contentsOf: page.items)
            startIndex += page.items.count
            guard page.items.count >= pageSize,
                  page.totalRecordCount.map({ startIndex < $0 }) ?? true else { break }
        }
        return items
    }

    private func send<T: Decodable>(_ request: URLRequest) async throws -> T {
        let data = try await sendData(request)
        do {
            return try jsonDecoder.decode(T.self, from: data)
        } catch {
            throw ServerError.decoding(error.localizedDescription)
        }
    }

    private func sendData(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else { throw ServerError.invalidResponse }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw ServerError(statusCode: httpResponse.statusCode)
        }
        return data
    }

    private func sendEmpty(_ request: URLRequest) async throws {
        _ = try await sendData(request)
    }

    static func normalizedServerURL(_ rawServer: String) throws -> URL {
        var value = rawServer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.contains("://") {
            value = "https://\(value)"
        }
        guard var components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            throw ServerError.invalidURL
        }
        components.scheme = scheme
        components.host = host.lowercased()
        if components.path == "" {
            components.path = "/"
        }
        guard let url = components.url else { throw ServerError.invalidURL }
        return url
    }

    static func localNetworkAccessDenied(for url: URL) async -> Bool {
        guard let host = url.host?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")),
              let port = UInt16(exactly: url.port ?? (url.scheme == "https" ? 443 : 80)),
              let endpointPort = NWEndpoint.Port(rawValue: port) else { return false }

        let connection = NWConnection(host: NWEndpoint.Host(host), port: endpointPort, using: .tcp)
        let queue = DispatchQueue.global(qos: .utility)
        // Diagnose the same endpoint after a failed login. The probe only opens a TCP connection.
        let result = AsyncStream<Bool> { continuation in
            continuation.onTermination = { _ in connection.cancel() }
            connection.stateUpdateHandler = { [weak connection] state in
                switch state {
                case .waiting where connection?.currentPath?.unsatisfiedReason == .localNetworkDenied:
                    continuation.yield(true)
                    continuation.finish()
                case .ready, .failed, .cancelled:
                    continuation.finish()
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 0.75) { continuation.finish() }
        }
        for await denied in result { return denied }
        return false
    }

    private var deviceId: String {
        if let existing = UserDefaults.standard.string(forKey: deviceIdKey) {
            return existing
        }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: deviceIdKey)
        return id
    }

    private func authorizationHeader(accessToken: String?) -> String {
        var parts = [
            #"MediaBrowser Client="PrivSong""#,
            #"Device="iPhone""#,
            #"DeviceId="\#(deviceId)""#,
            #"Version="1.0.0""#
        ]
        if let accessToken {
            parts.append(#"Token="\#(accessToken)""#)
        }
        return parts.joined(separator: ", ")
    }
}

/// One page of an Emby item listing; see `EmbyClient.paginate(pageSize:fetchPage:)`.
private protocol EmbyPagedResponse {
    associatedtype Item
    var items: [Item] { get }
    var totalRecordCount: Int? { get }
}

extension EmbyItemsResponse: EmbyPagedResponse {}
extension EmbyPlaylistItemsResponse: EmbyPagedResponse {}

private struct EmbyPlaylistEntriesResponse: Decodable, EmbyPagedResponse {
    let items: [EmbyPlaylistEntry]
    let totalRecordCount: Int?

    enum CodingKeys: String, CodingKey {
        case items = "Items"
        case totalRecordCount = "TotalRecordCount"
    }
}

private struct EmbyPlaylistEntry: Decodable {
    let itemId: String
    let playlistItemId: String?

    enum CodingKeys: String, CodingKey {
        case itemId = "Id"
        case playlistItemId = "PlaylistItemId"
    }
}

private actor LibraryViewsCache {
    static let shared = LibraryViewsCache()

    private let lifetime: TimeInterval = 300
    private var entries: [String: (views: [EmbyLibraryView], fetchedAt: Date)] = [:]
    private var inFlight: [String: Task<[EmbyLibraryView], Error>] = [:]
    /// View ids, per user, of libraries the fallback crawl found without audio. Kept through
    /// `invalidateAll()`: every explicit refresh calls it, and would otherwise crawl them again.
    private var audiolessViewIds: [String: Set<String>] = [:]

    func views(
        for key: String,
        fetch: @escaping @Sendable () async throws -> [EmbyLibraryView]
    ) async throws -> [EmbyLibraryView] {
        if let entry = entries[key], Date().timeIntervalSince(entry.fetchedAt) < lifetime {
            return entry.views
        }
        if let pending = inFlight[key] {
            return try await pending.value
        }

        let task = Task { try await fetch() }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        let views = try await task.value
        entries[key] = (views, Date())
        return views
    }

    func invalidateAll() {
        entries.removeAll()
    }

    func viewsWithoutAudio(for key: String) -> Set<String> {
        audiolessViewIds[key] ?? []
    }

    func markWithoutAudio(_ viewId: String, for key: String) {
        audiolessViewIds[key, default: []].insert(viewId)
    }
}

/// The local address the server last answered at, per account, so the next check on the home
/// network starts there.
private struct LocalServerAddressMemory {
    private let key: String

    init(account: AccountStorage) {
        key = "LocalServerAddress.\(account.id)"
    }

    func load() -> (serverId: String, address: URL)? {
        guard let stored = UserDefaults.standard.dictionary(forKey: key) as? [String: String],
              let serverId = stored["serverId"], !serverId.isEmpty,
              let address = stored["address"].flatMap({ URL(string: $0) }) else { return nil }
        return (serverId, address)
    }

    func save(serverId: String, address: URL) {
        UserDefaults.standard.set(["serverId": serverId, "address": address.absoluteString], forKey: key)
    }
}

private actor PlaylistReplacementGate {
    static let shared = PlaylistReplacementGate()
    private var active: Set<String> = []

    func run(key: String, operation: @Sendable () async throws -> Void) async throws {
        guard active.insert(key).inserted else { throw ServerError.playlistBusy }
        defer { active.remove(key) }
        try await operation()
    }
}

enum ServerError: LocalizedError {
    case invalidURL
    case invalidResponse
    /// The server turned the session's token down (HTTP 401): it expired, or the session was
    /// signed out on the server. Signing in again is the only way on.
    case unauthorized
    /// Sign-in was turned down: wrong name or password.
    case invalidCredentials
    case server(statusCode: Int)
    case decoding(String)
    case noPlayableLibrary([String])
    case invalidPlaylistName
    case missingPlaylistItemIds
    case playlistDeleteFailed
    case playlistBusy
    case playlistContentsMismatch
    case incompletePlaylist(id: String, reason: String)
    case playlistReplacementFailed(reason: String, restored: Bool)
    case songDeleteFailed
    /// The server understood the request and turned it down.
    case rejected(String)

    /// The error for a response with a status outside 2xx. 403 stays a plain server error: Emby
    /// also answers it for things this user may not do, such as deleting.
    init(statusCode: Int) {
        self = statusCode == 401 ? .unauthorized : .server(statusCode: statusCode)
    }

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "服务器地址无效。"
        case .invalidResponse:
            return "服务器响应无效。"
        case .unauthorized:
            return "登录已过期，请重新登录。"
        case .invalidCredentials:
            return "用户名或密码错误。"
        case .server(let statusCode):
            return "服务器请求失败，状态码 \(statusCode)。"
        case .decoding(let message):
            return "服务器返回的数据无法解析：\(message)"
        case .noPlayableLibrary(let libraries):
            if libraries.isEmpty {
                return "当前 Emby 用户没有可见媒体库。"
            }
            return "当前 Emby 用户没有可见音乐或有声书库。可见媒体库：\(libraries.joined(separator: ", "))。"
        case .invalidPlaylistName:
            return "歌单名称不能为空。"
        case .missingPlaylistItemIds:
            return "服务器未返回可编辑的歌单条目标识，无法编辑该歌单。"
        case .playlistDeleteFailed:
            return "Emby 已响应删除请求，但歌单仍然存在，请检查当前用户是否有删除该歌单的权限。"
        case .playlistBusy:
            return "此歌单正在更新，请稍后再试。"
        case .playlistContentsMismatch:
            return "服务器返回的歌单曲目或顺序与保存内容不一致。"
        case let .incompletePlaylist(_, reason):
            return "歌单已创建，部分歌曲尚未确认写入。请重试以继续。\(reason)"
        case let .playlistReplacementFailed(reason, restored):
            return restored
                ? "覆盖失败，已核对原歌单曲目和顺序均已恢复。\n\(reason)"
                : "覆盖失败，无法确认原歌单已恢复。请检查服务器上的歌单内容。\n\(reason)"
        case .songDeleteFailed:
            return "Emby 已响应删除请求，但歌曲仍然存在，请检查当前用户是否有删除媒体的权限。"
        case .rejected(let message):
            return message
        }
    }
}

enum PlaybackReportMethod: String, Sendable {
    case directStream = "DirectStream"
    case transcode = "Transcode"
}

private extension TimeInterval {
    var embyPositionTicks: Int64 {
        guard isFinite, self > 0 else { return 0 }
        return Int64((self * 10_000_000).rounded())
    }
}
