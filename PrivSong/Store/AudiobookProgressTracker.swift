import Foundation
import Observation

struct AudiobookPlaybackProgress: Codable, Hashable, Sendable {
    let position: TimeInterval
    let duration: TimeInterval
    let updatedAt: Date
    let isFinished: Bool
}

/// Where each audiobook episode was left, from three sources in this order: the live position of
/// the episode playing, what was recorded on this device, and the server's play state. Decides
/// where an audiobook resumes, when an episode counts as finished, and what its row says.
@MainActor
@Observable
final class AudiobookProgressTracker {
    /// An episode playing counts as finished within this many seconds of its end, or within its
    /// last 2 % when that's shorter.
    nonisolated static let finishedThreshold: TimeInterval = 10
    /// An unfinished episode starts over, rather than resuming moments before its end, within this
    /// many seconds of the end, or within its last 2 % when that's shorter.
    nonisolated static let restartThreshold: TimeInterval = 30
    /// Positions up to this are the very start: nothing to resume or to show.
    nonisolated static let minimumResumePosition: TimeInterval = 5
    /// While an episode plays, its position is published and saved at least this often.
    nonisolated static let publishInterval: TimeInterval = 30
    /// A recorded time before this means none was known (the server sent no date).
    nonisolated static let unknownDate = Date(timeIntervalSince1970: 0)

    /// Recorded progress by episode ID. Changes only on a commit, so the periodic reports while
    /// an episode plays don't re-render the views that show progress.
    private(set) var progress: [String: AudiobookPlaybackProgress] = [:]
    /// Called with `progress` whenever a commit or a server update changed it, to save it.
    @ObservationIgnored var onChange: (([String: AudiobookPlaybackProgress]) -> Void)?
    /// Latest position of the episode playing, published on the next commit.
    @ObservationIgnored private var live: (episodeId: String, progress: AudiobookPlaybackProgress)?
    @ObservationIgnored private var lastPublish = Date.distantPast

    /// Where an audiobook stands: in an episode (the unfinished one played last), or after the
    /// last finished one.
    private enum Place {
        case inEpisode(Int)
        case afterFinished(Int)
    }

    // MARK: Reading

    /// The progress that counts for `episode`: live, then recorded here, then the server's.
    func mergedProgress(for episode: EmbyAudioItem) -> AudiobookPlaybackProgress? {
        if let live, live.episodeId == episode.id {
            return live.progress
        }
        if let recorded = progress[episode.id] {
            return recorded
        }
        return Self.serverProgress(for: episode, updatedAt: .distantPast)
    }

    /// The server's play state of `episode`, dated `updatedAt`; nil when it was never started.
    nonisolated static func serverProgress(for episode: EmbyAudioItem, updatedAt: Date) -> AudiobookPlaybackProgress? {
        let position = episode.userData?.playbackPosition ?? 0
        let played = episode.userData?.played == true
        guard position > 1 || played else { return nil }
        return AudiobookPlaybackProgress(
            position: played ? episode.duration : position,
            duration: episode.duration,
            updatedAt: updatedAt,
            isFinished: played
        )
    }

    /// The episode to play when the audiobook is opened: the unfinished one played last, else the
    /// one after the last finished, else the first.
    func resumeTarget(
        for audiobook: Audiobook
    ) -> (episode: EmbyAudioItem, position: TimeInterval, duration: TimeInterval?)? {
        let episodes = audiobook.episodes
        guard let first = episodes.first else { return nil }
        guard let place = place(in: audiobook) else { return (first, 0, nil) }
        switch place {
        case .inEpisode(let index):
            let episode = episodes[index]
            return (episode, resumePosition(for: episode), resumeDuration(for: episode))
        case .afterFinished(let index):
            guard episodes.indices.contains(index + 1) else { return (first, 0, nil) }
            return (episodes[index + 1], 0, nil)
        }
    }

    /// The episode listened to last, for 「听到第 n 集」; after a finished one, the next (or the
    /// last episode when the book is done). Nil before anything was played.
    func recordedEpisodeIndex(for audiobook: Audiobook) -> Int? {
        guard let place = place(in: audiobook) else { return nil }
        switch place {
        case .inEpisode(let index):
            return index
        case .afterFinished(let index):
            return min(index + 1, max(audiobook.episodeCount - 1, 0))
        }
    }

    private func place(in audiobook: Audiobook) -> Place? {
        var latestUnfinished: (index: Int, updatedAt: Date)?
        var lastFinished: Int?
        for (index, episode) in audiobook.episodes.enumerated() {
            guard let recorded = mergedProgress(for: episode) else { continue }
            if recorded.isFinished {
                lastFinished = index
            } else if latestUnfinished.map({ recorded.updatedAt > $0.updatedAt }) ?? true {
                latestUnfinished = (index, recorded.updatedAt)
            }
        }
        if let latestUnfinished {
            return .inEpisode(latestUnfinished.index)
        }
        return lastFinished.map { Place.afterFinished($0) }
    }

    /// Where `episode` resumes: 0 when it's finished, barely started, or nearly over.
    func resumePosition(for episode: EmbyAudioItem) -> TimeInterval {
        guard let recorded = mergedProgress(for: episode), !recorded.isFinished else { return 0 }
        let duration = max(recorded.duration, episode.duration)
        guard recorded.position > Self.minimumResumePosition else { return 0 }
        if duration > recorded.position,
           recorded.position >= max(duration - Self.restartThreshold, duration * 0.98) {
            return 0
        }
        return max(0, duration > recorded.position ? min(recorded.position, duration) : recorded.position)
    }

    /// The episode's length as last recorded, when it's longer than the library says.
    func resumeDuration(for episode: EmbyAudioItem) -> TimeInterval? {
        guard let recorded = mergedProgress(for: episode), !recorded.isFinished else { return nil }
        let duration = max(recorded.duration, episode.duration)
        return duration > recorded.position ? duration : nil
    }

    /// 「已听完」 or 「上次 m:ss」 under an episode; nil when it was barely started.
    func progressText(for episode: EmbyAudioItem) -> String? {
        guard let recorded = mergedProgress(for: episode) else { return nil }
        if recorded.isFinished {
            return "已听完"
        }
        guard recorded.position > Self.minimumResumePosition else { return nil }
        return "上次 \(recorded.position.musicDurationText)"
    }

    // MARK: Recording

    /// A position report for an episode playing. Kept live, and published on a checkpoint (pause,
    /// seek, stop), when the episode finishes, on an episode change, and otherwise at most every
    /// `publishInterval`.
    func record(
        episode item: EmbyAudioItem,
        position: TimeInterval,
        duration: TimeInterval,
        isFinished: Bool,
        isCheckpoint: Bool,
        at now: Date = Date()
    ) {
        let effectiveDuration = max(duration, item.duration)
        let clampedPosition = max(0, min(position, effectiveDuration > 0 ? effectiveDuration : position))
        let finished = isFinished || (effectiveDuration > 0 &&
            clampedPosition >= max(effectiveDuration - Self.finishedThreshold, effectiveDuration * 0.98))
        let recorded = AudiobookPlaybackProgress(
            position: finished ? effectiveDuration : clampedPosition,
            duration: effectiveDuration,
            updatedAt: now,
            isFinished: finished
        )

        if let previous = live, previous.episodeId != item.id {
            // Switched episodes: make sure the previous one's latest position is published.
            commit(previous.progress, for: previous.episodeId, at: now)
        }
        live = (item.id, recorded)

        guard isCheckpoint || finished || now.timeIntervalSince(lastPublish) >= Self.publishInterval else {
            return
        }
        commit(recorded, for: item.id, at: now)
    }

    /// Publishes the in-flight position, e.g. when the app moves to the background.
    func flush() {
        guard let live else { return }
        commit(live.progress, for: live.episodeId)
    }

    private func commit(_ recorded: AudiobookPlaybackProgress, for episodeId: String, at now: Date = Date()) {
        lastPublish = now
        // Once committed, the recorded entry is authoritative; a lingering live value would
        // otherwise shadow later server updates for this episode.
        if live?.episodeId == episodeId {
            live = nil
        }
        guard progress[episodeId] != recorded else { return }
        progress[episodeId] = recorded
        onChange?(progress)
    }

    /// Takes the server's play state of `episodes`. Episodes with nothing recorded here always
    /// take it; with `updatesExisting`, a newer or finished server state also replaces what was
    /// recorded, except for `currentEpisodeId`, which is playing here.
    func mergeServerProgress(
        from episodes: [EmbyAudioItem],
        updatesExisting: Bool,
        refreshedAt: Date?,
        currentEpisodeId: String?
    ) {
        var updated = progress
        var hasChanges = false
        for episode in episodes {
            let updatedAt = refreshedAt ?? episode.userData?.lastPlayedDate ?? .distantPast
            guard let server = Self.serverProgress(for: episode, updatedAt: updatedAt) else { continue }
            if let existing = updated[episode.id] {
                guard updatesExisting,
                      episode.id != currentEpisodeId,
                      Self.shouldReplace(existing, with: server) else { continue }
            }
            guard updated[episode.id] != server else { continue }
            updated[episode.id] = server
            if live?.episodeId == episode.id {
                live = nil
            }
            hasChanges = true
        }
        guard hasChanges else { return }
        progress = updated
        onChange?(progress)
    }

    private nonisolated static func shouldReplace(
        _ existing: AudiobookPlaybackProgress,
        with server: AudiobookPlaybackProgress
    ) -> Bool {
        if existing.updatedAt < unknownDate {
            return true
        }
        if server.isFinished, !existing.isFinished {
            return true
        }
        return server.updatedAt >= existing.updatedAt
    }

    // MARK: Lifecycle

    /// Adds progress read from this device's cache, keeping whichever entry is newer.
    func restore(_ saved: [String: AudiobookPlaybackProgress]) {
        guard !saved.isEmpty else { return }
        progress.merge(saved) { current, stored in
            current.updatedAt >= stored.updatedAt ? current : stored
        }
    }

    /// Forgets everything: another account signed in.
    func reset() {
        live = nil
        lastPublish = .distantPast
        progress = [:]
    }
}
