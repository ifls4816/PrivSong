import Foundation

enum RepeatMode: String, Codable, Sendable {
    case none
    case all
    case one

    var iconName: String {
        switch self {
        case .none:
            "list.number"
        case .all:
            "repeat"
        case .one:
            "repeat.1"
        }
    }
}

struct PlaybackQueueEntry: Identifiable {
    let id: UUID
    let song: AudioItem
}

/// The play queue as a value: the songs in play order, an entry per place whose ID lets SwiftUI
/// animate a row that moves, and the order from before shuffling. `PlayerController` keeps which
/// place is current and plays it; the rules here (where 下一首 and 上一首 go, what an edit keeps)
/// don't need a player, so they can be tested on their own.
struct PlaybackQueue {
    /// A new revision means a queue file to write. Only another order of songs is one: the same
    /// list set again (another tap in a whole-library list) leaves the saved file alone.
    var revision = UUID()
    private(set) var songs: [AudioItem] = [] {
        didSet {
            if !Self.haveSameSongIDs(songs, oldValue) { revision = UUID() }
        }
    }
    private(set) var entries: [PlaybackQueueEntry] = []
    var songsBeforeShuffle: [AudioItem]? = nil {
        didSet {
            if !Self.haveSameSongIDs(songsBeforeShuffle, oldValue) { revision = UUID() }
        }
    }

    // MARK: Moving through the queue

    /// The queue entry `offset` steps from `currentIndex`, as 下一首 and 上一首 move: past either
    /// end of the queue it wraps round when `wraps`, else there is none.
    static func entryIndex(from currentIndex: Int, offset: Int, queueCount: Int, wraps: Bool) -> Int? {
        guard queueCount > 0 else { return nil }
        let target = currentIndex + offset
        if (0..<queueCount).contains(target) {
            return target
        }
        guard wraps else { return nil }
        return offset > 0 ? 0 : queueCount - 1
    }

    /// The entry that plays when the one at `currentIndex` ends: the following one, the first
    /// again on repeat-all, none at the end of the queue. None on repeat-one either, which
    /// replays the current track.
    static func nextIndex(after currentIndex: Int, queueCount: Int, repeatMode: RepeatMode) -> Int? {
        guard repeatMode != .one else { return nil }
        return entryIndex(from: currentIndex, offset: 1, queueCount: queueCount, wraps: repeatMode == .all)
    }

    /// Where `song` is in the queue: still at `previousIndex` when it's there, else its first place.
    func index(of song: AudioItem?, near previousIndex: Int?) -> Int? {
        song.flatMap { song in
            if let previousIndex, songs.indices.contains(previousIndex), songs[previousIndex].id == song.id {
                return previousIndex
            }
            return songs.firstIndex { $0.id == song.id }
        }
    }

    /// The entries after the one at `index`, or every entry without one: what plays next.
    func upcoming(after index: Int?) -> ArraySlice<PlaybackQueueEntry> {
        let start = index.map { $0 + 1 } ?? songs.startIndex
        return entries[start...]
    }

    // MARK: Setting and editing

    /// What there is to play of `songs`, and where to begin: at `song`, or the one after it when its own file is
    /// gone. Nil without a song to play.
    static func playable(_ songs: [AudioItem], from song: AudioItem, at index: Int?) -> (song: AudioItem, songs: [AudioItem], index: Int?)? {
        let playable = songs.filter { $0.isMissing != true }
        guard playable.count < songs.count || song.isMissing == true else { return (song, songs, index) }
        let start = index ?? songs.firstIndex { $0.id == song.id } ?? 0
        let place = songs.prefix(start).filter { $0.isMissing != true }.count
        guard song.isMissing == true else { return (song, playable, place) }
        guard !playable.isEmpty else { return nil }
        let next = playable.indices.contains(place) ? place : 0
        return (playable[next], playable, next)
    }

    /// `songs` in a random order, with `current` (when there is one) moved to the front.
    static func shuffled(_ songs: [AudioItem], keeping current: AudioItem?) -> [AudioItem] {
        var shuffled = songs.shuffled()
        guard let current else { return shuffled }
        if let index = shuffled.firstIndex(where: { $0.id == current.id }) {
            shuffled.remove(at: index)
        }
        shuffled.insert(current, at: 0)
        return shuffled
    }

    /// Sets the songs. `newEntries`, when given, are their entries as they are; otherwise each song
    /// keeps the entry ID it had, so a row that stays isn't rebuilt.
    mutating func replace(with newSongs: [AudioItem], entries newEntries: [PlaybackQueueEntry]? = nil) {
        if let newEntries {
            songs = newSongs
            entries = newEntries
        } else if newSongs.isEmpty {
            songs = newSongs
            entries = []
        } else if entries.count == newSongs.count, Self.haveSameSongIDs(newSongs, songs) {
            // The same list again (another tap in it): each entry keeps its ID where it is,
            // without matching thousands of songs up one by one.
            songs = newSongs
            entries = zip(entries, newSongs).map { PlaybackQueueEntry(id: $0.id, song: $1) }
        } else {
            songs = newSongs
            var previousIDs = Dictionary(grouping: entries.reversed(), by: { $0.song.id })
                .mapValues { $0.map(\.id) }
            entries = newSongs.map { song in
                PlaybackQueueEntry(id: previousIDs[song.id]?.popLast() ?? UUID(), song: song)
            }
        }
    }

    /// Sets the songs after an edit (a removal, a move, an insertion) and returns the place of the
    /// song that was at `activeIndex`: its entry wherever the edit moved it, else `reference` found
    /// again. While shuffled (`isShuffled`), the order from before shuffling follows the edit.
    mutating func applyEdit(
        _ newSongs: [AudioItem],
        entries newEntries: [PlaybackQueueEntry]? = nil,
        activeIndex: Int?,
        reference: AudioItem?,
        isShuffled: Bool
    ) -> Int? {
        if isShuffled {
            reconcileSongsBeforeShuffle(with: newSongs)
        }
        let activeID = activeIndex.flatMap { entries.indices.contains($0) ? entries[$0].id : nil }
        replace(with: newSongs, entries: newEntries)
        if let activeID, let moved = entries.firstIndex(where: { $0.id == activeID }) {
            return moved
        }
        return index(of: reference, near: activeIndex)
    }

    /// The entries with `song` as a new entry `offsetFromCurrent` places after the one at
    /// `currentIndex`, or at the end without an offset. An entry of the same song already queued is
    /// taken out first. Nil when the current entry can't be found.
    func inserting(_ song: AudioItem, offsetFromCurrent: Int?, after currentIndex: Int) -> [PlaybackQueueEntry]? {
        guard entries.indices.contains(currentIndex) else { return nil }
        var edited = entries
        let currentID = edited[currentIndex].id
        edited.removeAll { $0.song.id == song.id }
        guard let baseIndex = edited.firstIndex(where: { $0.id == currentID }) else { return nil }
        let insertionIndex: Int
        if let offsetFromCurrent {
            insertionIndex = min(baseIndex + offsetFromCurrent, edited.endIndex)
        } else {
            insertionIndex = edited.endIndex
        }
        edited.insert(PlaybackQueueEntry(id: UUID(), song: song), at: insertionIndex)
        return edited
    }

    /// The entries with the one at `source` moved to `destination`. It moves with its ID, so
    /// SwiftUI animates the row instead of replacing its contents.
    func moving(from source: Int, to destination: Int) -> [PlaybackQueueEntry] {
        var moved = entries
        let entry = moved.remove(at: source)
        moved.insert(entry, at: destination)
        return moved
    }

    /// Whether two queues list the same songs in the same order. Nil (no queue) only matches nil.
    static func haveSameSongIDs(_ lhs: [AudioItem]?, _ rhs: [AudioItem]?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (lhs?, rhs?):
            return lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.id == $1.id }
        default:
            return false
        }
    }

    /// Keeps the order from before shuffling in step with the shuffled queue: songs taken out of
    /// the queue leave it, and songs added join its end.
    private mutating func reconcileSongsBeforeShuffle(with activeSongs: [AudioItem]) {
        guard var originalQueue = songsBeforeShuffle else { return }

        let activeIds = Set(activeSongs.map(\.id))
        originalQueue.removeAll { !activeIds.contains($0.id) }

        var originalIds = Set(originalQueue.map(\.id))
        for song in activeSongs where !originalIds.contains(song.id) {
            originalQueue.append(song)
            originalIds.insert(song.id)
        }

        songsBeforeShuffle = originalQueue
    }
}
