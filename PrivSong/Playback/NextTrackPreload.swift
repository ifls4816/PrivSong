import AVFoundation
import Foundation

/// Which queue entry to get ready while the current track plays, and when one got ready that way
/// no longer fits what will play next. `PlayerController` opens the stream; this keeps track of
/// what it is for, so moving on to that entry can skip its lookup, connection and parsing.
struct NextTrackPreload: Equatable, Sendable {
    /// The next track is prepared once the current one has this long left.
    static let leadTime: TimeInterval = 20
    /// With less left than this, the stream couldn't be ready in time; the end of the track
    /// starts the next one the usual way.
    static let minimumRemaining: TimeInterval = 2
    /// A prepared stream older than this isn't used: NetEase stream URLs expire, and Emby stops
    /// transcodes nobody fetches from.
    static let maximumAge: TimeInterval = 120

    /// The network and quality a stream was picked for.
    struct Route: Equatable, Sendable {
        let networkKind: PlaybackNetworkKind
        /// The server's own address, when streaming from it on the local network.
        let localServerURL: URL?
        let quality: OnlinePlaybackQuality
    }

    /// The queue entry a stream is prepared for, and what it was prepared under. Should any of
    /// it change, something else plays next or it streams differently, and the stream goes.
    struct Target: Equatable, Sendable {
        let queueIndex: Int
        let entryID: UUID
        let songID: String
        let repeatMode: RepeatMode
        let isShuffleEnabled: Bool
        let route: Route
    }

    enum Phase: Equatable, Sendable {
        case idle
        case preparing(Target)
        case ready(Target, since: Date)
        /// Getting it ready failed. It isn't tried again until something changes; the end of the
        /// track starts it the usual way, with its stream failover.
        case failed(Target)
    }

    private(set) var phase: Phase = .idle

    var target: Target? {
        switch phase {
        case .idle: nil
        case .preparing(let target), .failed(let target), .ready(let target, _): target
        }
    }

    /// Starts preparing `next` when the current track has `remaining` left, within the lead
    /// time, and nothing has been tried yet. Returns what to prepare.
    @discardableResult
    mutating func beginIfDue(_ next: Target?, remaining: TimeInterval, canPrepare: Bool) -> Target? {
        guard phase == .idle, let next, canPrepare,
              remaining <= Self.leadTime, remaining >= Self.minimumRemaining else { return nil }
        phase = .preparing(next)
        return next
    }

    /// The stream for `target` is ready. False when it's no longer wanted (dropped meanwhile).
    mutating func markReady(_ target: Target, now: Date) -> Bool {
        guard phase == .preparing(target) else { return false }
        phase = .ready(target, since: now)
        return true
    }

    mutating func markFailed(_ target: Target) {
        guard phase == .preparing(target) else { return }
        phase = .failed(target)
    }

    /// Forgets what was prepared or tried: after a seek, a network or quality change, or a start.
    mutating func reset() {
        phase = .idle
    }

    /// Whether what was prepared (or tried) no longer fits `next`, the entry that would be
    /// prepared now: another entry or position, another repeat or shuffle mode, another network
    /// or quality, nothing at all (end of queue, repeat-one), or a stream left too long.
    func isStale(comparedWith next: Target?, now: Date) -> Bool {
        guard let target else { return false }
        guard target == next else { return true }
        if case .ready(_, let since) = phase {
            return now.timeIntervalSince(since) > Self.maximumAge
        }
        return false
    }

    /// Whether starting `target` can use the prepared stream instead of opening its own.
    func canStart(_ target: Target, now: Date) -> Bool {
        guard case .ready(let prepared, let since) = phase else { return false }
        return prepared == target && now.timeIntervalSince(since) <= Self.maximumAge
    }

    /// Whether a prepared stream can wait in the player's queue behind the current item, to follow
    /// it without a gap: once the current item is loaded to its end (`bufferedUntil`), and not in
    /// its very last moment.
    static func canQueueBehindCurrent(
        bufferedUntil: TimeInterval?,
        itemDuration: TimeInterval,
        remaining: TimeInterval
    ) -> Bool {
        guard let bufferedUntil, bufferedUntil.isFinite,
              itemDuration.isFinite, itemDuration > 0 else { return false }
        return bufferedUntil >= itemDuration - 0.5 && remaining > 0.5
    }
}

/// A next track opened ahead by `PlayerController`: what `start` would look up and open for it.
struct PreparedNextTrack {
    let target: NextTrackPreload.Target
    let song: EmbyAudioItem
    /// The song with its file details, which decided the transcode (the song itself for NetEase).
    let media: EmbyAudioItem
    /// The stream that was opened: the first of `candidates`.
    let resource: AuthenticatedURL
    /// `resource`, loaded far enough to know it plays.
    let asset: AVURLAsset
    /// Every source, in the failover order `openPlayback` uses.
    let candidates: [AuthenticatedURL]
    let playSessionId: String
    let transcodeBitrate: Int?
    let localServerURL: URL?
    /// What NetEase answered for the stream; nil for Emby songs.
    let neteasePlayback: NeteasePlayback?
}
