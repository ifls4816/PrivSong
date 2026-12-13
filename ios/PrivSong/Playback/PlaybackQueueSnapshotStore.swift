import Foundation

/// Whether the account's library snapshot holds an item, by ID. A saved queue lists those by ID
/// and looks them up in the library snapshot when it's read back (`PlaybackQueueSnapshotStore`).
typealias QueueLibraryFilter = @Sendable (String) -> Bool

struct PlaybackQueueSnapshot: Codable, Sendable {
    /// The format the queue was read from. One older than `PlaybackQueueSnapshotStore.currentVersion`
    /// is written again in the current format by the next save.
    let version: Int
    let savedAt: Date
    let queue: [EmbyAudioItem]
    let queueBeforeShuffle: [EmbyAudioItem]?
    let currentSongID: String?
    let currentQueueIndex: Int?
    let queueRevision: UUID?
    /// Where the current song was when last saved. Optional so older snapshots still decode.
    let currentPosition: TimeInterval?
    let isShuffleEnabled: Bool
    let repeatMode: RepeatMode
}

/// Persists the play queue as two files so a track change doesn't rewrite the whole queue:
/// - `playback-queue.json`: the songs, written only when their order changes. Songs the library
///   snapshot holds are listed by ID and looked up there when read, so a whole-library queue is
///   a list of IDs rather than every song over again; only the rest (NetEase songs, songs the
///   library doesn't have yet) are kept whole. Versions 2 and 3, every song whole, are still
///   read; the next save writes them as version 4.
/// - `playback-state.json`: the current song (whole, so it can play at launch before the queue
///   is read), position, shuffle and repeat. Tiny; written often.
/// Reads the old single-file `playback-queue-snapshot.json` once for migration.
struct PlaybackQueueSnapshotStore: Sendable {
    let directory: URL
    /// Version 4 lists the library's songs by ID.
    static let currentVersion = 4
    private static let queueFileName = "playback-queue.json"
    private static let stateFileName = "playback-state.json"
    private static let legacyFileName = "playback-queue-snapshot.json"
    static let fileNames = [queueFileName, stateFileName, legacyFileName]

    private struct QueueFile: Codable {
        let version: Int
        /// Versions 2 and 3: every song whole.
        var queue: [EmbyAudioItem]?
        var queueBeforeShuffle: [EmbyAudioItem]?
        /// Version 4: the songs by ID, in order.
        var songIds: [String]?
        var songIdsBeforeShuffle: [String]?
        /// Version 4: the songs the library snapshot doesn't hold, whole, each once.
        var items: [EmbyAudioItem]?
        let checkpoint: State?

        /// Version 2, or a later one with the revision that tells whether the state file goes with it.
        var isReadable: Bool {
            switch version {
            case 2: queue != nil
            case 3: queue != nil && checkpoint?.queueRevision != nil
            case 4: songIds != nil && checkpoint?.queueRevision != nil
            default: false
            }
        }
    }

    struct State: Codable, Sendable {
        let queueRevision: UUID?
        var savedAt = Date()
        let currentSongID: String?
        let currentQueueIndex: Int?
        let currentPosition: TimeInterval?
        let isShuffleEnabled: Bool
        let repeatMode: RepeatMode
        /// The current song whole: playable at launch before the queue is read, and kept should
        /// the library snapshot no longer have it. Missing from states saved before.
        var currentSong: EmbyAudioItem?
    }

    func load() -> PlaybackQueueSnapshot? {
        let decoder = Self.makeDecoder()

        if let queueData = try? Data(contentsOf: url(Self.queueFileName)),
           let queueFile = try? decoder.decode(QueueFile.self, from: queueData),
           queueFile.isReadable {
            let latest = loadState()
            let state = latest?.queueRevision == queueFile.checkpoint?.queueRevision
                ? latest ?? queueFile.checkpoint
                : queueFile.checkpoint
            let songs: ResolvedSongs
            if queueFile.songIds != nil {
                songs = resolvedSongs(of: queueFile, state: state)
            } else {
                songs = (queueFile.queue ?? [], queueFile.queueBeforeShuffle, state?.currentQueueIndex)
            }
            return PlaybackQueueSnapshot(
                version: queueFile.version,
                savedAt: state?.savedAt ?? Date(),
                queue: songs.queue,
                queueBeforeShuffle: songs.beforeShuffle,
                currentSongID: state?.currentSongID,
                currentQueueIndex: songs.currentIndex,
                queueRevision: queueFile.checkpoint?.queueRevision,
                currentPosition: state?.currentPosition,
                isShuffleEnabled: state?.isShuffleEnabled ?? false,
                repeatMode: state?.repeatMode ?? RepeatMode.none
            )
        }

        guard let legacyData = try? Data(contentsOf: url(Self.legacyFileName)),
              let legacy = try? decoder.decode(PlaybackQueueSnapshot.self, from: legacyData),
              legacy.version == 1 else {
            return nil
        }
        return legacy
    }

    /// The state file alone. At launch it's read before the queue: its current song can play
    /// while the queue, and the library snapshot its songs are looked up in, are still being read.
    func loadState() -> State? {
        guard let data = try? Data(contentsOf: url(Self.stateFileName)) else { return nil }
        return try? Self.makeDecoder().decode(State.self, from: data)
    }

    private typealias ResolvedSongs = (queue: [EmbyAudioItem], beforeShuffle: [EmbyAudioItem]?, currentIndex: Int?)

    /// The songs of a version 4 file: those saved whole, the rest looked up in the library
    /// snapshot. A song the library no longer has is left out, unless it's the current one, which
    /// the state keeps whole. `currentIndex` is the state's index, moved for the songs left out.
    private func resolvedSongs(of file: QueueFile, state: State?) -> ResolvedSongs {
        let songIds = file.songIds ?? []
        var saved: [String: EmbyAudioItem] = [:]
        let savedWhole = (file.items ?? []) + [state?.currentSong, file.checkpoint?.currentSong].compactMap { $0 }
        for item in savedWhole where saved[item.id] == nil {
            saved[item.id] = item
        }
        // The library snapshot is large: it's read only when some song isn't saved whole. Its
        // copy of a song is the fresher one.
        let needsLibrary = songIds.contains { saved[$0] == nil }
            || file.songIdsBeforeShuffle?.contains { saved[$0] == nil } == true
        let library = needsLibrary ? libraryItems() : [:]
        func lookUp(_ id: String) -> EmbyAudioItem? {
            library[id] ?? saved[id]
        }

        var queue: [EmbyAudioItem] = []
        queue.reserveCapacity(songIds.count)
        var currentIndex: Int?
        for (offset, id) in songIds.enumerated() {
            guard let song = lookUp(id) else { continue }
            if offset == state?.currentQueueIndex {
                currentIndex = queue.count
            }
            queue.append(song)
        }
        return (queue, file.songIdsBeforeShuffle?.compactMap(lookUp), currentIndex)
    }

    /// Every item the account's library snapshot holds, by ID.
    private func libraryItems() -> [String: EmbyAudioItem] {
        guard let library = LibrarySnapshotStore(directory: directory).load() else { return [:] }
        var items: [String: EmbyAudioItem] = [:]
        let lists = [library.songs, library.audiobookEpisodes, library.mostPlayedSongs ?? []]
            + library.playlists.map(\.songs)
        for list in lists {
            for item in list where items[item.id] == nil {
                items[item.id] = item
            }
        }
        return items
    }

    /// Writes the queue file. Songs `isLibraryItem` says the library snapshot holds are listed by
    /// ID only; the rest are saved whole, each once. Returns whether the file was written.
    func saveQueue(
        queue: [EmbyAudioItem],
        queueBeforeShuffle: [EmbyAudioItem]?,
        checkpoint: State,
        isLibraryItem: QueueLibraryFilter? = nil
    ) -> Bool {
        var wholeIds = Set<String>()
        var items: [EmbyAudioItem] = []
        for song in [queue, queueBeforeShuffle ?? []].joined() {
            // NetEase songs are never in the Emby library.
            if song.netease == nil, isLibraryItem?(song.id) == true { continue }
            if wholeIds.insert(song.id).inserted {
                items.append(song)
            }
        }
        // A matching checkpoint is part of the atomic queue write. It remains usable if
        // the app stops before the small state file is written.
        let value = QueueFile(
            version: Self.currentVersion,
            songIds: queue.map(\.id),
            songIdsBeforeShuffle: queueBeforeShuffle?.map(\.id),
            items: items,
            checkpoint: checkpoint
        )
        guard write(value, to: Self.queueFileName) else { return false }
        try? FileManager.default.removeItem(at: url(Self.legacyFileName))
        return true
    }

    func saveState(_ state: State) {
        _ = write(state, to: Self.stateFileName)
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    func clear() {
        for name in Self.fileNames {
            try? FileManager.default.removeItem(at: url(name))
        }
    }

    private func write<Value: Encodable>(_ value: Value, to fileName: String) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try encoder.encode(value)
            try data.write(to: url(fileName), options: [.atomic])
            return true
        } catch {
            print("[PlaybackQueueSnapshotStore] Failed to save \(fileName): \(error.localizedDescription)")
            return false
        }
    }

    private func url(_ fileName: String) -> URL {
        directory.appendingPathComponent(fileName)
    }
}
