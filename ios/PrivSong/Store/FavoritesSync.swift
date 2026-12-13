import Foundation
import Observation

/// The Emby favourites of the signed-in account: the IDs marked on this device or on the server,
/// and the songs listed for them.
///
/// A tap shows at once and is rolled back should the server refuse it. A list fetched from the
/// server covers the music library only, so it replaces just the IDs it covers: an audiobook
/// episode favourited from the player stays a favourite.
@MainActor
@Observable
final class FavoritesSync {
    /// What a tap changed, to confirm with `finish(_:)` or undo with `rollback(_:library:)`.
    struct Change {
        let song: EmbyAudioItem
        let isFavorite: Bool
        let previousServerSong: EmbyAudioItem?
    }

    private(set) var ids: Set<String> = []
    /// Favourite songs as the server listed them (or as tapped), for those outside the library.
    private(set) var serverSongs: [EmbyAudioItem] = []
    /// The favourite songs to list. Stored rather than computed: the home page reads it on every
    /// render, and working it out scans the whole library.
    private(set) var songs: [EmbyAudioItem] = []
    /// Taps the server hasn't answered yet.
    @ObservationIgnored private(set) var pendingIds: Set<String> = []
    /// Bumped by every tap, so a server list requested before it is dropped.
    @ObservationIgnored private(set) var revision = 0
    /// Called with `ids` after they changed here or from the server, to save them.
    @ObservationIgnored var onChange: ((Set<String>) -> Void)?

    func isPending(_ id: String) -> Bool {
        pendingIds.contains(id)
    }

    // MARK: Taps

    /// Marks or unmarks `song` at once.
    func begin(toggling song: EmbyAudioItem, library: [EmbyAudioItem]) -> Change {
        revision += 1
        let change = Change(
            song: song,
            isFavorite: !ids.contains(song.id),
            previousServerSong: serverSongs.first { $0.id == song.id }
        )
        pendingIds.insert(song.id)
        apply(song, isFavorite: change.isFavorite, serverSong: song, library: library)
        return change
    }

    /// The server took the change.
    func finish(_ change: Change) {
        pendingIds.remove(change.song.id)
    }

    /// The server refused the change: puts the song back as it was.
    func rollback(_ change: Change, library: [EmbyAudioItem]) {
        pendingIds.remove(change.song.id)
        apply(
            change.song,
            isFavorite: !change.isFavorite,
            serverSong: change.previousServerSong ?? change.song,
            library: library
        )
    }

    private func apply(
        _ song: EmbyAudioItem,
        isFavorite: Bool,
        serverSong: EmbyAudioItem,
        library: [EmbyAudioItem]
    ) {
        if isFavorite {
            ids.insert(song.id)
            if !song.isAudiobookAudio, !serverSongs.contains(where: { $0.id == song.id }) {
                serverSongs.append(serverSong)
            }
        } else {
            ids.remove(song.id)
            serverSongs.removeAll { $0.id == song.id }
        }
        rebuildSongs(library: library)
        onChange?(ids)
    }

    // MARK: Server

    /// Takes the server's favourite songs. `isInFetchedScope` says which IDs the fetch covers (the
    /// music library's songs): one of those missing from `fetched` was unfavourited elsewhere and
    /// is dropped, while an ID outside it is kept. Pending taps keep their own state.
    func applyServerFavorites(
        _ fetched: [EmbyAudioItem],
        library: [EmbyAudioItem],
        deletedIds: Set<String>,
        isInFetchedScope: (String) -> Bool
    ) {
        var seen = Set<String>()
        let musicFavorites = fetched.filter { song in
            song.isAudio && !song.isAudiobookAudio && !deletedIds.contains(song.id)
                && !pendingIds.contains(song.id) && seen.insert(song.id).inserted
        }
        let kept = ids.filter { id in
            pendingIds.contains(id) || (!isInFetchedScope(id) && !deletedIds.contains(id))
        }
        serverSongs = musicFavorites + serverSongs.filter { pendingIds.contains($0.id) }
        ids = Set(musicFavorites.map(\.id)).union(kept)
        rebuildSongs(library: library)
        onChange?(ids)
    }

    /// Drops a song deleted from the server.
    func remove(_ id: String, library: [EmbyAudioItem]) {
        serverSongs.removeAll { $0.id == id }
        if ids.remove(id) != nil {
            onChange?(ids)
        }
        rebuildSongs(library: library)
    }

    // MARK: State

    /// The IDs saved on this device for the account.
    func restore(_ savedIds: Set<String>, library: [EmbyAudioItem]) {
        ids = savedIds
        rebuildSongs(library: library)
    }

    /// Forgets the taps in flight: their answers belong to a session that has ended.
    func dropPending() {
        pendingIds = []
    }

    /// Forgets everything: another account signed in.
    func reset() {
        ids = []
        serverSongs = []
        songs = []
        pendingIds = []
    }

    /// Rebuilds `songs`: the library's favourites in library order, then the server's others.
    func rebuildSongs(library: [EmbyAudioItem]) {
        var seen = Set<String>()
        var merged: [EmbyAudioItem] = []

        for song in library where ids.contains(song.id) && !song.isAudiobookAudio {
            guard seen.insert(song.id).inserted else { continue }
            merged.append(song)
        }

        for song in serverSongs where ids.contains(song.id) && !song.isAudiobookAudio {
            guard seen.insert(song.id).inserted else { continue }
            merged.append(song)
        }

        if merged != songs {
            songs = merged
        }
    }
}
