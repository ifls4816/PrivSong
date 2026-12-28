import Foundation
import os

/// Serializes snapshot writes, deletes and account folder moves off the main thread while keeping
/// them in order.
let accountPersistenceQueue = DispatchQueue(label: "PrivSong.persistence", qos: .utility)

// MARK: - Versioned JSON files

/// A payload kept in a `VersionedJSONFile`. It names its format version, so a file from an
/// earlier version can be told apart, and read or ignored.
protocol VersionedPayload: Decodable {
    var version: Int { get }
}

/// One JSON file holding a versioned payload, written atomically. Every snapshot this app keeps
/// per account goes through here, so they share one date format and one way to load, save and
/// clear.
struct VersionedJSONFile: Sendable {
    let url: URL

    init(directory: URL, name: String) {
        url = directory.appendingPathComponent(name)
    }

    var exists: Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    /// The payload, or nil when the file is missing, unreadable, or of a version outside `versions`.
    func load<Payload: VersionedPayload>(_ type: Payload.Type, versions: ClosedRange<Int>) -> Payload? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            let payload = try SnapshotDateCoding.makeDecoder().decode(Payload.self, from: data)
            return versions.contains(payload.version) ? payload : nil
        } catch {
            print("[VersionedJSONFile] Failed to read \(url.lastPathComponent): \(error.localizedDescription)")
            return nil
        }
    }

    /// Returns whether the file was written.
    @discardableResult
    func save<Payload: Encodable>(_ payload: Payload) -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try SnapshotDateCoding.makeEncoder().encode(payload)
            try data.write(to: url, options: [.atomic])
            return true
        } catch {
            print("[VersionedJSONFile] Failed to save \(url.lastPathComponent): \(error.localizedDescription)")
            return false
        }
    }

    func clear() {
        try? FileManager.default.removeItem(at: url)
    }
}

// MARK: - Library snapshot

/// The library as cached between launches (see `LibrarySnapshotStore`).
struct LibrarySnapshot: Sendable {
    let savedAt: Date
    let songs: [AudioItem]
    let playlists: [MusicPlaylist]
    let audiobookEpisodes: [AudioItem]
    /// 最常播放. Nil when read from a snapshot written before it was saved here.
    let mostPlayedSongs: [AudioItem]?
}

/// The library cache of one account, in two files: the items (songs and audiobook episodes,
/// several MB for a large library), rewritten only when they changed, and a small file with the
/// playlists, 最常播放 and the save date, rewritten on every edit. Renaming a playlist used to
/// re-encode the whole library.
///
/// `library-snapshot.json`, the single file of versions 2 and 3, is still read until the first save.
struct LibrarySnapshotStore: Sendable {
    /// The single-file snapshot of versions 2 and 3; also the name of the pre-account legacy file.
    static let fileName = "library-snapshot.json"
    static let itemsFileName = "library-items.json"
    static let metadataFileName = "library-metadata.json"
    /// Version 4 splits the snapshot into the items and metadata files.
    private static let version = 4

    let directory: URL

    func load() -> LibrarySnapshot? {
        let current = Self.version...Self.version
        if let items = itemsFile.load(StoredLibraryItems.self, versions: current),
           let metadata = metadataFile.load(StoredLibraryMetadata.self, versions: current) {
            return metadata.snapshot(items: items)
        }
        return legacyFile.load(StoredLibrarySnapshot.self, versions: 2...3)?.snapshot
    }

    /// Writes the metadata file, and the items file when `includingItems` is set or it doesn't
    /// exist yet. Leave `includingItems` off only when the songs and audiobook episodes are the
    /// ones last saved: the metadata lists playlist songs by ID against them.
    func save(_ snapshot: LibrarySnapshot, includingItems: Bool = true) {
        if includingItems || !itemsFile.exists {
            guard itemsFile.save(StoredLibraryItems(snapshot, version: Self.version)) else { return }
        }
        guard metadataFile.save(StoredLibraryMetadata(snapshot, version: Self.version)) else { return }
        // Superseded by the two files.
        legacyFile.clear()
    }

    func clear() {
        for file in [legacyFile, itemsFile, metadataFile] {
            file.clear()
        }
    }

    private var legacyFile: VersionedJSONFile { VersionedJSONFile(directory: directory, name: Self.fileName) }
    private var itemsFile: VersionedJSONFile { VersionedJSONFile(directory: directory, name: Self.itemsFileName) }
    private var metadataFile: VersionedJSONFile { VersionedJSONFile(directory: directory, name: Self.metadataFileName) }
}

/// A playlist with its songs by ID, as the metadata file and version 3 store it.
private struct StoredPlaylist: Codable {
    let id: String
    let name: String
    let description: String
    let songIds: [String]
    let songCount: Int?

    init(_ playlist: MusicPlaylist) {
        id = playlist.id
        name = playlist.name
        description = playlist.description
        songIds = playlist.songs.map(\.id)
        songCount = playlist.songCount
    }

    func resolved(_ itemsById: [String: AudioItem]) -> MusicPlaylist {
        MusicPlaylist(
            id: id,
            name: name,
            description: description,
            songs: songIds.compactMap { itemsById[$0] },
            songCount: songCount
        )
    }
}

/// The items file (version 4): songs and audiobook episodes.
private struct StoredLibraryItems: VersionedPayload, Codable {
    let version: Int
    let songs: [AudioItem]
    let audiobookEpisodes: [AudioItem]

    init(_ snapshot: LibrarySnapshot, version: Int) {
        self.version = version
        songs = snapshot.songs
        audiobookEpisodes = snapshot.audiobookEpisodes
    }
}

/// The metadata file (version 4). Playlists and 最常播放 list their songs by ID; items that
/// aren't in the items file (an audiobook in a playlist, say) are stored once in `otherItems`.
/// Generated playlists are derived from the songs and aren't stored.
private struct StoredLibraryMetadata: VersionedPayload, Codable {
    let version: Int
    let savedAt: Date
    let playlists: [StoredPlaylist]
    let mostPlayedSongIds: [String]?
    let otherItems: [AudioItem]

    init(_ snapshot: LibrarySnapshot, version: Int) {
        let serverPlaylists = snapshot.playlists.filter(\.isServerEditable)
        var storedIds = Set(snapshot.songs.map(\.id)).union(snapshot.audiobookEpisodes.map(\.id))
        var otherItems: [AudioItem] = []
        let listedSongs = serverPlaylists.flatMap(\.songs) + (snapshot.mostPlayedSongs ?? [])
        for song in listedSongs where storedIds.insert(song.id).inserted {
            otherItems.append(song)
        }
        self.version = version
        savedAt = snapshot.savedAt
        playlists = serverPlaylists.map { StoredPlaylist($0) }
        mostPlayedSongIds = snapshot.mostPlayedSongs?.map(\.id)
        self.otherItems = otherItems
    }

    func snapshot(items: StoredLibraryItems) -> LibrarySnapshot {
        let itemsById = indexedItems([items.songs, items.audiobookEpisodes, otherItems])
        return LibrarySnapshot(
            savedAt: savedAt,
            songs: items.songs,
            playlists: playlists.map { $0.resolved(itemsById) },
            audiobookEpisodes: items.audiobookEpisodes,
            mostPlayedSongs: mostPlayedSongIds?.compactMap { itemsById[$0] }
        )
    }
}

/// The single-file snapshot of versions 2 and 3, read only. Version 3 lists playlist songs by
/// ID like the metadata file; version 2 embedded every playlist's songs in `playlists`.
private struct StoredLibrarySnapshot: VersionedPayload, Decodable {
    let version: Int
    let savedAt: Date
    let songs: [AudioItem]
    let audiobookEpisodes: [AudioItem]
    /// Version 2 only.
    let playlists: [MusicPlaylist]?
    /// The fields below are version 3 on.
    let playlistEntries: [StoredPlaylist]?
    let mostPlayedSongIds: [String]?
    let otherItems: [AudioItem]?

    var snapshot: LibrarySnapshot {
        let itemsById = indexedItems([songs, audiobookEpisodes, otherItems ?? []])
        return LibrarySnapshot(
            savedAt: savedAt,
            songs: songs,
            playlists: playlistEntries?.map { $0.resolved(itemsById) } ?? playlists ?? [],
            audiobookEpisodes: audiobookEpisodes,
            mostPlayedSongs: mostPlayedSongIds?.compactMap { itemsById[$0] }
        )
    }
}

/// Items by ID, the first of each ID winning.
private func indexedItems(_ lists: [[AudioItem]]) -> [String: AudioItem] {
    var itemsById: [String: AudioItem] = [:]
    for items in lists {
        for item in items where itemsById[item.id] == nil {
            itemsById[item.id] = item
        }
    }
    return itemsById
}

/// Coalesces library snapshot writes. A save supersedes the writes for the same account still
/// waiting on `accountPersistenceQueue`, so a burst of saves writes the latest state once; a
/// superseded save that needed the items file passes that on to the one that replaces it.
/// Writes stay on that queue, so they keep their order relative to clearing the account.
private final class LibrarySnapshotWriter: Sendable {
    private struct Pending: Sendable {
        var request: Int
        var includesItems: Bool
    }

    private let pending = OSAllocatedUnfairLock<[URL: Pending]>(initialState: [:])

    func save(_ snapshot: LibrarySnapshot, includingItems: Bool, to store: LibrarySnapshotStore) {
        let directory = store.directory
        let request = pending.withLock { pending in
            var entry = pending[directory] ?? Pending(request: 0, includesItems: false)
            entry.request &+= 1
            entry.includesItems = entry.includesItems || includingItems
            pending[directory] = entry
            return entry.request
        }
        accountPersistenceQueue.async {
            let includesItems: Bool? = self.pending.withLock { pending in
                guard let entry = pending[directory], entry.request == request else { return nil }
                pending[directory] = nil
                return entry.includesItems
            }
            guard let includesItems else { return }
            store.save(snapshot, includingItems: includesItems)
        }
    }
}

private let librarySnapshotWriter = LibrarySnapshotWriter()

// MARK: - Home snapshot

/// The first screen's content, cached until the library has loaded in full.
struct InitialHomeContentSnapshot: VersionedPayload, Codable, Sendable {
    let version: Int
    let savedAt: Date
    let content: InitialHomeContent
}

struct InitialHomeContentSnapshotStore: Sendable {
    static let fileName = "initial-home-snapshot.json"
    private static let version = 2

    let directory: URL

    func load() -> InitialHomeContentSnapshot? {
        file.load(InitialHomeContentSnapshot.self, versions: Self.version...Self.version)
    }

    func save(_ content: InitialHomeContent) {
        file.save(InitialHomeContentSnapshot(version: Self.version, savedAt: Date(), content: content))
    }

    func clear() {
        file.clear()
    }

    private var file: VersionedJSONFile { VersionedJSONFile(directory: directory, name: Self.fileName) }
}

// MARK: - Audiobook progress

struct AudiobookProgressStore: Sendable {
    static let fileName = "audiobook-progress.json"
    private static let version = 1

    let directory: URL

    private struct Snapshot: VersionedPayload, Codable {
        let version: Int
        let progress: [String: AudiobookPlaybackProgress]
    }

    func load() -> [String: AudiobookPlaybackProgress] {
        if let saved = file.load(Snapshot.self, versions: Self.version...Self.version) { return saved.progress }
        #if os(tvOS)
        return UserDefaults.standard.data(forKey: copyKey)
            .flatMap { try? SnapshotDateCoding.makeDecoder().decode(Snapshot.self, from: $0) }?.progress ?? [:]
        #else
        return [:]
        #endif
    }

    func save(_ progress: [String: AudiobookPlaybackProgress]) {
        let snapshot = Snapshot(version: Self.version, progress: progress)
        file.save(snapshot)
        #if os(tvOS)
        // tvOS may empty the folder the file is in. An app gets 500 KB of defaults there, which
        // the settings need too, so a very long history stays in the file only.
        if let data = try? SnapshotDateCoding.makeEncoder().encode(snapshot), data.count < 100_000 {
            UserDefaults.standard.set(data, forKey: copyKey)
        }
        #endif
    }

    func clear() {
        file.clear()
        #if os(tvOS)
        UserDefaults.standard.removeObject(forKey: copyKey)
        #endif
    }

    #if os(tvOS)
    private var copyKey: String { "AudiobookProgress.\(directory.lastPathComponent)" }
    #endif

    private var file: VersionedJSONFile { VersionedJSONFile(directory: directory, name: Self.fileName) }
}

// MARK: - One account's content

/// What an account has cached on this device, as read at launch or sign-in.
struct CachedAccountContent: Sendable {
    let library: LibrarySnapshot?
    let home: InitialHomeContentSnapshot?
    let audiobookProgress: [String: AudiobookPlaybackProgress]
}

/// The library snapshot, the home snapshot and the audiobook progress of one account, all read
/// and written in order on `accountPersistenceQueue`.
struct AccountContentPersistence: Sendable {
    /// The files kept in the data folder itself before storage was per account.
    static let legacyFileNames = [
        LibrarySnapshotStore.fileName,
        InitialHomeContentSnapshotStore.fileName,
        AudiobookProgressStore.fileName
    ]

    let directory: URL

    var library: LibrarySnapshotStore { LibrarySnapshotStore(directory: directory) }
    var home: InitialHomeContentSnapshotStore { InitialHomeContentSnapshotStore(directory: directory) }
    var progress: AudiobookProgressStore { AudiobookProgressStore(directory: directory) }

    /// Reads everything, after any write still queued. With `legacyRoot`, the pre-account files
    /// there are moved in first.
    func load(migratingLegacyFilesFrom legacyRoot: URL?) async -> CachedAccountContent {
        await withCheckedContinuation { continuation in
            accountPersistenceQueue.async {
                if let legacyRoot {
                    AccountStorage.moveFiles(Self.legacyFileNames, from: legacyRoot, to: directory)
                }
                continuation.resume(returning: CachedAccountContent(
                    library: library.load(),
                    home: home.load(),
                    audiobookProgress: progress.load()
                ))
            }
        }
    }

    /// Queues a coalesced write of the library snapshot (see `LibrarySnapshotStore.save`).
    func saveLibrary(_ snapshot: LibrarySnapshot, includingItems: Bool) {
        librarySnapshotWriter.save(snapshot, includingItems: includingItems, to: library)
    }

    func saveHomeContent(_ content: InitialHomeContent) {
        let store = home
        accountPersistenceQueue.async {
            store.save(content)
        }
    }

    func saveAudiobookProgress(_ progress: [String: AudiobookPlaybackProgress]) {
        let store = self.progress
        accountPersistenceQueue.async {
            store.save(progress)
        }
    }

    // Only regenerable files. Progress and queue files share this directory.
    func cacheBytes(clear: Bool) async throws -> Int64 {
        try await withCheckedThrowingContinuation { continuation in
            accountPersistenceQueue.async {
                do {
                    var bytes: Int64 = 0
                    let names = [LibrarySnapshotStore.fileName, LibrarySnapshotStore.itemsFileName,
                                 LibrarySnapshotStore.metadataFileName, InitialHomeContentSnapshotStore.fileName]
                    for name in names {
                        let file = directory.appendingPathComponent(name)
                        guard FileManager.default.fileExists(atPath: file.path) else { continue }
                        if clear {
                            try FileManager.default.removeItem(at: file)
                        } else {
                            bytes += Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
                        }
                    }
                    continuation.resume(returning: bytes)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    /// Queued behind any pending write so a late save can't resurrect the files.
    func clear() {
        let library = self.library
        let home = self.home
        let progress = self.progress
        accountPersistenceQueue.async {
            library.clear()
            home.clear()
            progress.clear()
        }
    }
}
