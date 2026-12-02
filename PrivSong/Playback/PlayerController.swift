import AVFoundation
import Foundation
import Network
import Observation
import UIKit

struct LyricLine: Identifiable, Hashable, Sendable {
    let id: Int
    let time: TimeInterval?
    let text: String
}

struct PlaybackQueueEntry: Identifiable {
    let id: UUID
    let song: EmbyAudioItem
}

private let seekBackwardTolerance: TimeInterval = 0.35

private struct RemoteCommandAvailability: Equatable {
    let canGoNext: Bool
    let canGoPrevious: Bool
    let canSeek: Bool
    let isSpokenAudio: Bool
    let hasPlayableItem: Bool
}
/// Serializes queue snapshot writes and deletes off the main thread while keeping them in order.
private let queuePersistenceQueue = DispatchQueue(label: "PrivSong.queue-persistence", qos: .utility)

/// Whether the account's library snapshot holds an item, by ID. A saved queue lists those by ID
/// and looks them up in the library snapshot when it's read back (`PlaybackQueueSnapshotStore`).
typealias QueueLibraryFilter = @Sendable (String) -> Bool

@MainActor
@Observable
final class PlaybackTimeline {
    private(set) var seekTarget: TimeInterval?
    private(set) var elapsed: TimeInterval = 0
    private(set) var duration: TimeInterval = 0

    func updateSeekTarget(_ value: TimeInterval?) {
        guard seekTarget != value else { return }
        seekTarget = value
    }

    func updateElapsed(_ value: TimeInterval) {
        guard abs(elapsed - value) > 0.01 else { return }
        elapsed = value
    }

    func updateDuration(_ value: TimeInterval) {
        guard abs(duration - value) > 0.05 else { return }
        duration = value
    }
}

@MainActor
@Observable
final class PlayerController {
    private(set) var currentSong: EmbyAudioItem?
    private(set) var isPlaying = false
    private(set) var isSeeking = false
    // Position and duration change on every tick. Views read them from `timeline`, so they're
    // kept out of observation here and don't re-render everything that reads the player.
    @ObservationIgnored private(set) var seekTarget: TimeInterval? {
        didSet { timeline.updateSeekTarget(seekTarget) }
    }
    @ObservationIgnored private(set) var elapsed: TimeInterval = 0 {
        didSet { timeline.updateElapsed(elapsed) }
    }
    @ObservationIgnored private(set) var duration: TimeInterval = 0 {
        didSet { timeline.updateDuration(duration) }
    }
    private(set) var upcomingQueueSnapshot: ArraySlice<PlaybackQueueEntry> = []
    private(set) var lyrics: [LyricLine] = []
    private(set) var lyricsSongId: String?
    private(set) var isLoadingLyrics = false
    /// The last lyrics load for `lyricsSongId` failed (as opposed to finding none), so the next
    /// time the lyrics panel opens reads them again.
    @ObservationIgnored private var lyricsNeedRetry = false
    private(set) var isBuffering = false
    private(set) var sleepTimerEndDate: Date?
    /// The length the running sleep timer was set to, so the player page can check that option.
    private(set) var sleepTimerDuration: TimeInterval?
    var isShuffleEnabled = false
    private(set) var repeatMode: RepeatMode = .none

    /// (item, position, duration, isFinished, isCheckpoint). `isCheckpoint` is true for start,
    /// pause, seek and stop reports, and false for the periodic progress ticks.
    @ObservationIgnored var onPlaybackPositionChanged: ((EmbyAudioItem, TimeInterval, TimeInterval, Bool, Bool) -> Void)?
    /// Called once per play when a song actually begins playing: the first time it reaches the
    /// playing state after it was started (a tap, 下一首/上一首, the queue moving on, the restored
    /// queue resuming). Seeks, resumes and reconnects of the same play don't call it again.
    @ObservationIgnored var onSongStarted: ((EmbyAudioItem) -> Void)?
    let timeline = PlaybackTimeline()

    /// A queue player, so a prepared next track can wait right behind the current item and follow
    /// it without a gap. Otherwise it holds one item and acts as a plain AVPlayer: `actionAtItemEnd`
    /// stays `.pause` unless a next track is queued (`queuePreparedNextTrackIfPossible`).
    /// Replaced by a new one when the system's media services reset (`handleMediaServicesReset`),
    /// so it's only ever read through `self`, never kept anywhere else.
    @ObservationIgnored private var engine = AVQueuePlayer()
    private let audioSession = AudioSessionCoordinator.shared
    private let nowPlaying = NowPlayingCoordinator.shared
    private let remoteCommands = RemoteCommandCoordinator.shared
    private let client = EmbyClient()
    private let reportQueue = PlaybackReportQueue()
    @ObservationIgnored private var queueSnapshotStore: PlaybackQueueSnapshotStore?
    private let pathMonitor = NWPathMonitor()
    /// The Wi-Fi or wired network last seen, to tell joining another network from a routine path
    /// update on the same one.
    @ObservationIgnored private var networkIdentity: NetworkIdentity?
    /// Wi-Fi counts as 外网 Wi-Fi until the server answers at its local address (`localServerURL`).
    private(set) var networkKind: PlaybackNetworkKind = .wifi
    /// The server's own address on this network, while `networkKind` is `.localNetwork`.
    private(set) var localServerURL: URL?
    private(set) var isDetectingLocalServer = false
    @ObservationIgnored private var localServerDetection: Task<Void, Never>?
    @ObservationIgnored private var qualityPreferences = PlaybackQualityPreferences()
    /// Bitrate the current track is being transcoded to, or nil when playing the original.
    @ObservationIgnored private var currentTranscodeBitrate: Int?
    @ObservationIgnored private var lastRemoteCommandAvailability: RemoteCommandAvailability?
    /// Set by the store, which knows which tracks belong to audiobooks (they can be plain
    /// `Audio` items inside an audiobook library). Turns on the skip buttons on the lock screen.
    @ObservationIgnored var isAudiobookEpisode: ((EmbyAudioItem) -> Bool)?
    /// Set by the store: looks up stream URLs and lyrics for NetEase tracks.
    @ObservationIgnored weak var netease: NeteaseStore?
    /// Set by the store: which items its library snapshot holds, or nil until the whole library
    /// has loaded. The saved queue lists those by ID instead of saving each song whole.
    @ObservationIgnored var libraryItemFilter: (() -> QueueLibraryFilter?)?
    /// Called when the server turns this session's token down (expired, or signed out on the
    /// server). `interruptedPlayback` is set when that's why a track failed to play.
    @ObservationIgnored var onSessionUnauthorized: ((_ session: EmbySession, _ interruptedPlayback: Bool) -> Void)?
    /// The check, after every source of a track failed, of whether the server still accepts the token.
    @ObservationIgnored private var authorizationCheck: Task<Void, Never>?
    /// NetEase stream URLs expire. One fresh URL per song is fetched before a failure is shown;
    /// keyed by song so the restart that fetches it doesn't reset the count.
    @ObservationIgnored private var neteaseURLRefresh: (songId: String, attempts: Int)?
    /// NetEase tracks skipped in a row because they can't be played; stops a queue of them looping.
    @ObservationIgnored private var neteaseSkipCount = 0
    /// The current NetEase stream is a preview clip, so the clip's length is the track length.
    @ObservationIgnored private var isPlayingNeteaseTrial = false

    @ObservationIgnored private var session: EmbySession?
    /// A new revision means a queue file to write. Only another order of songs is one: the same
    /// list set again (another tap in a whole-library list) leaves the saved file alone.
    @ObservationIgnored private var queue: [EmbyAudioItem] = [] {
        didSet {
            if !Self.haveSameSongIDs(queue, oldValue) { queueRevision = UUID() }
        }
    }
    @ObservationIgnored private var queueEntries: [PlaybackQueueEntry] = []
    @ObservationIgnored private var queueBeforeShuffle: [EmbyAudioItem]? {
        didSet {
            if !Self.haveSameSongIDs(queueBeforeShuffle, oldValue) { queueRevision = UUID() }
        }
    }
    /// The queue is only the current song, read ahead of the saved queue at launch so a play
    /// command has something to start; the saved queue takes its place once read. Nothing is
    /// saved meanwhile: it would write over the queue it stands in for.
    @ObservationIgnored private var restoredQueueIsProvisional = false
    /// The queue file was last written before the library had loaded, every song whole. It's
    /// written again, library songs by ID, once the library is there.
    @ObservationIgnored private var queueSavedWithoutLibrary = false
    /// A play command (headphones, CarPlay, the lock screen) came in at launch before the saved
    /// song was read; it plays as soon as it is.
    @ObservationIgnored private var playsWhenRestored = false
    @ObservationIgnored private var currentQueueIndex: Int?
    /// Observed because `restoredSong` depends on it: the mini player has to show the saved
    /// song once the snapshot finishes loading. Changes only on restore and on the first play.
    private var restoredQueueIndex: Int?
    @ObservationIgnored private var restoredQueuePosition: TimeInterval = 0
    @ObservationIgnored private var queueRevision = UUID()
    @ObservationIgnored private var queueSessionGeneration = UUID()
    /// Set when every playback source failed; cleared when a track starts. Drives retry on
    /// network recovery and on the next play tap.
    private(set) var hasPlaybackFailed = false
    /// What the user last asked for: play or pause. Deferred steps (a seek landing, a source
    /// lookup, a stream fallback, a NetEase URL refresh) start audio only while it's true, so a
    /// pause tapped meanwhile sticks. `isPlaying` can't serve: it mirrors AVPlayer's status.
    /// Kept through a failure, so a retry on network recovery resumes only what was playing.
    @ObservationIgnored private var wantsPlayback = false
    /// The network changed while the track was paused. Its connection is gone, but rebuilding
    /// it is left to the next play tap rather than buffering a track nobody is listening to.
    @ObservationIgnored private var reconnectsOnResume = false
    /// A network or quality change asked for a reconnect while the track played from a buffer
    /// well past the change. It runs once that buffer runs low (`runDeferredReconnectIfDue`),
    /// on a stall or a failure of the stream; a track change or any other start drops it.
    @ObservationIgnored private var hasDeferredReconnect = false
    @ObservationIgnored private var isNetworkAvailable = true
    @ObservationIgnored private var stallWatchdogTask: Task<Void, Never>?
    /// Reconnect attempts for a stalled song; keyed by song so a reconnect (which restarts the
    /// track) doesn't reset the count. Cleared once the song has played smoothly for a while.
    @ObservationIgnored private var stallRecovery: (songId: String, attempts: Int)?
    /// When the song started playing smoothly again after a stall reconnect.
    @ObservationIgnored private var stallRecoverySettledSince: Date?
    @ObservationIgnored private var networkRecoveryTask: Task<Void, Never>?
    /// A network change left the stream's connection dead. On Wi-Fi the reconnect waits for the
    /// local-server check, so the track restarts once, at the address and quality it settles on.
    @ObservationIgnored private var hasPendingNetworkRecovery = false
    @ObservationIgnored private var streamCandidates: [AuthenticatedURL] = []
    @ObservationIgnored private var streamCandidateIndex = 0
    /// The local address `streamCandidates` were built with, to tell its URLs apart.
    @ObservationIgnored private var streamLocalServerURL: URL?
    /// Stream URLs that already failed for this song, so a reconnect carries on with the next
    /// source instead of starting over at the one that failed.
    @ObservationIgnored private var failedStreamCandidates: (songId: String, keys: Set<String>)?
    /// The item whose failure was handled; its status and a notification can both report it.
    @ObservationIgnored private weak var failedItem: AVPlayerItem?
    @ObservationIgnored private var currentStreamURL: AuthenticatedURL?
    /// The item this player installed for the current track. Failover, the stall watchdog and the
    /// end of the track follow it rather than `engine.currentItem`, which the queue player can
    /// change by itself: moving on to a queued next track, or letting go of an item that failed.
    @ObservationIgnored private var activeItem: AVPlayerItem?
    @ObservationIgnored private var currentDurationOverride: TimeInterval?
    @ObservationIgnored private var currentPlaySessionId: String?
    @ObservationIgnored private var currentPlaybackReportMethod: EmbyPlaybackReportMethod = .directStream
    @ObservationIgnored private var currentPlaybackMedia: EmbyAudioItem?
    @ObservationIgnored private var sourceLookupTask: Task<Void, Never>?
    /// File details (bitrate, media sources) of upcoming songs, looked up ahead of time so
    /// starting one doesn't wait for `sourceLookupTask`.
    @ObservationIgnored private var mediaDetailsCache: [String: EmbyAudioItem] = [:]
    @ObservationIgnored private var mediaPrefetchTask: Task<Void, Never>?
    /// Which queue entry is being got ready to follow the current track, and how far that got.
    @ObservationIgnored private var nextTrackPreload = NextTrackPreload()
    /// The next entry's stream, opened ahead so the end of the current track goes straight on to it.
    @ObservationIgnored private var preparedNextTrack: PreparedNextTrack?
    @ObservationIgnored private var nextTrackPreparation: Task<Void, Never>?
    /// The prepared track's item, waiting in the engine's queue behind the current item.
    @ObservationIgnored private var queuedNextItem: AVPlayerItem?
    /// The Emby transcode a next-track preparation may have started (opening an HLS stream can
    /// start one), to end on the server should that track not be played.
    @ObservationIgnored private var preparedTranscode: (playSessionId: String, session: EmbySession)?
    /// Drops a prepared next track once it is too old, also while paused, when there are no ticks.
    @ObservationIgnored private var nextTrackExpiry: Task<Void, Never>?
    /// The queued item the engine moved on to by itself, while it is made the current track.
    @ObservationIgnored private var advancedPreparedItem: AVPlayerItem?
    @ObservationIgnored private var queuedAdvanceCheck: Task<Void, Never>?
    @ObservationIgnored private var lastPlaybackProgressReport = Date.distantPast
    @ObservationIgnored private var lastPlaybackPositionNotification = Date.distantPast
    /// The song started last, until its first moment of actual playback is announced through
    /// `onSongStarted`.
    @ObservationIgnored private var pendingSongStart: EmbyAudioItem?
    @ObservationIgnored private var currentArtwork: UIImage?
    /// Duration last sent to Now Playing; periodic ticks only resend when it changes.
    @ObservationIgnored private var lastNowPlayingDuration: TimeInterval = -1
    @ObservationIgnored private var shouldResumeAfterInterruption = false
    @ObservationIgnored private var isSwitchingTracks = false
    @ObservationIgnored private var pendingSeekTarget: TimeInterval?
    @ObservationIgnored private var suppressTimeUpdatesUntil = Date.distantPast
    @ObservationIgnored private var seekGeneration = 0

    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var itemStatusObserver: NSKeyValueObservation?
    @ObservationIgnored private var itemPlaybackBufferEmptyObserver: NSKeyValueObservation?
    @ObservationIgnored private var itemPlaybackLikelyToKeepUpObserver: NSKeyValueObservation?
    @ObservationIgnored private var timeControlStatusObserver: NSKeyValueObservation?
    @ObservationIgnored private var currentItemObserver: NSKeyValueObservation?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var playbackStalledObserver: NSObjectProtocol?
    @ObservationIgnored private var failedToPlayToEndObserver: NSObjectProtocol?
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored private var routeChangeObserver: NSObjectProtocol?
    @ObservationIgnored private var mediaServicesResetObserver: NSObjectProtocol?
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    @ObservationIgnored private var lyricsTask: Task<Void, Never>?
    @ObservationIgnored private var sleepTimerTask: Task<Void, Never>?
    @ObservationIgnored private var queueRestoreTask: Task<Void, Never>?
    @ObservationIgnored private var queuePersistTask: Task<Void, Never>?
    @ObservationIgnored private var pendingQueueWrite: (@Sendable () -> Bool)?
    @ObservationIgnored private var pendingStateWrite: (@Sendable () -> Void)?
    @ObservationIgnored private var scheduledQueueRevision: UUID?

    init() {
        prepareEngine()

        audioSession.configureForPlayback()
        configureRemoteCommands()
        configureEngineObservers()
        configureItemObservers()
        configureAudioSessionObservers()
        configureNetworkMonitor()
        // A playback report turned down for the token tells the store as a failed stream does.
        reportQueue.onUnauthorized = { [weak self] session in
            guard let self, self.session == session else { return }
            self.onSessionUnauthorized?(session, false)
        }
    }

    private func prepareEngine() {
        engine.automaticallyWaitsToMinimizeStalling = true
        // A track that ends stays current, paused at its end, as with a plain AVPlayer.
        engine.actionAtItemEnd = .pause
    }

    private func configureNetworkMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let isCellular = path.usesInterfaceType(.cellular)
                && !path.usesInterfaceType(.wifi)
                && !path.usesInterfaceType(.wiredEthernet)
            let isAvailable = path.status == .satisfied
            let identity = NetworkIdentity(path: path)
            Task { @MainActor in
                self?.handleNetworkPathUpdate(isAvailable: isAvailable, isCellular: isCellular, identity: identity)
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "PrivSong.network-path", qos: .utility))
    }

    private func handleNetworkPathUpdate(isAvailable: Bool, isCellular: Bool, identity: NetworkIdentity) {
        let wasAvailable = isNetworkAvailable
        let wasCellular = networkKind == .cellular
        isNetworkAvailable = isAvailable
        guard isAvailable else {
            // Offline: nothing can be checked or reconnected until a network is back, and its
            // return counts as a change below.
            cancelLocalServerDetection()
            networkRecoveryTask?.cancel()
            networkRecoveryTask = nil
            discardPreparedNextTrack()
            return
        }

        let previousIdentity = networkIdentity
        networkIdentity = identity
        if isCellular {
            cancelLocalServerDetection()
            if localServerURL != nil { localServerURL = nil }
            if networkKind != .cellular { networkKind = .cellular }
        } else if wasCellular {
            // Off cellular: 外网 Wi-Fi until the local check below finds the server.
            networkKind = .wifi
        }

        // Updates on the same network (addresses and routes settling) change nothing: checking
        // again on each of them made 局域网 and 外网 Wi-Fi flap.
        let changedWiFiNetwork = !isCellular
            && (previousIdentity.map { !identity.isSameNetwork(as: $0) } ?? true)
        guard !wasAvailable || wasCellular != isCellular || changedWiFiNetwork else { return }

        // A next track opened ahead on the old network goes too; it's prepared again on this one.
        discardPreparedNextTrack()
        // Back online, or on another network: the stream's connection belonged to the old one,
        // so reconnect it (or retry a song that failed while offline). Joining Wi-Fi can also
        // put the server on or off the local network; the reconnect waits for that check.
        if !isCellular {
            detectLocalServer()
        }
        scheduleNetworkRecovery()
    }

    /// Looks for the server at its own local address, after joining a Wi-Fi or wired network or
    /// signing in. Answering there makes the network 局域网: songs then stream from that address
    /// at the 局域网 quality. Otherwise it stays 外网 Wi-Fi.
    func detectLocalServer() {
        localServerDetection?.cancel()
        localServerDetection = nil
        guard networkKind != .cellular, isNetworkAvailable, let session else {
            setDetectingLocalServer(false)
            return
        }

        setDetectingLocalServer(true)
        localServerDetection = Task { [weak self, client] in
            // Path updates come in bursts while the interfaces settle.
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            let localURL = await client.reachableLocalAddress(for: session)
            // Whatever cancelled this check (a newer check, going offline) has taken over.
            guard !Task.isCancelled, let self else { return }
            self.localServerDetection = nil
            self.setDetectingLocalServer(false)
            guard self.session == session, self.networkKind != .cellular else { return }
            self.applyLocalServerDetection(localURL)
        }
    }

    private func cancelLocalServerDetection() {
        localServerDetection?.cancel()
        localServerDetection = nil
        setDetectingLocalServer(false)
    }

    private func setDetectingLocalServer(_ value: Bool) {
        guard isDetectingLocalServer != value else { return }
        isDetectingLocalServer = value
    }

    /// Settles the network kind on the local check's answer; only a failed check downgrades
    /// 局域网 to 外网 Wi-Fi.
    private func applyLocalServerDetection(_ localURL: URL?) {
        let addressChanged = localServerURL != localURL
        if addressChanged {
            localServerURL = localURL
        }
        let kind: PlaybackNetworkKind = localURL == nil ? .wifi : .localNetwork
        let kindChanged = kind != networkKind
        if kindChanged {
            networkKind = kind
        }
        if addressChanged || kindChanged {
            // A next track opened ahead at the old address or quality doesn't fit any more.
            discardPreparedNextTrack()
        }
        if hasPendingNetworkRecovery {
            // The reconnect that waited for this check runs now, once, at the new address and quality.
            performNetworkRecovery()
        } else if kindChanged {
            restartIfQualityChanged()
        }
    }

    /// Restarts a streaming Emby track at its position when the quality for the current network
    /// now serves it differently. NetEase songs are left alone.
    private func restartIfQualityChanged() {
        guard let currentSong,
              currentSong.netease == nil,
              currentStreamURL != nil,
              transcodeBitrate(for: currentPlaybackMedia ?? currentSong) != currentTranscodeBitrate else { return }
        // A failed track is restarted by the retry path (network recovery or the next play tap),
        // which picks the quality for the network it runs on.
        guard !hasPlaybackFailed else { return }
        // Paused: rebuilding now would take the audio session (pausing other apps' audio) and
        // report a new Emby play session nobody is listening to. The next play tap rebuilds it.
        guard wantsPlayback else {
            reconnectsOnResume = true
            return
        }
        // Playing from a long buffer, the new quality applies once that runs low, or from the
        // next track: restarting at once only makes a dropout.
        reconnectWhenBufferRunsLow(reason: "quality change")
    }

    /// Target transcode bitrate for `song` on the current network, or nil to play the original.
    private func transcodeBitrate(for song: EmbyAudioItem) -> Int? {
        guard song.netease == nil,
              let maxBitrate = qualityPreferences.quality(for: networkKind).bitrate,
              client.shouldTranscode(song, maxBitrate: maxBitrate) else {
            return nil
        }
        return maxBitrate
    }

    func setSession(_ session: EmbySession?, migratesLegacy: Bool = false, forgetPreviousAccount: Bool = false) {
        guard self.session != session else { return }
        if self.session != nil {
            if forgetPreviousAccount {
                clearQueueSnapshot()
            } else {
                savePlaybackStateNow()
            }
            stopPlaybackForConfigurationChange(persistsQueue: false)
            cancelSleepTimer()
            audioSession.deactivate()
        }
        queueSessionGeneration = UUID()
        queueRestoreTask?.cancel()
        queueRestoreTask = nil
        mediaDetailsCache = [:]
        replaceQueue([])
        queueBeforeShuffle = nil
        currentQueueIndex = nil
        restoredQueueIndex = nil
        restoredQueuePosition = 0
        scheduledQueueRevision = nil
        queueSavedWithoutLibrary = false
        playsWhenRestored = false
        authorizationCheck?.cancel()
        authorizationCheck = nil
        isShuffleEnabled = false
        repeatMode = .none
        self.session = session
        localServerURL = nil
        if networkKind == .localNetwork {
            networkKind = .wifi
        }
        detectLocalServer()
        queueSnapshotStore = session.map { PlaybackQueueSnapshotStore(directory: $0.account.directory) }
        syncQueueSnapshots(persists: false)
        syncRemoteCommandAvailability()
        if let session, let queueSnapshotStore {
            restorePlaybackQueueSnapshot(store: queueSnapshotStore, account: migratesLegacy ? session.account : nil)
        }
    }

    /// Forgets a song that was deleted from the server: moves on from it if it's the current one
    /// (stopping when nothing follows) and drops it from the queue. A paused song is replaced by
    /// the next one paused too; deleting shouldn't start playback.
    func removeDeletedSong(_ song: EmbyAudioItem) {
        adoptQueuedNextTrackIfAdvanced()
        if currentSong?.id == song.id {
            playRelative(offset: 1, wrap: repeatMode == .all, autoplay: wantsPlayback)
            if currentSong?.id == song.id {
                stopPlaybackForConfigurationChange()
            }
        }

        queueBeforeShuffle?.removeAll { $0.id == song.id }
        applyActiveQueue(queue.filter { $0.id != song.id })
    }

    func play(
        song: EmbyAudioItem,
        in songs: [EmbyAudioItem],
        selectedQueueIndex: Int? = nil,
        session: EmbySession,
        startPosition: TimeInterval = 0,
        durationOverride: TimeInterval? = nil,
        shuffle: Bool? = nil
    ) {
        setSession(session)

        var playbackQueue = songs.isEmpty ? [song] : songs
        let selectedIndex: Int
        if let index = selectedQueueIndex, playbackQueue.indices.contains(index), playbackQueue[index].id == song.id {
            selectedIndex = index
        } else if let match = playbackQueue.firstIndex(where: { $0.id == song.id }) {
            selectedIndex = match
        } else {
            playbackQueue.insert(song, at: 0)
            selectedIndex = 0
        }

        // Another tap on the song that is still starting (and will play), from the same list and
        // at the same point, would only restart it. Any other request replaces the pending start.
        if isSwitchingTracks, wantsPlayback, shuffle == nil, selectedIndex == currentQueueIndex, currentSong?.id == song.id,
           abs(elapsed - startPosition) < 1,
           Self.haveSameSongIDs(queueBeforeShuffle ?? queue, playbackQueue) {
            return
        }

        let shouldShuffle = shuffle ?? isShuffleEnabled
        if shuffle != nil {
            repeatMode = .none
        }
        isShuffleEnabled = shouldShuffle
        restoredQueueIndex = nil
        if shouldShuffle {
            queueBeforeShuffle = playbackQueue
            replaceQueue(shuffledPlaybackQueue(from: playbackQueue, keeping: song))
        } else {
            queueBeforeShuffle = nil
            replaceQueue(playbackQueue)
        }

        start(
            song: song,
            session: session,
            autoplay: true,
            startPosition: startPosition,
            durationOverride: durationOverride,
            queueIndex: shouldShuffle ? 0 : selectedIndex
        )
    }

    func togglePlayPause() {
        adoptQueuedNextTrackIfAdvanced()
        // Waiting for data still counts as "playing" here, so a tap while buffering pauses.
        if isPlaying || engine.timeControlStatus != .paused {
            pause()
        } else {
            resume()
        }
    }

    func setPlaybackQualityPreferences(_ preferences: PlaybackQualityPreferences) {
        adoptQueuedNextTrackIfAdvanced()
        guard preferences != qualityPreferences else { return }
        let previousQuality = qualityPreferences.quality(for: networkKind)
        qualityPreferences = preferences

        // Only a change to the current network's quality can alter how the track is served.
        guard preferences.quality(for: networkKind) != previousQuality else { return }
        discardPreparedNextTrack()
        restartIfQualityChanged()
    }

    func seek(to progress: Double) {
        // The position was picked on the track that just ended, not on the one now playing.
        if adoptQueuedNextTrackIfAdvanced() { return }
        let target = max(0, min(1, progress)) * max(duration, 1)
        seek(toSeconds: target)
    }

    func seek(toElapsed seconds: TimeInterval) {
        seek(toSeconds: seconds)
    }

    func next() {
        // The engine has just moved on to the next track by itself: that's where 下一首 goes.
        if adoptQueuedNextTrackIfAdvanced() { return }
        playRelative(offset: 1, wrap: repeatMode == .all)
    }

    func previous() {
        // At the very end of a track the engine may have moved on already: that track becomes
        // current first, so 上一首 plays the one that ended from its start.
        adoptQueuedNextTrackIfAdvanced()
        // The queue saved from the last run, before anything has played: a song left partway
        // starts over, as a playing one would; otherwise go back a song.
        if currentSong == nil, let restoredQueueIndex {
            if restoredQueuePosition > 3 {
                playQueued(at: restoredQueueIndex)
            } else {
                playRelative(offset: -1, wrap: repeatMode == .all)
            }
            return
        }
        if elapsed > 3 {
            seek(toSeconds: 0)
            return
        }
        playRelative(offset: -1, wrap: repeatMode == .all)
    }

    private func toggleShuffle() {
        let reference = currentSong ?? restoredSong
        if isShuffleEnabled {
            if let originalQueue = queueBeforeShuffle {
                replaceQueue(originalQueue)
            }
            queueBeforeShuffle = nil
            isShuffleEnabled = false
        } else {
            guard !queue.isEmpty else { return }
            queueBeforeShuffle = queue
            replaceQueue(shuffledPlaybackQueue(from: queue, keeping: reference))
            isShuffleEnabled = true
        }
        updateQueueReference(to: reference)
        syncQueueSnapshots()
        syncRemoteCommandAvailability()
    }

    func playQueued(entryID: UUID) {
        adoptQueuedNextTrackIfAdvanced()
        guard let index = upcomingQueueSnapshot.firstIndex(where: { $0.id == entryID }) else { return }
        playQueued(at: index)
    }

    private func playQueued(at index: Int, autoplay: Bool = true) {
        guard queue.indices.contains(index), let session else { return }
        start(song: queue[index], session: session, autoplay: autoplay, queueIndex: index, usesPreparedTrack: true)
    }

    func playNext(_ song: EmbyAudioItem) {
        insertIntoUpcoming(song, offsetFromCurrent: 1)
    }

    func addToQueueEnd(_ song: EmbyAudioItem) {
        insertIntoUpcoming(song, offsetFromCurrent: nil)
    }

    func removeUpcomingQueueItem(at index: Int) {
        var removeIndex: Int
        if let currentIndex = currentQueueIndex ?? restoredQueueIndex {
            removeIndex = queue.index(after: currentIndex) + index
        } else {
            removeIndex = index
        }
        guard queueEntries.indices.contains(removeIndex) else { return }
        // The row is picked by its place in the list on screen; once a track the engine moved on
        // to becomes current, find it again by its entry.
        let entryID = queueEntries[removeIndex].id
        if adoptQueuedNextTrackIfAdvanced() {
            guard let index = queueEntries.firstIndex(where: { $0.id == entryID }),
                  index != currentQueueIndex else { return }
            removeIndex = index
        }

        var updated = queueEntries
        updated.remove(at: removeIndex)
        applyActiveQueue(updated.map(\.song), entries: updated)
    }

    func clearUpcomingQueue() {
        adoptQueuedNextTrackIfAdvanced()
        guard let currentIndex = currentQueueIndex ?? restoredQueueIndex else {
            applyActiveQueue([])
            return
        }
        applyActiveQueue(Array(queue[...currentIndex]))
    }

    func moveUpcomingQueueItem(from sourceIndex: Int, to destinationIndex: Int) {
        guard sourceIndex != destinationIndex else { return }

        let upcomingStart = upcomingQueueSnapshot.startIndex
        var source = upcomingStart + sourceIndex
        var destination = upcomingStart + destinationIndex
        guard upcomingQueueSnapshot.indices.contains(source),
              upcomingQueueSnapshot.indices.contains(destination) else { return }
        // The rows are picked by their place in the list on screen; once a track the engine moved
        // on to becomes current, find them again by their entries.
        let sourceID = upcomingQueueSnapshot[source].id
        let destinationID = upcomingQueueSnapshot[destination].id
        if adoptQueuedNextTrackIfAdvanced() {
            guard let newSource = upcomingQueueSnapshot.firstIndex(where: { $0.id == sourceID }),
                  let newDestination = upcomingQueueSnapshot.firstIndex(where: { $0.id == destinationID }),
                  newSource != newDestination else { return }
            source = newSource
            destination = newDestination
        }
        // Move the entry with its ID so SwiftUI animates the row instead of replacing its contents.
        var moved = queueEntries
        let entry = moved.remove(at: source)
        moved.insert(entry, at: destination)
        applyActiveQueue(moved.map(\.song), entries: moved)
    }

    func cyclePlaybackMode() {
        adoptQueuedNextTrackIfAdvanced()
        let nextRepeatMode: RepeatMode
        switch (repeatMode, isShuffleEnabled) {
        case (.none, false): nextRepeatMode = .all
        case (.all, _): nextRepeatMode = .one
        case (.one, _), (.none, true): nextRepeatMode = .none
        }
        let enablesShuffle = repeatMode == .one
        if isShuffleEnabled != enablesShuffle {
            toggleShuffle()
        }
        repeatMode = nextRepeatMode
        persistQueueSnapshot()
        syncRemoteCommandAvailability()
        // Shuffle reorders what follows, repeat-all wraps, repeat-one replays the current track.
        dropStalePreparedNextTrack()
    }

    func setSleepTimer(after duration: TimeInterval) {
        sleepTimerTask?.cancel()
        sleepTimerEndDate = Date().addingTimeInterval(duration)
        sleepTimerDuration = duration
        sleepTimerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: UInt64(max(duration, 0) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self.sleepTimerTask = nil
            self.sleepTimerEndDate = nil
            self.sleepTimerDuration = nil
            self.pause()
        }
    }

    func cancelSleepTimer() {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerEndDate = nil
        sleepTimerDuration = nil
    }

    func seek(toLyric line: LyricLine) {
        guard let time = line.time else { return }
        seek(toSeconds: time)
    }

    /// The player's actual position, read straight from AVPlayer. `elapsed` only
    /// updates every 0.5 s, which is too coarse for line-accurate lyrics. Without the track's own
    /// item in the engine (an item the engine let go of after it failed, a new engine after a
    /// media services reset), the engine's clock reads zero; `elapsed` is right then.
    var precisePlaybackTime: TimeInterval {
        guard let activeItem, engine.currentItem === activeItem else { return elapsed }
        let seconds = engine.currentTime().seconds
        guard seconds.isFinite, seconds >= 0 else { return elapsed }
        return duration > 0 ? min(seconds, duration) : seconds
    }

    /// Reads the song's embedded lyrics on demand (when the lyrics panel shows it), instead of
    /// opening another connection to the audio file for every track that plays. A load that
    /// failed (rather than finding no lyrics) runs again the next time the panel opens.
    func loadLyricsIfNeeded(for song: EmbyAudioItem) {
        guard lyricsSongId != song.id || lyricsNeedRetry, let session else { return }
        if song.netease != nil {
            loadNeteaseLyrics(for: song)
            return
        }
        loadEmbeddedLyrics(from: client.originalAudioStreamURL(for: song, session: session), songId: song.id)
    }

    /// How a stream is served, for Emby's session reports.
    private static func playbackReportMethod(for resource: AuthenticatedURL?) -> EmbyPlaybackReportMethod {
        guard let resource, EmbyClient.isTranscodeURL(resource.url) else { return .directStream }
        return .transcode
    }

    /// `continuesPlay` marks a restart of the song already playing (a reconnect, a retry, a fresh
    /// NetEase URL): the same listening, so `onSongStarted` isn't called for it again.
    private func start(
        song: EmbyAudioItem,
        session: EmbySession,
        autoplay: Bool,
        startPosition: TimeInterval = 0,
        durationOverride: TimeInterval? = nil,
        queueIndex: Int? = nil,
        continuesPlay: Bool = false,
        usesPreparedTrack: Bool = false
    ) {
        // Whatever this starts replaces the end of the track a fallback may still be waiting on.
        queuedAdvanceCheck?.cancel()
        queuedAdvanceCheck = nil
        // Moving on to the queue entry prepared ahead plays the stream opened for it. Any other
        // start (another song, a restart of this one) drops that stream.
        let prepared = usesPreparedTrack && startPosition == 0 && durationOverride == nil && !continuesPlay
            ? takePreparedNextTrack(for: song, queueIndex: queueIndex)
            : nil
        if prepared == nil {
            discardPreparedNextTrack(adoptingAdvance: false)
        }
        reportPlaybackStoppedIfNeeded(position: elapsed)
        sourceLookupTask?.cancel()
        sourceLookupTask = nil
        // This opens the stream on the network as it is now, at the current quality, so a
        // reconnect still waiting for a network change or for the buffer to run low has nothing
        // left to do.
        networkRecoveryTask?.cancel()
        networkRecoveryTask = nil
        hasPendingNetworkRecovery = false
        hasDeferredReconnect = false
        playsWhenRestored = false

        if currentSong?.id != song.id {
            currentPlaybackMedia = nil
            failedStreamCandidates = nil
        }
        if !continuesPlay || currentSong?.id != song.id {
            pendingSongStart = song
        }
        let previousIndex = currentQueueIndex ?? restoredQueueIndex
        if let queueIndex {
            currentQueueIndex = queueIndex
        } else if let previousIndex, queue.indices.contains(previousIndex), queue[previousIndex].id == song.id {
            currentQueueIndex = previousIndex
        } else {
            currentQueueIndex = queue.firstIndex { $0.id == song.id }
        }
        let normalizedStartPosition = max(0, startPosition)
        let knownDuration = max(song.duration, durationOverride ?? 0)
        let initialPosition = knownDuration > normalizedStartPosition
            ? min(normalizedStartPosition, max(knownDuration - 1, 0))
            : normalizedStartPosition
        isSwitchingTracks = true
        wantsPlayback = autoplay
        reconnectsOnResume = false
        currentSong = song
        restoredQueueIndex = nil
        restoredQueuePosition = 0
        hasPlaybackFailed = false
        elapsed = initialPosition
        duration = max(knownDuration, initialPosition)
        isPlaying = autoplay
        currentArtwork = nil
        // Restarting the same song (reconnect, retry) keeps its lyrics: the lyrics panel only
        // asks again when the song changes, so clearing them here left it stuck on "loading".
        if lyricsSongId != song.id {
            lyricsTask?.cancel()
            lyrics = []
            lyricsSongId = nil
            lyricsNeedRetry = false
            isLoadingLyrics = false
        }
        stallWatchdogTask?.cancel()
        stallWatchdogTask = nil
        isBuffering = true
        lastNowPlayingDuration = -1
        currentStreamURL = nil
        currentDurationOverride = durationOverride
        // A seek still in flight belonged to the previous item and can't land any more. Left
        // set, it froze the clock, kept the spinner up and set off the stall watchdog.
        if isSeeking { isSeeking = false }
        seekTarget = nil
        pendingSeekTarget = nil
        suppressTimeUpdatesUntil = .distantPast
        seekGeneration += 1
        lastPlaybackProgressReport = .distantPast
        isPlayingNeteaseTrial = false

        if let prepared {
            syncQueueSnapshots()
            startPreparedPlayback(prepared)
            loadArtwork(for: song, session: session)
            syncNowPlaying(force: true)
            syncRemoteCommandAvailability()
            prefetchUpcomingMediaDetails()
            return
        }

        if song.netease != nil {
            syncQueueSnapshots()
            openNeteasePlayback(song: song)
            loadArtwork(for: song, session: session)
            syncNowPlaying(force: true)
            syncRemoteCommandAvailability()
            prefetchUpcomingMediaDetails()
            return
        }

        syncQueueSnapshots()
        let media = currentPlaybackMedia ?? mediaDetailsCache[song.id] ?? song
        if media.sourceBitrate == nil, media.mediaSources == nil, currentPlaybackMedia == nil,
           qualityPreferences.quality(for: networkKind).bitrate != nil {
            // Whether to transcode depends on the file's bitrate, which this item doesn't carry.
            engine.pause()
            engine.replaceCurrentItem(with: nil)
            activeItem = nil
            currentStreamURL = nil
            sourceLookupTask = Task { [weak self, client] in
                let details = try? await client.fetchItems(
                    itemIds: [song.id], session: session, includesMediaSources: true
                ).first
                guard let self, !Task.isCancelled, self.session == session else { return }
                self.sourceLookupTask = nil
                if let details {
                    self.cacheMediaDetails([details])
                }
                // A scrub during the lookup moved `elapsed`; a pause cleared `wantsPlayback`.
                self.openPlayback(media: details ?? song, session: session, startPosition: self.elapsed)
            }
        } else {
            openPlayback(media: media, session: session, startPosition: initialPosition)
        }
        loadArtwork(for: song, session: session)
        syncNowPlaying(force: true)
        syncRemoteCommandAvailability()
        prefetchUpcomingMediaDetails()
    }

    private func openPlayback(media: EmbyAudioItem, session: EmbySession, startPosition: TimeInterval) {
        currentPlaybackMedia = media
        let playSessionId = UUID().uuidString
        currentPlaySessionId = playSessionId
        currentTranscodeBitrate = transcodeBitrate(for: media)
        streamLocalServerURL = networkKind == .localNetwork ? localServerURL : nil
        let candidates = client.playbackURLCandidates(
            for: media,
            session: session,
            playSessionId: playSessionId,
            transcodeBitrate: currentTranscodeBitrate,
            localServerURL: streamLocalServerURL
        )
        // A reconnect carries on after the sources that already failed for this song.
        let failedKeys: Set<String> = failedStreamCandidates?.songId == media.id
            ? failedStreamCandidates?.keys ?? []
            : []
        let remaining = candidates.filter { !failedKeys.contains(Self.candidateKey($0)) }
        streamCandidates = remaining.isEmpty ? candidates : remaining
        streamCandidateIndex = 0

        // Only a track that is about to play takes the audio session (pausing other apps' audio).
        if wantsPlayback {
            audioSession.activate()
        }
        let initialURL = streamCandidates.first
        currentPlaybackReportMethod = Self.playbackReportMethod(for: initialURL)
        replaceCurrentItem(with: initialURL, startAt: startPosition, candidateIndex: 0)
        reportPlaybackStarted(position: startPosition)
    }

    private func cacheMediaDetails(_ items: [EmbyAudioItem]) {
        // Only the next few songs are needed at a time; start over rather than grow without bound.
        if mediaDetailsCache.count > 100 {
            mediaDetailsCache.removeAll()
        }
        for item in items {
            mediaDetailsCache[item.id] = item
        }
    }

    /// Looks up the file details of the next few Emby songs in the background, so starting one
    /// doesn't wait on the lookup in `start`. Only needed while the quality may transcode.
    private func prefetchUpcomingMediaDetails() {
        mediaPrefetchTask?.cancel()
        mediaPrefetchTask = nil
        guard let session,
              qualityPreferences.quality(for: networkKind).bitrate != nil,
              let currentQueueIndex else { return }

        var upcoming = Array(queue.dropFirst(currentQueueIndex + 1).prefix(3))
        if upcoming.count < 3, repeatMode == .all {
            upcoming += queue.prefix(3 - upcoming.count)
        }
        let ids = Set(upcoming.filter { song in
            song.netease == nil && song.sourceBitrate == nil && song.mediaSources == nil
                && mediaDetailsCache[song.id] == nil
        }.map(\.id))
        guard !ids.isEmpty else { return }

        mediaPrefetchTask = Task { [weak self, client] in
            // Leave the connection to the track that is starting first.
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled,
                  let details = try? await client.fetchItems(
                      itemIds: Array(ids), session: session, includesMediaSources: true
                  ),
                  !Task.isCancelled, let self, self.session == session else { return }
            self.mediaPrefetchTask = nil
            self.cacheMediaDetails(details)
        }
    }

    // MARK: Next-track preload

    #if DEBUG
    /// For tests: the entry after the current one counts as prepared, with a stream never opened.
    func markNextTrackPreparedForTesting() {
        guard let target = currentNextTrackTarget() else { return }
        discardPreparedNextTrack(adoptingAdvance: false)
        let song = queueEntries[target.queueIndex].song
        let resource = AuthenticatedURL(url: URL(string: "https://preload.example.test/next")!)
        nextTrackPreload.beginIfDue(target, remaining: NextTrackPreload.leadTime, canPrepare: true)
        _ = nextTrackPreload.markReady(target, now: Date())
        preparedNextTrack = PreparedNextTrack(
            target: target,
            song: song,
            media: song,
            resource: resource,
            asset: AVURLAsset(url: resource.url),
            candidates: [resource],
            playSessionId: UUID().uuidString,
            transcodeBitrate: nil,
            localServerURL: nil,
            neteasePlayback: nil
        )
    }

    /// For tests: what the prepared next track was prepared for.
    var preparedNextTrackTarget: NextTrackPreload.Target? {
        preparedNextTrack?.target
    }

    /// For tests: changes whenever the queue file has to be written again.
    var queueRevisionForTesting: UUID {
        queueRevision
    }

    /// For tests: a write of the queue file is waiting to go out.
    var hasPendingQueueWriteForTesting: Bool {
        pendingQueueWrite != nil
    }
    #endif
    //
    // About 20 s before the current track ends, the entry that follows it is opened the way
    // `start` would open it (sources for this network and quality, or a NetEase stream URL), and
    // its first source is loaded far enough to know it plays. Once the current item is loaded to
    // its end, the next one waits in the engine's queue and follows it without a gap; otherwise
    // the end of the track swaps it in. When anything goes wrong, the track starts the usual way.

    /// Runs on each periodic tick: drops a prepared next track that no longer fits, starts
    /// preparing one near the end of the track, and queues it once the current item allows.
    private func updateNextTrackPreload() {
        let next = currentNextTrackTarget()
        if nextTrackPreload.isStale(comparedWith: next, now: Date()) {
            discardPreparedNextTrack()
        }
        let remaining = remainingPlaybackTime
        if let target = nextTrackPreload.beginIfDue(next, remaining: remaining, canPrepare: canPrepareNextTrack) {
            prepareNextTrack(target)
        }
        queuePreparedNextTrackIfPossible(remaining: remaining)
    }

    /// Drops the prepared next track once the queue or a mode change means another entry (or
    /// none) plays next. A change that leaves the next entry where it was keeps it.
    private func dropStalePreparedNextTrack() {
        guard nextTrackPreload.isStale(comparedWith: currentNextTrackTarget(), now: Date()) else { return }
        discardPreparedNextTrack()
    }

    /// Drops the prepared next track: the preparation in flight, its stream and its place in the
    /// engine's queue. `adoptingAdvance` first makes a queued track the engine has already moved
    /// on to the current one, so it isn't left playing behind the player's back.
    private func discardPreparedNextTrack(adoptingAdvance: Bool = true) {
        if adoptingAdvance {
            adoptQueuedNextTrackIfAdvanced()
        }
        nextTrackPreparation?.cancel()
        nextTrackPreparation = nil
        nextTrackExpiry?.cancel()
        nextTrackExpiry = nil
        preparedNextTrack = nil
        nextTrackPreload.reset()
        dequeuePreparedNextItem()
        stopPreparedTranscode()
    }

    /// Ends the server transcode a dropped preparation may have started. Nothing was reported for
    /// that play session, so it isn't a stopped report: that would touch the play history.
    private func stopPreparedTranscode() {
        guard let transcode = preparedTranscode else { return }
        preparedTranscode = nil
        Task { [client] in
            try? await client.stopTranscoding(playSessionId: transcode.playSessionId, session: transcode.session)
        }
    }

    /// Drops the prepared track once it is too old to use. Ticks check that while playing; this
    /// covers a pause too, when there are none.
    private func scheduleNextTrackExpiry() {
        nextTrackExpiry?.cancel()
        nextTrackExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(NextTrackPreload.maximumAge + 1))
            guard !Task.isCancelled, let self else { return }
            self.nextTrackExpiry = nil
            self.dropStalePreparedNextTrack()
        }
    }

    /// Takes the prepared track's item out of the engine's queue, so nothing follows on by
    /// itself. The track stays prepared.
    private func dequeuePreparedNextItem() {
        guard let item = queuedNextItem else { return }
        queuedNextItem = nil
        engine.actionAtItemEnd = .pause
        // Already current means the engine moved on to it; the caller replaces it.
        if engine.currentItem !== item, engine.items().contains(where: { $0 === item }) {
            engine.remove(item)
        }
    }

    /// What starting the queue entry at `index` now would be prepared for.
    private func preloadTarget(at index: Int) -> NextTrackPreload.Target? {
        guard queueEntries.indices.contains(index) else { return nil }
        let entry = queueEntries[index]
        return NextTrackPreload.Target(
            queueIndex: index,
            entryID: entry.id,
            songID: entry.song.id,
            repeatMode: repeatMode,
            isShuffleEnabled: isShuffleEnabled,
            route: currentStreamRoute
        )
    }

    /// The entry that plays when the current track ends, under the current modes and network.
    /// Nil at the end of the queue and on repeat-one.
    private func currentNextTrackTarget() -> NextTrackPreload.Target? {
        guard currentSong != nil, let currentQueueIndex,
              let index = NextTrackPreload.nextIndex(
                  after: currentQueueIndex, queueCount: queueEntries.count, repeatMode: repeatMode
              ) else { return nil }
        return preloadTarget(at: index)
    }

    /// The network and quality songs stream at now, as `openPlayback` picks them.
    private var currentStreamRoute: NextTrackPreload.Route {
        NextTrackPreload.Route(
            networkKind: networkKind,
            localServerURL: networkKind == .localNetwork ? localServerURL : nil,
            quality: qualityPreferences.quality(for: networkKind)
        )
    }

    /// Time left in the current item by its own clock, or by the known duration until it has one.
    private var remainingPlaybackTime: TimeInterval {
        let itemDuration = engine.currentItem?.duration.seconds ?? .nan
        let position = engine.currentTime().seconds
        if itemDuration.isFinite, itemDuration > 0, position.isFinite {
            return itemDuration - position
        }
        return duration - elapsed
    }

    /// Whether the current track plays steadily enough to open another stream beside it, on a
    /// network that has settled.
    private var canPrepareNextTrack: Bool {
        session != nil && currentSong != nil && wantsPlayback && !hasPlaybackFailed
            && currentStreamURL != nil && sourceLookupTask == nil
            && !isSwitchingTracks && !isSeeking
            && isNetworkAvailable && !hasPendingNetworkRecovery && !isDetectingLocalServer
            && engine.timeControlStatus == .playing
    }

    private func prepareNextTrack(_ target: NextTrackPreload.Target) {
        guard let session, queue.indices.contains(target.queueIndex) else {
            nextTrackPreload.markFailed(target)
            return
        }
        let song = queue[target.queueIndex]
        nextTrackPreparation?.cancel()
        nextTrackPreparation = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let prepared = await self?.makePreparedNextTrack(song: song, target: target, session: session)
            guard !Task.isCancelled, let self else { return }
            self.nextTrackPreparation = nil
            guard let prepared else {
                print("[Player] Could not prepare the next track; it starts when this one ends")
                self.nextTrackPreload.markFailed(target)
                self.stopPreparedTranscode()
                return
            }
            // Dropped meanwhile (a seek, a queue change) means it's no longer wanted.
            if self.nextTrackPreload.markReady(target, now: Date()) {
                self.preparedNextTrack = prepared
                self.scheduleNextTrackExpiry()
            } else {
                self.stopPreparedTranscode()
            }
        }
    }

    /// Opens the stream `start` would open for `song`, without playing it: its sources for this
    /// network and quality (Emby) or its stream URL (NetEase), then the first of them far enough
    /// to know it plays. Nil when that doesn't work out.
    private func makePreparedNextTrack(
        song: EmbyAudioItem,
        target: NextTrackPreload.Target,
        session: EmbySession
    ) async -> PreparedNextTrack? {
        if song.netease != nil {
            guard let netease,
                  let playback = try? await netease.playback(for: song),
                  !Task.isCancelled,
                  playback.kind != .unavailable,
                  let url = playback.url else { return nil }
            let resource = AuthenticatedURL(url: url)
            guard let asset = try? await Self.loadPlayableAsset(resource), !Task.isCancelled else { return nil }
            return PreparedNextTrack(
                target: target,
                song: song,
                media: song,
                resource: resource,
                asset: asset,
                candidates: [resource],
                playSessionId: UUID().uuidString,
                transcodeBitrate: nil,
                localServerURL: nil,
                neteasePlayback: playback
            )
        }

        // Whether to transcode depends on the file's bitrate, as in `start`.
        var media = (currentSong?.id == song.id ? currentPlaybackMedia : nil) ?? mediaDetailsCache[song.id] ?? song
        if media.sourceBitrate == nil, media.mediaSources == nil, target.route.quality.bitrate != nil {
            let details = try? await client.fetchItems(
                itemIds: [song.id], session: session, includesMediaSources: true
            ).first
            guard !Task.isCancelled, self.session == session else { return nil }
            if let details {
                cacheMediaDetails([details])
                media = details
            }
        }
        // The network may have changed during the lookup.
        guard currentStreamRoute == target.route else { return nil }

        let playSessionId = UUID().uuidString
        let bitrate = transcodeBitrate(for: media)
        let candidates = client.playbackURLCandidates(
            for: media,
            session: session,
            playSessionId: playSessionId,
            transcodeBitrate: bitrate,
            localServerURL: target.route.localServerURL
        )
        // As in `openPlayback`: sources that already failed for this song come last. Only a
        // one-song queue on repeat-all can follow a song with itself.
        let failedKeys: Set<String> = failedStreamCandidates?.songId == media.id
            ? failedStreamCandidates?.keys ?? []
            : []
        let remaining = candidates.filter { !failedKeys.contains(Self.candidateKey($0)) }
        let ordered = remaining.isEmpty ? candidates : remaining
        guard let resource = ordered.first else { return nil }
        let localServer = target.route.localServerURL
        let isLocal = localServer.map { Self.serverKey(resource.url) == Self.serverKey($0) } ?? false
        if EmbyClient.isTranscodeURL(resource.url) {
            // Ended on the server that runs it should the track not be played.
            var server = session
            if isLocal, let localServer {
                server = EmbySession(
                    serverURL: localServer,
                    userId: session.userId,
                    username: session.username,
                    accessToken: session.accessToken,
                    serverId: session.serverId
                )
            }
            preparedTranscode = (playSessionId, server)
        }
        let asset: AVURLAsset?
        do {
            asset = try await Self.loadPlayableAsset(resource)
        } catch {
            // The server stopped answering at its local address: later tracks go through its
            // public address, as after a failing stream, and this one is prepared again there.
            if isLocal, !Task.isCancelled, localServerURL == localServer, Self.isConnectionFailure(error) {
                print("[Player] Local server didn't answer while preparing the next track")
                forgetLocalServer()
            }
            return nil
        }
        guard let asset, !Task.isCancelled else { return nil }
        return PreparedNextTrack(
            target: target,
            song: song,
            media: media,
            resource: resource,
            asset: asset,
            candidates: ordered,
            playSessionId: playSessionId,
            transcodeBitrate: bitrate,
            localServerURL: target.route.localServerURL,
            neteasePlayback: nil
        )
    }

    /// Opens `resource` far enough to know it plays (an HLS stream's playlist, a file's header),
    /// so starting it later doesn't wait for that. Nil when it can't be played.
    private nonisolated static func loadPlayableAsset(
        _ resource: AuthenticatedURL
    ) async throws -> sending AVURLAsset? {
        let asset = AVURLAsset(url: resource.url, options: resource.playbackAssetOptions)
        return try await asset.load(.isPlayable) ? asset : nil
    }

    private func makePlayerItem(asset: AVURLAsset) -> AVPlayerItem {
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 45
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = true
        return item
    }

    /// Whether the prepared stream is one that already failed for its song since it was opened.
    private func preparedStreamHasFailed(_ prepared: PreparedNextTrack) -> Bool {
        guard let failed = failedStreamCandidates, failed.songId == prepared.song.id else { return false }
        return failed.keys.contains(Self.candidateKey(prepared.resource))
    }

    /// Hands over the prepared next track for starting the entry at `queueIndex`: only when it
    /// was prepared for that entry under the current modes and network, and is still fresh.
    func takePreparedNextTrack(for song: EmbyAudioItem, queueIndex: Int?) -> PreparedNextTrack? {
        guard let prepared = preparedNextTrack,
              let queueIndex,
              let target = preloadTarget(at: queueIndex),
              target.songID == song.id,
              nextTrackPreload.canStart(target, now: Date()),
              !preparedStreamHasFailed(prepared) else { return nil }
        preparedNextTrack = nil
        nextTrackPreload.reset()
        nextTrackExpiry?.cancel()
        nextTrackExpiry = nil
        // It plays now: its own reports cover its play session from here.
        preparedTranscode = nil
        return prepared
    }

    /// `openPlayback` / `beginNeteasePlayback` for a prepared track: the same state, sources and
    /// reports, with the stream that is already open.
    private func startPreparedPlayback(_ prepared: PreparedNextTrack) {
        currentPlaybackMedia = prepared.media
        currentPlaySessionId = prepared.playSessionId
        currentTranscodeBitrate = prepared.transcodeBitrate
        streamLocalServerURL = prepared.localServerURL
        streamCandidates = prepared.candidates
        streamCandidateIndex = 0
        if let playback = prepared.neteasePlayback {
            neteaseSkipCount = 0
            if playback.kind == .trial {
                // A preview is its own short file; its length is the track's.
                isPlayingNeteaseTrial = true
                elapsed = 0
                if let clipDuration = playback.duration {
                    duration = clipDuration
                }
            }
            currentPlaybackReportMethod = .directStream
        } else {
            currentPlaybackReportMethod = Self.playbackReportMethod(for: prepared.resource)
        }
        // Only a track that is about to play takes the audio session (pausing other apps' audio).
        if wantsPlayback {
            audioSession.activate()
        }
        replaceCurrentItem(with: prepared.resource, startAt: 0, candidateIndex: 0, prepared: prepared)
        reportPlaybackStarted(position: 0)
    }

    /// Makes the prepared track's item the engine's current one: already there when the engine
    /// moved on to it by itself, one step on when it waits in the queue (keeping what it has
    /// loaded), otherwise a new item on the stream opened ahead.
    private func installPreparedItem(_ prepared: PreparedNextTrack) -> AVPlayerItem {
        var reused: AVPlayerItem?
        if let advanced = advancedPreparedItem, engine.currentItem === advanced {
            reused = advanced
        } else if let queued = queuedNextItem, engine.items().contains(where: { $0 === queued }) {
            if engine.currentItem !== queued {
                engine.advanceToNextItem()
            }
            if engine.currentItem === queued {
                reused = queued
            }
        }
        advancedPreparedItem = nil
        queuedNextItem = nil
        engine.actionAtItemEnd = .pause

        let item: AVPlayerItem
        if let reused {
            item = reused
        } else {
            item = makePlayerItem(asset: prepared.asset)
            engine.replaceCurrentItem(with: item)
        }
        // Nothing else may follow on by itself.
        for leftover in engine.items() where leftover !== item {
            engine.remove(leftover)
        }
        observeStatus(of: item)
        observeBuffering(of: item)
        // A queued item can have got ready (or failed) before it was watched. Handled once the
        // switch is done, like a status change the observer reports.
        if item.status != .unknown {
            Task { @MainActor [weak self] in
                self?.handleStatusChange(of: item)
            }
        }
        return item
    }

    /// Puts the prepared track into the engine's queue behind the current item, so the engine
    /// goes on to it without a gap. Only once the current item is loaded to its end: the engine
    /// moves on by itself, and a connection failing before then could make it move on early.
    private func queuePreparedNextTrackIfPossible(remaining: TimeInterval) {
        guard queuedNextItem == nil,
              let prepared = preparedNextTrack,
              nextTrackPreload.canStart(prepared.target, now: Date()),
              !preparedStreamHasFailed(prepared),
              wantsPlayback, !hasPlaybackFailed, !isSeeking, !isSwitchingTracks,
              engine.timeControlStatus != .paused,
              let currentItem = activeItem,
              engine.currentItem === currentItem,
              currentItem.status == .readyToPlay,
              engine.items().count == 1 else { return }
        let bufferedUntil = currentItem.loadedTimeRanges
            .map { $0.timeRangeValue.end.seconds }
            .filter(\.isFinite)
            .max()
        guard NextTrackPreload.canQueueBehindCurrent(
            bufferedUntil: bufferedUntil,
            itemDuration: currentItem.duration.seconds,
            remaining: remaining
        ) else { return }

        let item = makePlayerItem(asset: prepared.asset)
        guard engine.canInsert(item, after: currentItem) else { return }
        engine.insert(item, after: currentItem)
        engine.actionAtItemEnd = .advance
        queuedNextItem = item
    }

    /// The engine moved on to the queued next track by itself at the end of the current one: it
    /// becomes the current track, as the end of a track makes the next one otherwise. Returns
    /// whether that happened.
    @discardableResult
    private func adoptQueuedNextTrackIfAdvanced() -> Bool {
        guard let queued = queuedNextItem, engine.currentItem === queued else { return false }
        queuedNextItem = nil
        engine.actionAtItemEnd = .pause
        advancedPreparedItem = queued
        moveOnFromEndedTrack()
        // Normally the start above took it over. If nothing did (nothing plays next any more),
        // don't leave it playing behind the player's back.
        if let stray = advancedPreparedItem {
            advancedPreparedItem = nil
            if engine.currentItem === stray {
                engine.pause()
                engine.replaceCurrentItem(with: nil)
                activeItem = nil
            }
        }
        return true
    }

    /// The engine's current item changed. Mostly this player changed it; otherwise the engine
    /// moved on to the queued next track, or let go of the current track's item, which the queue
    /// player does with an item that failed. Failover then runs as for the item's own failure.
    private func handleEngineCurrentItemChange() {
        if adoptQueuedNextTrackIfAdvanced() { return }
        guard let activeItem, engine.currentItem !== activeItem else { return }
        // An item that played to its end is handled by the end of the track, not as a failure.
        let position = activeItem.currentTime().seconds
        let itemDuration = activeItem.duration.seconds
        let reachedEnd = position.isFinite && itemDuration.isFinite && itemDuration > 0
            && position >= itemDuration - 0.5
        guard activeItem.status == .failed || !reachedEnd else { return }
        print("[Player] The engine let go of the current item; failing over")
        handleFailure(of: activeItem, error: activeItem.error)
    }

    /// The current track ended with the next one queued, and the engine hasn't moved on to it
    /// yet. It normally does at once; if it still hasn't after a moment (the queued item was
    /// dropped), the next track starts the usual way.
    private func waitForQueuedAdvance() {
        let endedItem = activeItem
        let generation = seekGeneration
        let playSessionId = currentPlaySessionId
        queuedAdvanceCheck?.cancel()
        queuedAdvanceCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.queuedAdvanceCheck = nil
            if self.adoptQueuedNextTrackIfAdvanced() { return }
            // Nothing has moved the track on since it ended (a seek, a restart, another song, a
            // pause, a failure), and the engine is still at its end or has let go of it.
            guard self.seekGeneration == generation,
                  self.currentPlaySessionId == playSessionId,
                  self.activeItem === endedItem,
                  self.engine.currentItem == nil || self.engine.currentItem === endedItem,
                  self.wantsPlayback, !self.hasPlaybackFailed, !self.isSwitchingTracks else { return }
            self.dequeuePreparedNextItem()
            self.moveOnFromEndedTrack()
        }
    }

    /// NetEase hands out a short-lived stream URL per request, so each start asks for one.
    /// Like the Emby source lookup above, pausing or seeking meanwhile applies once it arrives.
    private func openNeteasePlayback(song: EmbyAudioItem) {
        engine.pause()
        engine.replaceCurrentItem(with: nil)
        activeItem = nil
        currentStreamURL = nil
        streamCandidates = []
        streamCandidateIndex = 0
        streamLocalServerURL = nil
        currentTranscodeBitrate = nil
        currentPlaybackMedia = song
        currentPlaybackReportMethod = .directStream

        guard let netease else {
            failNeteasePlayback(message: "云音乐不可用")
            return
        }
        sourceLookupTask = Task { [weak self] in
            let outcome: Result<NeteasePlayback, Error>
            do {
                outcome = .success(try await netease.playback(for: song))
            } catch {
                outcome = .failure(error)
            }
            guard let self, !Task.isCancelled, self.currentSong == song else { return }
            self.sourceLookupTask = nil
            switch outcome {
            case .success(let playback):
                self.beginNeteasePlayback(playback, startPosition: self.elapsed)
            case .failure(let error):
                self.failNeteasePlayback(message: NeteaseStore.message(for: error))
            }
        }
    }

    private func beginNeteasePlayback(_ playback: NeteasePlayback, startPosition: TimeInterval) {
        guard playback.kind != .unavailable, let url = playback.url else {
            skipUnplayableNeteaseTrack()
            return
        }
        neteaseSkipCount = 0
        currentPlaySessionId = UUID().uuidString
        var position = startPosition
        if playback.kind == .trial {
            // A preview is its own short file; positions in the full song don't apply to it.
            isPlayingNeteaseTrial = true
            position = 0
            elapsed = 0
            if let clipDuration = playback.duration {
                duration = clipDuration
            }
        }
        let resource = AuthenticatedURL(url: url)
        streamCandidates = [resource]
        // Only a track that is about to play takes the audio session (pausing other apps' audio).
        if wantsPlayback {
            audioSession.activate()
        }
        replaceCurrentItem(with: resource, startAt: position, candidateIndex: 0)
        reportPlaybackStarted(position: position)
    }

    /// No stream for this track (no rights, or taken down). While playing through a queue, move
    /// on like the official app does, but stop after trying every track once.
    private func skipUnplayableNeteaseTrack() {
        neteaseSkipCount += 1
        if wantsPlayback,
           neteaseSkipCount < queue.count,
           let currentIndex = currentQueueIndex,
           queue.indices.contains(currentIndex + 1) || repeatMode == .all {
            print("[Player] NetEase track has no playable stream; skipping")
            playRelative(offset: 1, wrap: repeatMode == .all)
            return
        }
        neteaseSkipCount = 0
        failNeteasePlayback(message: "这首歌暂时无法播放")
    }

    private func failNeteasePlayback(message: String) {
        print("[Player] NetEase playback failed: \(message)")
        engine.pause()
        isPlaying = false
        isBuffering = false
        if isSeeking { isSeeking = false }
        hasPlaybackFailed = true
        isSwitchingTracks = false
        syncNowPlaying(force: true)
    }

    /// Loads `resource` and starts it once it's at `startTime`, if playback is still wanted then.
    /// With `prepared`, the item comes from the stream opened ahead for it (`resource` is its URL).
    private func replaceCurrentItem(
        with resource: AuthenticatedURL?,
        startAt startTime: TimeInterval? = nil,
        candidateIndex: Int? = nil,
        prepared: PreparedNextTrack? = nil
    ) {
        guard let resource else {
            print("[Player] No playable Emby URL for current item.")
            handleAllSourcesFailed()
            return
        }

        if let candidateIndex {
            streamCandidateIndex = candidateIndex
        }
        currentStreamURL = resource

        let item: AVPlayerItem
        if let prepared {
            item = installPreparedItem(prepared)
        } else {
            // Nothing queued may follow on by itself from the item being replaced.
            dequeuePreparedNextItem()
            let asset = AVURLAsset(url: resource.url, options: resource.playbackAssetOptions)
            item = makePlayerItem(asset: asset)
            observeStatus(of: item)
            observeBuffering(of: item)
            engine.replaceCurrentItem(with: item)
        }
        activeItem = item

        if let startTime, startTime > 0 {
            let clampedStartTime = max(0, startTime)
            let generation = seekGeneration
            isSeeking = true
            updateStallWatchdog()
            item.seek(
                to: CMTime(seconds: clampedStartTime, preferredTimescale: 600),
                toleranceBefore: .zero,
                toleranceAfter: .zero
            ) { [weak self] _ in
                Task { @MainActor in
                    // The user may have moved on to another track before this seek finished.
                    guard let self, self.activeItem === item else { return }
                    self.isSwitchingTracks = false
                    // A scrub made meanwhile owns the position and starts playback when it lands.
                    guard self.seekGeneration == generation else { return }
                    self.elapsed = clampedStartTime
                    self.pendingSeekTarget = clampedStartTime
                    self.suppressTimeUpdatesUntil = Date().addingTimeInterval(0.8)
                    self.isSeeking = false
                    self.beginPlaybackIfWanted()
                    self.syncNowPlaying(force: true)
                }
            }
        } else {
            // Starting from the top: a seek pending on the previous item can't land any more.
            if isSeeking { isSeeking = false }
            seekTarget = nil
            pendingSeekTarget = nil
            beginPlaybackIfWanted()
            isSwitchingTracks = false
        }
    }

    /// Called when a deferred step (a seek landing, a source lookup, a fallback) is done. Reads
    /// the intent now rather than when the step began: a pause tapped meanwhile wins, and so
    /// does a failure shown meanwhile.
    private func beginPlaybackIfWanted() {
        guard wantsPlayback, !hasPlaybackFailed else { return }
        engine.play()
        isPlaying = true
    }

    private func resume() {
        wantsPlayback = true
        if sourceLookupTask != nil {
            isPlaying = true
            return
        }
        // Nothing has played since launch: continue the queue saved from the last run. This is
        // also what the lock screen, headphones and CarPlay play commands land on.
        guard let currentSong else {
            // Take the audio session now rather than after the source lookup: a play from the
            // lock screen may have woken the app in the background.
            if restoredSong != nil {
                audioSession.activate()
            } else if queueRestoreTask != nil {
                // Right at launch the saved song may not be read yet; it plays once it is.
                playsWhenRestored = true
                return
            }
            resumeRestoredQueue()
            return
        }
        // The track failed (e.g. the network dropped): restart it where it stopped.
        if hasPlaybackFailed {
            retryFailedPlayback()
            return
        }
        // The queue played to the end and the session was reported stopped: play the track
        // again from the start under a new Emby play session instead of resuming at the end.
        if currentPlaySessionId == nil, let session {
            // Honour a scrub made after the end; otherwise start over.
            let isAtEnd = elapsed >= max(duration - 1, 0)
            start(song: currentSong, session: session, autoplay: true, startPosition: isAtEnd ? 0 : elapsed)
            return
        }
        if reconnectsOnResume {
            reconnectCurrentTrack()
            return
        }
        audioSession.activate()
        engine.play()
        isPlaying = true
        syncNowPlaying(force: true)
        reportPlaybackProgress(force: true)
    }

    private func pause() {
        // A track the engine has just moved on to by itself is the one being paused.
        adoptQueuedNextTrackIfAdvanced()
        wantsPlayback = false
        playsWhenRestored = false
        // Nothing follows on by itself while paused; the next track is queued again once playing.
        dequeuePreparedNextItem()
        engine.pause()
        isPlaying = false
        syncNowPlaying(force: true)
        reportPlaybackProgress(force: true, isPaused: true)
        // Remember where we paused so the next launch can resume from here.
        persistQueueSnapshot()
    }

    /// Arms an 8 s timer whenever a network stream is waiting for data or a seek hasn't landed.
    /// A connection that died with the network (e.g. Wi-Fi to cellular) otherwise leaves the
    /// player waiting forever: no sound, frozen clock, until the next track.
    private func updateStallWatchdog() {
        let mayBeStuck = currentStreamURL != nil
            && (engine.timeControlStatus == .waitingToPlayAtSpecifiedRate || isSeeking)
        guard mayBeStuck else {
            stallWatchdogTask?.cancel()
            stallWatchdogTask = nil
            return
        }
        guard stallWatchdogTask == nil else { return }

        let watchedItem = activeItem
        stallWatchdogTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self else { return }
            self.stallWatchdogTask = nil
            guard self.activeItem === watchedItem else { return }
            self.recoverFromStall()
        }
    }

    private func recoverFromStall() {
        guard let currentSong,
              engine.timeControlStatus == .waitingToPlayAtSpecifiedRate || isSeeking else { return }
        // A network change is about to rebuild the stream anyway (offline, it can't).
        guard !hasPendingNetworkRecovery || !isNetworkAvailable else { return }
        // The buffer a network change left the stream playing from ran dry before a tick caught
        // it running low: that's the reconnect it was waiting for, not a stall of its own.
        if hasDeferredReconnect {
            runDeferredReconnect()
            return
        }

        // Two reconnects in a row per song; after that, show the failure (tap play or a network
        // change retries) instead of looping. The count clears once the song plays smoothly.
        let attempts = (stallRecovery?.songId == currentSong.id ? stallRecovery?.attempts ?? 0 : 0) + 1
        stallRecovery = (currentSong.id, attempts)
        stallRecoverySettledSince = nil
        guard attempts <= 2 else {
            handleAllSourcesFailed()
            return
        }
        print("[Player] Playback stalled; reconnecting (attempt \(attempts))")
        // Stuck at the local address: the server stopped answering there, so continue through
        // its public address and check the local network again.
        if let currentStreamURL, isLocalCandidate(currentStreamURL) {
            markCandidateFailed(currentStreamURL, for: currentSong)
            forgetLocalServer()
        }
        reconnectCurrentTrack()
    }

    /// Clears the stall reconnect count once the song has played smoothly for 30 s, so a long
    /// audiobook survives any number of separate network drops rather than only two.
    private func clearStallRecoveryIfSettled() {
        guard let stallRecovery else { return }
        guard engine.timeControlStatus == .playing, currentSong?.id == stallRecovery.songId else {
            stallRecoverySettledSince = nil
            return
        }
        let now = Date()
        guard let settledSince = stallRecoverySettledSince else {
            stallRecoverySettledSince = now
            return
        }
        if now.timeIntervalSince(settledSince) >= 30 {
            self.stallRecovery = nil
            stallRecoverySettledSince = nil
        }
    }

    /// Rebuilds the current track's stream at the current position (or `position`), picking the
    /// source and quality for the network we're on now.
    private func reconnectCurrentTrack(at position: TimeInterval? = nil) {
        guard let currentSong, let session else { return }
        let position = position
            ?? (isSeeking ? (pendingSeekTarget ?? seekTarget ?? elapsed) : precisePlaybackTime)
        start(
            song: currentSong,
            session: session,
            autoplay: wantsPlayback,
            startPosition: position,
            durationOverride: currentDurationOverride,
            continuesPlay: true
        )
    }

    /// Called when the network comes back or changes (e.g. Wi-Fi to cellular, another Wi-Fi).
    /// The stream's connection belonged to the old network and is dead, and the quality setting
    /// for the new network should apply now rather than from the next track.
    private func scheduleNetworkRecovery() {
        hasPendingNetworkRecovery = true
        networkRecoveryTask?.cancel()
        networkRecoveryTask = Task { [weak self] in
            // Path updates arrive in bursts while the interfaces switch over.
            try? await Task.sleep(for: .seconds(1))
            // On Wi-Fi, give the local-server check a few more seconds: its answer runs the
            // recovery itself (`applyLocalServerDetection`), so the track restarts only once.
            for _ in 0..<8 {
                guard !Task.isCancelled, self?.isDetectingLocalServer == true else { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
            guard !Task.isCancelled, let self, self.hasPendingNetworkRecovery else { return }
            self.performNetworkRecovery()
        }
    }

    private func performNetworkRecovery() {
        hasPendingNetworkRecovery = false
        networkRecoveryTask?.cancel()
        networkRecoveryTask = nil
        // A failed track is the retry path's: restarted if it was playing, otherwise left to the
        // next play tap.
        if hasPlaybackFailed {
            if wantsPlayback { retryFailedPlayback() }
            return
        }
        // No play session means the queue ended; the next play tap starts the track over,
        // so reconnecting would only open a stream near its end and a new Emby session.
        guard currentSong != nil, currentPlaySessionId != nil, currentStreamURL != nil else { return }
        // A paused track is rebuilt by the next play tap instead.
        guard wantsPlayback else {
            reconnectsOnResume = true
            return
        }
        // A track playing from a long buffer carries on from it across the change; the
        // reconnect waits until that runs low.
        reconnectWhenBufferRunsLow(reason: "network change")
    }

    // MARK: Deferred reconnect

    /// Reconnects the playing track for a network or quality change: at once, unless it plays
    /// from a buffer that reaches well past the change (`DeferredReconnect`). Then it keeps
    /// playing from that buffer and the reconnect waits until it runs low; a stall, a failure of
    /// the stream or a seek past the buffer runs it sooner, and a track change or any other
    /// start makes it unnecessary. Restarting at once made a dropout and a rebuffer on every
    /// Wi-Fi↔cellular handoff.
    private func reconnectWhenBufferRunsLow(reason: String) {
        let isPlayingSteadily = wantsPlayback && !hasPlaybackFailed && !isSeeking && !isSwitchingTracks
            && sourceLookupTask == nil && engine.timeControlStatus == .playing
        if isPlayingSteadily, let item = activeItem, engine.currentItem === item, item.status == .readyToPlay,
           DeferredReconnect.canDefer(bufferedAhead: bufferedAhead(in: item), isPlaying: true) {
            if !hasDeferredReconnect {
                print("[Player] \(reason): playing on from the buffer; reconnecting once it runs low")
            }
            hasDeferredReconnect = true
            return
        }
        reconnectCurrentTrack()
    }

    /// Runs on each periodic tick: the reconnect put off by a network or quality change runs once
    /// less than `DeferredReconnect.reconnectBelow` is buffered ahead, unless the buffer already
    /// reaches the end of the track (then the next track starts on the new network). Returns
    /// whether it ran.
    private func runDeferredReconnectIfDue() -> Bool {
        guard hasDeferredReconnect, wantsPlayback, !isSwitchingTracks, !isSeeking, sourceLookupTask == nil,
              let item = activeItem, engine.currentItem === item,
              DeferredReconnect.isDue(bufferedAhead: bufferedAhead(in: item), remaining: remainingPlaybackTime)
        else { return false }
        runDeferredReconnect()
        return true
    }

    private func runDeferredReconnect(at position: TimeInterval? = nil) {
        guard hasDeferredReconnect else { return }
        hasDeferredReconnect = false
        print("[Player] Reconnecting for the earlier network or quality change")
        // `start` drops the prepared next track too, as a reconnect at once would have.
        reconnectCurrentTrack(at: position)
    }

    /// Seconds of `item` loaded ahead of `position` (its current time by default), or nil when
    /// nothing loaded covers that position.
    private func bufferedAhead(in item: AVPlayerItem, at position: TimeInterval? = nil) -> TimeInterval? {
        let ranges = item.loadedTimeRanges.compactMap { value -> ClosedRange<TimeInterval>? in
            let range = value.timeRangeValue
            let start = range.start.seconds
            let end = range.end.seconds
            guard start.isFinite, end.isFinite, end >= start else { return nil }
            return start...end
        }
        return DeferredReconnect.bufferedAhead(of: position ?? item.currentTime().seconds, in: ranges)
    }

    /// Restarts the failed track where it stopped, playing: a play tap, or the network coming
    /// back while playback is wanted.
    private func retryFailedPlayback() {
        guard hasPlaybackFailed, let currentSong, let session else { return }
        start(
            song: currentSong,
            session: session,
            autoplay: true,
            startPosition: elapsed,
            durationOverride: currentDurationOverride,
            continuesPlay: true
        )
    }

    /// Every stream candidate failed. A NetEase song first gets one fresh stream URL; otherwise
    /// the failure shows, and the next play tap (or the network coming back) retries every
    /// source from the same position.
    private func handleAllSourcesFailed() {
        if let currentSong, currentSong.netease != nil, let session {
            let attempts = (neteaseURLRefresh?.songId == currentSong.id ? neteaseURLRefresh?.attempts ?? 0 : 0) + 1
            neteaseURLRefresh = (currentSong.id, attempts)
            if attempts <= 1 {
                // Most likely the URL expired (e.g. after a long pause): ask NetEase for a new one.
                print("[Player] NetEase stream failed; requesting a new URL")
                start(
                    song: currentSong,
                    session: session,
                    autoplay: wantsPlayback,
                    startPosition: elapsed,
                    durationOverride: currentDurationOverride,
                    continuesPlay: true
                )
                return
            }
        }

        failedStreamCandidates = nil
        // The retry path restarts the track on the network as it is then.
        hasDeferredReconnect = false
        // A failed track doesn't reach its end, so nothing should follow on from it.
        discardPreparedNextTrack(adoptingAdvance: false)
        // Stop the engine too, so a stream that later recovers on its own can't start playing
        // behind a "failed" UI. A seek that never landed (the stall watchdog's case) would
        // otherwise leave the spinner up.
        engine.pause()
        isPlaying = false
        isSeeking = false
        isBuffering = false
        hasPlaybackFailed = true
        isSwitchingTracks = false
        syncNowPlaying(force: true)
        checkSessionAfterPlaybackFailure()
    }

    /// Every source of an Emby track failed. That's what an expired or revoked token looks like
    /// too, and retrying can't fix it: one light signed-in request tells it from a network
    /// failure, and the store then asks to sign in again.
    private func checkSessionAfterPlaybackFailure() {
        guard let session, let currentSong, currentSong.netease == nil,
              isNetworkAvailable, authorizationCheck == nil else { return }
        authorizationCheck = Task { [weak self, client] in
            let isAuthorized = await client.isSessionAuthorized(session)
            guard let self, !Task.isCancelled else { return }
            self.authorizationCheck = nil
            guard isAuthorized == false, self.session == session else { return }
            print("[Player] The server no longer accepts this session's token")
            self.onSessionUnauthorized?(session, true)
        }
    }

    private func stopPlaybackForConfigurationChange(persistsQueue: Bool = true) {
        discardPreparedNextTrack(adoptingAdvance: false)
        queuedAdvanceCheck?.cancel()
        queuedAdvanceCheck = nil
        // Reports already queued still go out, in order; only new ones stop.
        reportPlaybackStoppedIfNeeded(position: elapsed)
        sourceLookupTask?.cancel()
        sourceLookupTask = nil
        mediaPrefetchTask?.cancel()
        mediaPrefetchTask = nil
        currentPlaybackMedia = nil
        artworkTask?.cancel()
        lyricsTask?.cancel()
        stallWatchdogTask?.cancel()
        stallWatchdogTask = nil
        networkRecoveryTask?.cancel()
        networkRecoveryTask = nil
        hasPendingNetworkRecovery = false
        hasDeferredReconnect = false
        stallRecovery = nil
        stallRecoverySettledSince = nil
        failedStreamCandidates = nil
        pendingSongStart = nil
        neteaseURLRefresh = nil
        neteaseSkipCount = 0
        isPlayingNeteaseTrial = false
        hasPlaybackFailed = false
        shouldResumeAfterInterruption = false
        wantsPlayback = false
        reconnectsOnResume = false

        engine.pause()
        engine.replaceCurrentItem(with: nil)
        activeItem = nil
        isPlaying = false
        isSeeking = false
        isSwitchingTracks = false
        isBuffering = false
        currentSong = nil
        currentQueueIndex = nil
        currentArtwork = nil
        currentStreamURL = nil
        streamCandidates = []
        streamCandidateIndex = 0
        streamLocalServerURL = nil
        currentDurationOverride = nil
        seekTarget = nil
        pendingSeekTarget = nil
        suppressTimeUpdatesUntil = .distantPast
        seekGeneration += 1
        elapsed = 0
        duration = 0
        lyrics = []
        lyricsSongId = nil
        lyricsNeedRetry = false
        isLoadingLyrics = false
        lastNowPlayingDuration = -1
        syncQueueSnapshots(persists: persistsQueue)
        syncNowPlaying(force: true)
        syncRemoteCommandAvailability()
    }

    private func seek(toSeconds seconds: TimeInterval) {
        // The engine had already moved on to the next track: the position was for the one before.
        if adoptQueuedNextTrackIfAdvanced() { return }
        // The track's end moves with the seek; the next track is prepared again once it's near.
        discardPreparedNextTrack(adoptingAdvance: false)
        let clamped = max(0, min(seconds, max(duration, 0)))
        if sourceLookupTask != nil {
            elapsed = clamped
            persistQueueSnapshot()
            syncNowPlaying(force: true)
            return
        }
        guard currentStreamURL != nil else { return }
        // A network change left the stream on a connection that's gone, kept only while the
        // buffer lasts. A seek past what's buffered would wait on that connection until the
        // watchdog gave up: reconnect at the new position instead.
        if hasDeferredReconnect, let item = activeItem, engine.currentItem === item {
            let itemDuration = item.duration.seconds
            let remaining = (itemDuration.isFinite && itemDuration > 0 ? itemDuration : duration) - clamped
            if DeferredReconnect.isDue(bufferedAhead: bufferedAhead(in: item, at: clamped), remaining: remaining) {
                elapsed = clamped
                syncNowPlaying(force: true)
                runDeferredReconnect(at: clamped)
                return
            }
        }

        seekGeneration += 1
        let generation = seekGeneration

        let currentItem = activeItem
        let targetTime = CMTime(seconds: clamped, preferredTimescale: 600)
        isSeeking = true
        updateStallWatchdog()
        seekTarget = clamped
        pendingSeekTarget = clamped
        suppressTimeUpdatesUntil = Date().addingTimeInterval(1.0)
        elapsed = clamped
        syncNowPlaying(force: true)
        reportPlaybackProgress(force: true, position: clamped)
        engine.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard let self,
                      self.seekGeneration == generation,
                      self.activeItem === currentItem else { return }
                guard finished else {
                    let actualElapsed = self.playbackElapsed(for: self.engine.currentTime().seconds)
                    self.elapsed = actualElapsed
                    self.seekTarget = nil
                    self.pendingSeekTarget = nil
                    self.isSeeking = false
                    self.syncNowPlaying(force: true)
                    self.reportPlaybackProgress(force: true, position: actualElapsed)
                    return
                }
                self.beginPlaybackIfWanted()
                self.elapsed = clamped
                self.pendingSeekTarget = clamped
                self.suppressTimeUpdatesUntil = Date().addingTimeInterval(0.8)
                self.isSeeking = false
                self.syncNowPlaying(force: true)
                self.reportPlaybackProgress(force: true, position: clamped)
            }
        }
    }

    private func playRelative(offset: Int, wrap: Bool, autoplay: Bool = true) {
        // Before anything has played since launch, the restored queue's place is the current one,
        // so 上一首 and 下一首 work on the saved queue too.
        guard let currentIndex = currentQueueIndex ?? restoredQueueIndex,
              let targetIndex = NextTrackPreload.entryIndex(
                  from: currentIndex, offset: offset, queueCount: queue.count, wraps: wrap
              ) else { return }
        playQueued(at: targetIndex, autoplay: autoplay)
    }

    private func handleTrackEnded() {
        guard !isSwitchingTracks else { return }
        // The track played out from its buffer: a reconnect still waiting for that buffer to run
        // low has nothing left to do. Whatever comes next starts on the network as it is now.
        hasDeferredReconnect = false
        // The next track waits in the engine's queue: the engine moves on to it by itself, and
        // it becomes the current track once it has.
        if queuedNextItem != nil {
            if !adoptQueuedNextTrackIfAdvanced() {
                waitForQueuedAdvance()
            }
            return
        }
        moveOnFromEndedTrack()
    }

    /// What follows the end of the current track: the same track on repeat-one, else the next
    /// entry (the first again on repeat-all), else a stop at the end of the queue.
    private func moveOnFromEndedTrack() {
        if repeatMode == .one {
            // Each loop is a play of its own: report this one finished and open a new play
            // session, or Emby's play count (and 最常播放) never counts the repeats. NetEase
            // tracks report nothing to Emby, so they just replay the same stream, unless the
            // engine has already moved on from it.
            guard let currentSong, let session,
                  currentSong.netease == nil || advancedPreparedItem != nil else {
                seek(toSeconds: 0)
                return
            }
            reportPlaybackStoppedIfNeeded(position: duration)
            start(
                song: currentSong,
                session: session,
                autoplay: true,
                durationOverride: currentDurationOverride,
                queueIndex: currentQueueIndex
            )
            return
        }

        let before = currentPlaySessionId
        let indexBefore = currentQueueIndex
        // The same rule the next-track preload prepares by.
        if let currentIndex = currentQueueIndex,
           let nextIndex = NextTrackPreload.nextIndex(
               after: currentIndex, queueCount: queue.count, repeatMode: repeatMode
           ) {
            playQueued(at: nextIndex)
        }
        if currentQueueIndex == indexBefore, currentPlaySessionId == before {
            wantsPlayback = false
            isPlaying = false
            syncNowPlaying(force: true)
            reportPlaybackStoppedIfNeeded(position: duration)
        }
    }

    /// The item's status and its failed-to-play-to-end notification can both report one
    /// failure; only the first moves on to the next source.
    private func handleFailure(of item: AVPlayerItem, error: Error?) {
        guard item === activeItem, item !== failedItem else { return }
        failedItem = item
        handleItemFailure(error)
    }

    private func handleItemFailure(_ error: Error?) {
        let message = error?.localizedDescription ?? "unknown error"
        print("[Player] AVPlayerItem failed: \(message)")

        // A network change left this stream playing from its buffer on a connection that's
        // gone. Its failure is that connection's, not the source's: reconnect on the network as
        // it is now rather than giving up on this source.
        if hasDeferredReconnect {
            runDeferredReconnect()
            return
        }

        guard let currentSong, streamCandidates.indices.contains(streamCandidateIndex) else {
            handleAllSourcesFailed()
            return
        }
        let failedCandidate = streamCandidates[streamCandidateIndex]
        markCandidateFailed(failedCandidate, for: currentSong)

        var nextIndex = streamCandidateIndex + 1
        if isLocalCandidate(failedCandidate), Self.isConnectionFailure(error) {
            // The server stopped answering at its local address. Its other URLs there would each
            // time out in turn, so go straight to its public address and check the network again.
            while nextIndex < streamCandidates.count, isLocalCandidate(streamCandidates[nextIndex]) {
                nextIndex += 1
            }
            forgetLocalServer()
        }
        guard nextIndex < streamCandidates.count else {
            handleAllSourcesFailed()
            return
        }

        isBuffering = true
        currentPlaybackReportMethod = Self.playbackReportMethod(for: streamCandidates[nextIndex])
        print("[Player] Retrying with fallback stream URL \(nextIndex + 1)/\(streamCandidates.count)")
        replaceCurrentItem(
            with: streamCandidates[nextIndex],
            startAt: elapsed,
            candidateIndex: nextIndex
        )
    }

    /// Remembers that `resource` failed for `song`, so reconnects skip it.
    private func markCandidateFailed(_ resource: AuthenticatedURL, for song: EmbyAudioItem) {
        var keys: Set<String> = failedStreamCandidates?.songId == song.id
            ? failedStreamCandidates?.keys ?? []
            : []
        keys.insert(Self.candidateKey(resource))
        failedStreamCandidates = (song.id, keys)
    }

    /// Whether `resource` points at the server's local address rather than the one signed in with.
    private func isLocalCandidate(_ resource: AuthenticatedURL) -> Bool {
        guard let streamLocalServerURL, let session else { return false }
        let server = Self.serverKey(resource.url)
        return server == Self.serverKey(streamLocalServerURL) && server != Self.serverKey(session.serverURL)
    }

    /// The server stopped answering at its local address: later tracks go through its public
    /// address until a fresh check finds it there again.
    private func forgetLocalServer() {
        guard localServerURL != nil else { return }
        localServerURL = nil
        discardPreparedNextTrack()
        detectLocalServer()
    }

    /// Scheme, host and port: which server a URL talks to.
    private static func serverKey(_ url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? ""
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(url.host()?.lowercased() ?? ""):\(port)"
    }

    /// A stream URL without its query, which changes with every attempt's play session id.
    private static func candidateKey(_ resource: AuthenticatedURL) -> String {
        serverKey(resource.url) + resource.url.path()
    }

    /// Whether `error`, or an error it wraps, says the server couldn't be reached at all, as
    /// opposed to refusing this one URL.
    private static func isConnectionFailure(_ error: Error?) -> Bool {
        let urlCodes: Set<URLError.Code> = [.cannotConnectToHost, .cannotFindHost, .timedOut, .networkConnectionLost]
        let posixCodes: Set<Int> = [
            Int(ECONNREFUSED), Int(ETIMEDOUT), Int(EHOSTUNREACH), Int(EHOSTDOWN), Int(ENETUNREACH)
        ]
        var current = error.map { $0 as NSError }
        for _ in 0..<5 {
            guard let nsError = current else { return false }
            if nsError.domain == NSURLErrorDomain, urlCodes.contains(URLError.Code(rawValue: nsError.code)) {
                return true
            }
            if nsError.domain == NSPOSIXErrorDomain, posixCodes.contains(nsError.code) {
                return true
            }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    private func shuffledPlaybackQueue(from songs: [EmbyAudioItem], keeping current: EmbyAudioItem?) -> [EmbyAudioItem] {
        var shuffled = songs.shuffled()
        guard let current else { return shuffled }
        if let index = shuffled.firstIndex(where: { $0.id == current.id }) {
            shuffled.remove(at: index)
        }
        shuffled.insert(current, at: 0)
        return shuffled
    }

    private func replaceQueue(_ songs: [EmbyAudioItem], entries: [PlaybackQueueEntry]? = nil) {
        // Any queue set here replaces the one song read ahead at launch.
        restoredQueueIsProvisional = false
        if let entries {
            queue = songs
            queueEntries = entries
        } else if songs.isEmpty {
            queue = songs
            queueEntries = []
        } else if queueEntries.count == songs.count, Self.haveSameSongIDs(songs, queue) {
            // The same list again (another tap in it): each entry keeps its ID where it is,
            // without matching thousands of songs up one by one.
            queue = songs
            queueEntries = zip(queueEntries, songs).map { PlaybackQueueEntry(id: $0.id, song: $1) }
        } else {
            queue = songs
            var previousIDs = Dictionary(grouping: queueEntries.reversed(), by: { $0.song.id })
                .mapValues { $0.map(\.id) }
            queueEntries = songs.map { song in
                PlaybackQueueEntry(id: previousIDs[song.id]?.popLast() ?? UUID(), song: song)
            }
        }
    }

    /// Whether two queues list the same songs in the same order. Nil (no queue) only matches nil.
    private static func haveSameSongIDs(_ lhs: [EmbyAudioItem]?, _ rhs: [EmbyAudioItem]?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (lhs?, rhs?):
            return lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.id == $1.id }
        default:
            return false
        }
    }

    private func applyActiveQueue(_ songs: [EmbyAudioItem], entries: [PlaybackQueueEntry]? = nil) {
        let reference = currentSong ?? restoredSong
        if isShuffleEnabled {
            reconcileOriginalQueue(with: songs)
        }
        let oldIndex = currentQueueIndex ?? restoredQueueIndex
        let activeID = oldIndex.flatMap { queueEntries.indices.contains($0) ? queueEntries[$0].id : nil }
        replaceQueue(songs, entries: entries)
        if let activeID, let index = queueEntries.firstIndex(where: { $0.id == activeID }) {
            if currentSong != nil { currentQueueIndex = index } else { restoredQueueIndex = index }
        } else {
            updateQueueReference(to: reference)
        }
        syncQueueSnapshots()
        syncRemoteCommandAvailability()
        dropStalePreparedNextTrack()
    }

    private func updateQueueReference(to reference: EmbyAudioItem?) {
        let previousIndex = currentQueueIndex ?? restoredQueueIndex
        let index = reference.flatMap { song in
            if let previousIndex, queue.indices.contains(previousIndex), queue[previousIndex].id == song.id {
                return previousIndex
            }
            return queue.firstIndex { $0.id == song.id }
        }
        if currentSong != nil {
            currentQueueIndex = index
        } else {
            restoredQueueIndex = index
        }
    }

    private func reconcileOriginalQueue(with activeSongs: [EmbyAudioItem]) {
        guard var originalQueue = queueBeforeShuffle else { return }

        let activeIds = Set(activeSongs.map(\.id))
        originalQueue.removeAll { !activeIds.contains($0.id) }

        var originalIds = Set(originalQueue.map(\.id))
        for song in activeSongs where !originalIds.contains(song.id) {
            originalQueue.append(song)
            originalIds.insert(song.id)
        }

        queueBeforeShuffle = originalQueue
    }

    private func insertIntoUpcoming(_ song: EmbyAudioItem, offsetFromCurrent: Int?) {
        adoptQueuedNextTrackIfAdvanced()
        guard song.id != currentSong?.id else { return }
        guard song.id != restoredSong?.id else { return }
        var entries = queueEntries
        guard let index = currentQueueIndex ?? restoredQueueIndex, entries.indices.contains(index) else {
            var songs = queue
            songs.append(song)
            applyActiveQueue(songs)
            return
        }

        let currentID = entries[index].id
        entries.removeAll { $0.song.id == song.id }
        guard let baseIndex = entries.firstIndex(where: { $0.id == currentID }) else { return }
        let insertionIndex: Int
        if let offsetFromCurrent {
            insertionIndex = min(baseIndex + offsetFromCurrent, entries.endIndex)
        } else {
            insertionIndex = entries.endIndex
        }
        entries.insert(PlaybackQueueEntry(id: UUID(), song: song), at: insertionIndex)
        applyActiveQueue(entries.map(\.song), entries: entries)
    }

    private func syncQueueSnapshots(persists: Bool = true) {
        let start = (currentQueueIndex ?? restoredQueueIndex).map { $0 + 1 } ?? queue.startIndex
        upcomingQueueSnapshot = queueEntries[start...]
        if persists {
            persistQueueSnapshot()
        }
        // Until something plays, the restored song stands in for the current one on the lock
        // screen, so queue changes before then are reflected there.
        if currentSong == nil {
            syncNowPlaying(force: true)
        }
    }

    /// Reads the queue saved for this account in two steps. The small state file comes first:
    /// its current song is playable at once (from the lock screen, headphones or CarPlay right
    /// after launch) while the queue, and the library snapshot its songs are looked up in, are
    /// still being read.
    private func restorePlaybackQueueSnapshot(store: PlaybackQueueSnapshotStore, account: EmbyAccountStorage?) {
        let generation = queueSessionGeneration
        queueRestoreTask?.cancel()
        queueRestoreTask = Task { [weak self] in
            guard self?.queueSessionGeneration == generation else { return }
            let state = await withCheckedContinuation { continuation in
                queuePersistenceQueue.async {
                    account?.migrateLegacyFiles(PlaybackQueueSnapshotStore.fileNames)
                    continuation.resume(returning: store.loadState())
                }
            }
            guard !Task.isCancelled, self?.queueSessionGeneration == generation else { return }
            if let state {
                self?.applyRestoredCurrentSong(state)
                self?.playIfRequestedDuringRestore()
            }
            let snapshot = await withCheckedContinuation { continuation in
                queuePersistenceQueue.async {
                    continuation.resume(returning: store.load())
                }
            }
            guard !Task.isCancelled, let self, self.queueSessionGeneration == generation else { return }
            self.queueRestoreTask = nil
            self.applyRestoredQueueSnapshot(snapshot)
            self.playIfRequestedDuringRestore()
            self.syncRemoteCommandAvailability()
        }
        // While it reads, a play command is taken (and kept for when the song is read) rather
        // than turned down for having nothing to play.
        syncRemoteCommandAvailability()
    }

    /// A play command came in before the saved song was read: it plays now that it is (when
    /// there turned out to be one).
    private func playIfRequestedDuringRestore() {
        guard playsWhenRestored else { return }
        playsWhenRestored = false
        guard currentSong == nil, restoredSong != nil else { return }
        resume()
    }

    /// The current song saved with the state, before the queue is read: it stands alone in the
    /// queue, as the restored song, until the saved queue takes its place.
    private func applyRestoredCurrentSong(_ state: PlaybackQueueSnapshotStore.State) {
        guard let song = state.currentSong, song.id == state.currentSongID,
              queue.isEmpty, currentSong == nil else { return }
        replaceQueue([song])
        restoredQueueIsProvisional = true
        isShuffleEnabled = state.isShuffleEnabled
        repeatMode = state.repeatMode
        restoredQueueIndex = 0
        restoredQueuePosition = max(state.currentPosition ?? 0, 0)
        syncQueueSnapshots(persists: false)
        syncRemoteCommandAvailability()
        if let session {
            loadArtwork(for: song, session: session)
        }
    }

    private func applyRestoredQueueSnapshot(_ snapshot: PlaybackQueueSnapshot?) {
        let replacesProvisional = restoredQueueIsProvisional
        // From here the queue is saved as it is: with nothing more read, the song read ahead is
        // the whole queue.
        restoredQueueIsProvisional = false
        guard let snapshot, !snapshot.queue.isEmpty else { return }
        if replacesProvisional, currentSong != nil {
            adoptRestoredQueueAroundCurrentSong(snapshot)
            return
        }
        // Playback started from another list before the snapshot finished loading; that queue wins.
        guard currentSong == nil, queue.isEmpty || replacesProvisional else { return }

        replaceQueue(snapshot.queue)
        // The modes read ahead with the current song are the latest, and may have been changed since.
        if !replacesProvisional {
            isShuffleEnabled = snapshot.isShuffleEnabled
            repeatMode = snapshot.repeatMode
        }
        queueBeforeShuffle = isShuffleEnabled ? snapshot.queueBeforeShuffle : nil
        if let index = snapshot.currentQueueIndex, queue.indices.contains(index),
           queue[index].id == snapshot.currentSongID {
            restoredQueueIndex = index
        } else {
            restoredQueueIndex = snapshot.currentSongID.flatMap { id in queue.firstIndex { $0.id == id } }
        }
        restoredQueuePosition = restoredQueueIndex == nil ? 0 : max(snapshot.currentPosition ?? 0, 0)
        adoptRestoredRevision(of: snapshot)

        syncQueueSnapshots(persists: false)
        syncRemoteCommandAvailability()
        // The lock screen and Control Center show the restored song, paused, with its artwork.
        if let song = restoredSong, let session {
            loadArtwork(for: song, session: session)
        }
    }

    /// The song read ahead at launch started playing before the saved queue was read: the saved
    /// queue takes the place of the one-song queue, with the playing song where it had it.
    private func adoptRestoredQueueAroundCurrentSong(_ snapshot: PlaybackQueueSnapshot) {
        guard let currentSong, queue.count == 1, queue.first?.id == currentSong.id else { return }
        let index: Int
        if let saved = snapshot.currentQueueIndex, snapshot.queue.indices.contains(saved),
           snapshot.queue[saved].id == currentSong.id {
            index = saved
        } else if let found = snapshot.queue.firstIndex(where: { $0.id == currentSong.id }) {
            index = found
        } else {
            return
        }
        replaceQueue(snapshot.queue)
        queueBeforeShuffle = isShuffleEnabled ? snapshot.queueBeforeShuffle : nil
        currentQueueIndex = index
        adoptRestoredRevision(of: snapshot)
        syncQueueSnapshots()
        syncNowPlaying(force: true)
        syncRemoteCommandAvailability()
        dropStalePreparedNextTrack()
        prefetchUpcomingMediaDetails()
    }

    /// The restored queue is the one saved: nothing to write until it changes, unless it was read
    /// from an older format, which the next save writes again in the current one.
    private func adoptRestoredRevision(of snapshot: PlaybackQueueSnapshot) {
        queueSavedWithoutLibrary = false
        guard let revision = snapshot.queueRevision else { return }
        queueRevision = revision
        scheduledQueueRevision = snapshot.version >= PlaybackQueueSnapshotStore.currentVersion ? revision : nil
    }

    /// The song the restored queue was on when the app last ran, before anything has played.
    var restoredSong: EmbyAudioItem? {
        guard currentSong == nil, let restoredQueueIndex else { return nil }
        return queue[restoredQueueIndex]
    }

    /// Continues the queue saved from the last run, at the saved song and position. Returns
    /// false when there's nothing to resume, so callers can fall back to starting something new.
    @discardableResult
    func resumeRestoredQueue() -> Bool {
        guard let song = restoredSong, let session else { return false }
        start(
            song: song, session: session, autoplay: true,
            startPosition: restoredQueuePosition, queueIndex: restoredQueueIndex
        )
        return true
    }

    /// Saves the queue and current position right away, e.g. on pause or when backgrounding.
    func savePlaybackStateNow() {
        guard !queue.isEmpty else { return }
        persistQueueSnapshot()
        flushQueueSnapshot()
    }

    /// Schedules a save of the queue's state (current song, position, modes) and, when the order of
    /// songs changed since the last one, of the queue itself. Both are encoded and written on
    /// `queuePersistenceQueue`, in order; this only captures the values.
    private func persistQueueSnapshot() {
        guard let store = queueSnapshotStore else { return }
        // The song read ahead at launch would be saved over the queue it stands in for.
        guard !restoredQueueIsProvisional else { return }
        guard !queue.isEmpty else {
            clearQueueSnapshot()
            return
        }

        let revision = queueRevision
        let index = currentQueueIndex ?? restoredQueueIndex
        let state = PlaybackQueueSnapshotStore.State(
            queueRevision: revision,
            currentSongID: index.map { queue[$0].id },
            currentQueueIndex: index,
            currentPosition: currentSong != nil ? elapsed : restoredQueuePosition,
            isShuffleEnabled: isShuffleEnabled,
            repeatMode: repeatMode,
            currentSong: index.map { queue[$0] }
        )
        // Library songs are saved by ID once the library is there to look them up in. A queue
        // saved before, every song whole, is saved again once it is.
        let libraryFilter = libraryItemFilter?()
        if revision != scheduledQueueRevision || (queueSavedWithoutLibrary && libraryFilter != nil) {
            scheduledQueueRevision = revision
            queueSavedWithoutLibrary = libraryFilter == nil
            let savedQueue = queue
            let savedQueueBeforeShuffle = queueBeforeShuffle
            pendingQueueWrite = {
                store.saveQueue(
                    queue: savedQueue,
                    queueBeforeShuffle: savedQueueBeforeShuffle,
                    checkpoint: state,
                    isLibraryItem: libraryFilter
                )
            }
        }

        pendingStateWrite = {
            store.saveState(state)
        }

        // Coalesce bursts (play() and start() both sync the queue) into a single write.
        queuePersistTask?.cancel()
        queuePersistTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.flushQueueSnapshot()
        }
    }

    /// Writes any pending queue snapshot now, e.g. when the app moves to the background.
    func flushQueueSnapshot() {
        queuePersistTask?.cancel()
        queuePersistTask = nil
        let writeQueue = pendingQueueWrite
        let writeState = pendingStateWrite
        let revision = scheduledQueueRevision
        let generation = queueSessionGeneration
        pendingQueueWrite = nil
        pendingStateWrite = nil
        guard writeQueue != nil || writeState != nil else { return }
        queuePersistenceQueue.async { [weak self] in
            if let writeQueue, !writeQueue() {
                Task { @MainActor [weak self] in
                    guard let self, self.queueSessionGeneration == generation,
                          self.scheduledQueueRevision == revision else { return }
                    self.scheduledQueueRevision = nil
                }
            } else {
                writeState?()
            }
        }
    }

    private func clearQueueSnapshot() {
        queuePersistTask?.cancel()
        queuePersistTask = nil
        pendingQueueWrite = nil
        pendingStateWrite = nil
        scheduledQueueRevision = nil
        guard let store = queueSnapshotStore else { return }
        queuePersistenceQueue.async {
            store.clear()
        }
    }

    private func configureRemoteCommands() {
        remoteCommands.onPlay = { [weak self] in
            Task { @MainActor in self?.resume() }
        }
        remoteCommands.onPause = { [weak self] in
            Task { @MainActor in self?.pause() }
        }
        remoteCommands.onTogglePlayPause = { [weak self] in
            Task { @MainActor in self?.togglePlayPause() }
        }
        remoteCommands.onNext = { [weak self] in
            Task { @MainActor in self?.next() }
        }
        remoteCommands.onPrevious = { [weak self] in
            Task { @MainActor in self?.previous() }
        }
        remoteCommands.onSeek = { [weak self] seconds in
            Task { @MainActor in self?.seek(toSeconds: seconds) }
        }
        remoteCommands.onSkip = { [weak self] offset in
            Task { @MainActor in
                guard let self, !self.adoptQueuedNextTrackIfAdvanced() else { return }
                self.seek(toSeconds: self.precisePlaybackTime + offset)
            }
        }
    }

    /// The observers that belong to the engine itself. A new engine (after a media services reset)
    /// gets them again; `removeEngineObservers` takes them off the old one first.
    private func configureEngineObservers() {
        timeControlStatusObserver = engine.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.syncPlaybackStateFromEngine(forceNowPlaying: true) }
        }

        // The engine moves on to a queued next track by itself at the end of the current one.
        currentItemObserver = engine.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.handleEngineCurrentItemChange() }
        }

        timeObserver = engine.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            // Delivered on the main queue: handle the tick now instead of a task per tick.
            MainActor.assumeIsolated {
                guard let self else { return }
                self.handlePeriodicTime(time)
            }
        }
    }

    /// Takes the engine's own observers, and those of its current item, off it. The periodic one
    /// can only be removed from the engine that added it.
    private func removeEngineObservers() {
        timeControlStatusObserver?.invalidate()
        timeControlStatusObserver = nil
        currentItemObserver?.invalidate()
        currentItemObserver = nil
        if let timeObserver {
            engine.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        itemStatusObserver?.invalidate()
        itemStatusObserver = nil
        itemPlaybackBufferEmptyObserver?.invalidate()
        itemPlaybackBufferEmptyObserver = nil
        itemPlaybackLikelyToKeepUpObserver?.invalidate()
        itemPlaybackLikelyToKeepUpObserver = nil
    }

    /// Notifications about items, from any player: registered once, they outlive an engine.
    private func configureItemObservers() {
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let finishedItemId = (notification.object as? AVPlayerItem).map(ObjectIdentifier.init) else {
                return
            }

            MainActor.assumeIsolated {
                // With the next track queued, the engine may already have moved on to it; the item
                // that ended is still this player's current one until it's taken over.
                guard let self,
                      let activeItem = self.activeItem,
                      ObjectIdentifier(activeItem) == finishedItemId else { return }
                self.handleTrackEnded()
            }
        }

        playbackStalledObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let itemId = (notification.object as? AVPlayerItem).map(ObjectIdentifier.init) else {
                return
            }

            Task { @MainActor in
                self?.handlePlaybackStalled(for: itemId)
            }
        }

        // A stream that breaks off partway (e.g. its connection drops) reports here, not
        // always through the item's status.
        failedToPlayToEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let itemId = (notification.object as? AVPlayerItem).map(ObjectIdentifier.init) else {
                return
            }
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error

            MainActor.assumeIsolated {
                guard let self,
                      let activeItem = self.activeItem,
                      ObjectIdentifier(activeItem) == itemId else { return }
                self.handleFailure(of: activeItem, error: error)
            }
        }
    }

    private func configureAudioSessionObservers() {
        let notificationCenter = NotificationCenter.default

        interruptionObserver = notificationCenter.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor in
                self?.handleInterruption(rawType: rawType, rawOptions: rawOptions)
            }
        }

        routeChangeObserver = notificationCenter.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor in
                self?.handleRouteChange(rawReason: rawReason)
            }
        }

        // The system's audio service restarted, which happens around Bluetooth and CarPlay.
        mediaServicesResetObserver = notificationCenter.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleMediaServicesReset()
            }
        }
    }

    /// After a media services reset every player object from before is dead: play did nothing
    /// until the app was relaunched. The audio session is set up again, the engine is replaced
    /// with a new one carrying the same observers, and the current track opens again where it
    /// was, playing or paused as it was.
    private func handleMediaServicesReset() {
        print("[Player] Media services were reset; rebuilding the player")
        // Read before the old engine goes: its clock may already have dropped to zero.
        let position = isSeeking ? (pendingSeekTarget ?? seekTarget ?? elapsed) : elapsed
        // Nothing prepared or waiting in the old engine's queue can play any more.
        discardPreparedNextTrack(adoptingAdvance: false)
        queuedAdvanceCheck?.cancel()
        queuedAdvanceCheck = nil
        stallWatchdogTask?.cancel()
        stallWatchdogTask = nil

        removeEngineObservers()
        engine.pause()
        engine.removeAllItems()
        activeItem = nil
        engine = AVQueuePlayer()
        prepareEngine()
        configureEngineObservers()
        audioSession.configureForPlayback()

        // A failed track is the retry path's (a play tap, the network coming back). A source
        // lookup in flight opens its stream in the new engine when it's done. A queue that
        // played to its end starts the track over on the next play tap.
        guard currentSong != nil, currentPlaySessionId != nil, !hasPlaybackFailed, sourceLookupTask == nil else {
            if !hasPlaybackFailed, sourceLookupTask == nil {
                isPlaying = false
                isBuffering = false
                isSeeking = false
            }
            syncNowPlaying(force: true)
            syncRemoteCommandAvailability()
            return
        }
        // `start` takes the audio session again when the track is to play.
        reconnectCurrentTrack(at: position)
    }

    private func observeStatus(of item: AVPlayerItem) {
        itemStatusObserver = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            Task { @MainActor in
                self?.handleStatusChange(of: observedItem)
            }
        }
    }

    private func handleStatusChange(of item: AVPlayerItem) {
        guard item === activeItem else { return }
        switch item.status {
        case .readyToPlay:
            neteaseURLRefresh = nil
            duration = playbackDuration(for: item.duration.seconds)
            if isSeeking, let pendingSeekTarget {
                elapsed = pendingSeekTarget
                isSeeking = false
            }
            setBuffering(false)
            syncNowPlaying(force: true)
        case .failed:
            handleFailure(of: item, error: item.error)
        default:
            break
        }
    }

    private func observeBuffering(of item: AVPlayerItem) {
        itemPlaybackBufferEmptyObserver = item.observe(\.isPlaybackBufferEmpty, options: [.new]) { [weak self] observedItem, _ in
            Task { @MainActor in
                guard let self,
                      observedItem === self.activeItem,
                      observedItem.isPlaybackBufferEmpty,
                      self.engine.timeControlStatus != .playing else { return }
                self.setBuffering(true)
            }
        }

        itemPlaybackLikelyToKeepUpObserver = item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] observedItem, _ in
            Task { @MainActor in
                guard let self,
                      observedItem === self.activeItem,
                      observedItem.isPlaybackLikelyToKeepUp else { return }
                self.setBuffering(false)
            }
        }
    }

    private func handlePeriodicTime(_ time: CMTime) {
        // The engine moved on to the queued next track; this tick already belongs to it.
        if adoptQueuedNextTrackIfAdvanced() { return }
        guard sourceLookupTask == nil, !isSeeking else { return }

        let newElapsed = playbackElapsed(for: time.seconds)
        if let pendingSeekTarget {
            if Date() < suppressTimeUpdatesUntil {
                let isOutsideSeekWindow = abs(newElapsed - pendingSeekTarget) > 0.45
                let isBeforeSeekTarget = newElapsed + seekBackwardTolerance < pendingSeekTarget
                if isOutsideSeekWindow || isBeforeSeekTarget {
                    return
                }
            }
            self.pendingSeekTarget = nil
            seekTarget = nil
        } else if seekTarget != nil {
            seekTarget = nil
        }

        let previousElapsed = elapsed
        elapsed = newElapsed
        if engine.timeControlStatus == .playing || newElapsed > previousElapsed + 0.05 {
            setBuffering(false)
        }
        reportPlaybackProgress()
        if let itemDuration = engine.currentItem?.duration.seconds,
           itemDuration.isFinite,
           itemDuration > 0 {
            duration = playbackDuration(for: itemDuration)
        }

        syncPlaybackStateFromEngine(forceNowPlaying: false)
        // A reconnect put off by a network or quality change runs once the buffer runs low.
        if runDeferredReconnectIfDue() { return }
        updateNextTrackPreload()
    }

    private func syncPlaybackStateFromEngine(forceNowPlaying: Bool) {
        guard sourceLookupTask == nil else { return }
        // While AVPlayer waits for data its `rate` stays 1, so the old `rate`-based checks showed
        // a stalled stream as playing (no sound, no spinner). Use the control status instead:
        // waiting = buffering, and anything but paused shows as playing.
        let playing = engine.timeControlStatus != .paused
        let buffering = engine.timeControlStatus == .waitingToPlayAtSpecifiedRate
        updateStallWatchdog()
        clearStallRecoveryIfSettled()
        // Runs on every 0.5s tick: only touch observed state when it actually changes,
        // otherwise every observing view (mini player, now playing) re-renders each tick.
        setBuffering(buffering)
        if isPlaying != playing {
            isPlaying = playing
        }
        announceSongStartIfNeeded()
        syncNowPlaying(force: forceNowPlaying)
        syncRemoteCommandAvailability()
    }

    /// Calls `onSongStarted` the first time the song started last is actually heard.
    private func announceSongStartIfNeeded() {
        guard let pendingSongStart,
              let currentSong, currentSong.id == pendingSongStart.id,
              !isSeeking,
              engine.timeControlStatus == .playing,
              engine.currentItem?.status == .readyToPlay else { return }
        self.pendingSongStart = nil
        neteaseSkipCount = 0
        onSongStarted?(currentSong)
    }

    private func setBuffering(_ value: Bool) {
        guard isBuffering != value else { return }
        isBuffering = value
    }

    private func handlePlaybackStalled(for itemId: ObjectIdentifier) {
        guard let activeItem, ObjectIdentifier(activeItem) == itemId else { return }

        setBuffering(true)
    }

    private func playbackElapsed(for itemTime: TimeInterval) -> TimeInterval {
        let elapsed = itemTime.validDuration(fallback: 0)
        guard duration > 0 else { return max(0, elapsed) }
        return max(0, min(elapsed, duration))
    }

    private func playbackDuration(for itemDuration: TimeInterval) -> TimeInterval {
        let playbackDuration = itemDuration.validDuration(fallback: 0)
        if isPlayingNeteaseTrial {
            return playbackDuration > 0 ? playbackDuration : duration
        }
        let knownDuration = max(currentSong?.duration ?? 0, currentDurationOverride ?? 0)
        if knownDuration > 0 {
            return max(knownDuration, playbackDuration)
        }

        return max(playbackDuration, duration)
    }

    private func syncNowPlaying(force: Bool) {
        guard let currentSong else {
            syncRestoredNowPlaying()
            return
        }

        // State changes (track, play/pause, seek, artwork) always pass `force`. Periodic ticks
        // only update when the duration became known or changed: the system extrapolates the
        // elapsed time from the playback rate, so rebuilding the info every second was wasted.
        guard force || abs(duration - lastNowPlayingDuration) > 0.5 else { return }
        lastNowPlayingDuration = duration

        let queueIndex = currentQueueIndex
        nowPlaying.update(
            song: currentSong,
            elapsed: elapsed,
            duration: duration,
            // While buffering, report rate 0 so the lock screen doesn't run its clock ahead.
            isPlaying: isPlaying && !isBuffering,
            artwork: currentArtwork,
            queueIndex: queueIndex,
            queueCount: queueIndex == nil ? nil : queue.count
        )
    }

    /// Before anything plays after launch, the lock screen and Control Center show the restored
    /// song paused at its saved position, so their play button has something to resume.
    private func syncRestoredNowPlaying() {
        guard let song = restoredSong else {
            nowPlaying.clear()
            return
        }
        lastNowPlayingDuration = -1
        nowPlaying.update(
            song: song,
            elapsed: restoredQueuePosition,
            duration: max(song.duration, restoredQueuePosition),
            isPlaying: false,
            artwork: currentArtwork,
            queueIndex: restoredQueueIndex,
            queueCount: queue.count
        )
    }

    /// Runs on every periodic tick, so it compares by id and only touches
    /// MPRemoteCommandCenter when availability actually changes.
    private func syncRemoteCommandAvailability() {
        let availability: RemoteCommandAvailability
        // The restored song counts as current until something plays: the commands work on it.
        if let song = currentSong ?? restoredSong {
            let index = currentQueueIndex ?? restoredQueueIndex
            let position = currentSong != nil ? elapsed : restoredQueuePosition
            availability = RemoteCommandAvailability(
                canGoNext: repeatMode == .all || index.map { $0 + 1 < queue.endIndex } == true,
                canGoPrevious: position > 3 || repeatMode == .all || index.map { $0 > queue.startIndex } == true,
                canSeek: currentSong != nil && duration > 0,
                isSpokenAudio: song.isAudiobookAudio || isAudiobookEpisode?(song) == true,
                hasPlayableItem: true
            )
        } else {
            // While the saved queue is read at launch, a play is kept until its song is read.
            availability = RemoteCommandAvailability(
                canGoNext: false, canGoPrevious: false, canSeek: false, isSpokenAudio: false,
                hasPlayableItem: queueRestoreTask != nil
            )
        }

        guard availability != lastRemoteCommandAvailability else { return }
        lastRemoteCommandAvailability = availability
        remoteCommands.update(
            canGoNext: availability.canGoNext,
            canGoPrevious: availability.canGoPrevious,
            canSeek: availability.canSeek,
            isSpokenAudio: availability.isSpokenAudio,
            hasPlayableItem: availability.hasPlayableItem
        )
    }

    private func reportPlaybackStarted(position: TimeInterval) {
        guard let currentSong, let session, let currentPlaySessionId else { return }

        let item = currentPlaybackMedia ?? currentSong
        let clampedPosition = max(0, position)
        lastPlaybackProgressReport = Date()
        lastPlaybackPositionNotification = lastPlaybackProgressReport
        notifyPlaybackPosition(position: clampedPosition, isFinished: false, isCheckpoint: true)
        // NetEase tracks aren't in the Emby library, so there's nothing to report to it.
        guard item.netease == nil else { return }

        reportQueue.enqueue(PlaybackReport(
            kind: .started,
            item: item,
            session: session,
            playSessionId: currentPlaySessionId,
            playMethod: currentPlaybackReportMethod,
            position: clampedPosition,
            // A track opened paused (its predecessor deleted while paused) isn't playing yet.
            isPaused: !wantsPlayback
        ))
    }

    /// `force` marks the checkpoints (resume, pause, seek), which always go out. Periodic ticks
    /// go only while audio actually plays: to the store every 5 s, to Emby every 10 s.
    private func reportPlaybackProgress(
        force: Bool = false,
        position: TimeInterval? = nil,
        isPaused: Bool? = nil
    ) {
        guard let currentSong, let session, let currentPlaySessionId else { return }

        let now = Date()
        if !force {
            guard engine.timeControlStatus == .playing,
                  now.timeIntervalSince(lastPlaybackPositionNotification) >= 5 else { return }
        }
        lastPlaybackPositionNotification = now

        let item = currentPlaybackMedia ?? currentSong
        let clampedPosition = max(0, min(position ?? elapsed, max(duration, currentSong.duration)))
        let paused = isPaused ?? !isPlaying
        notifyPlaybackPosition(position: clampedPosition, isFinished: false, isCheckpoint: force)
        guard item.netease == nil,
              force || now.timeIntervalSince(lastPlaybackProgressReport) >= 10 else { return }
        lastPlaybackProgressReport = now

        reportQueue.enqueue(PlaybackReport(
            kind: .progress,
            item: item,
            session: session,
            playSessionId: currentPlaySessionId,
            playMethod: currentPlaybackReportMethod,
            position: clampedPosition,
            isPaused: paused
        ))
    }

    private func reportPlaybackStoppedIfNeeded(position: TimeInterval? = nil) {
        guard let currentSong, let session, let currentPlaySessionId else { return }

        let item = currentPlaybackMedia ?? currentSong
        let clampedPosition = max(0, min(position ?? elapsed, max(duration, currentSong.duration)))
        let isFinished = duration > 0 && clampedPosition >= max(duration - 10, duration * 0.98)
        notifyPlaybackPosition(position: clampedPosition, isFinished: isFinished, isCheckpoint: true)
        self.currentPlaySessionId = nil
        lastPlaybackProgressReport = .distantPast
        lastPlaybackPositionNotification = .distantPast
        guard item.netease == nil else { return }

        reportQueue.enqueue(PlaybackReport(
            kind: .stopped,
            item: item,
            session: session,
            playSessionId: currentPlaySessionId,
            playMethod: currentPlaybackReportMethod,
            position: clampedPosition,
            isPaused: true
        ))
    }

    private func notifyPlaybackPosition(position: TimeInterval, isFinished: Bool, isCheckpoint: Bool) {
        guard let currentSong else { return }
        onPlaybackPositionChanged?(currentSong, position, max(duration, currentSong.duration), isFinished, isCheckpoint)
    }

    private func handleInterruption(rawType: UInt?, rawOptions: UInt?) {
        guard let rawType,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else {
            return
        }

        switch type {
        case .began:
            shouldResumeAfterInterruption = isPlaying
            pause()
        case .ended:
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions ?? 0)
            if shouldResumeAfterInterruption, options.contains(.shouldResume) {
                resume()
            }
            shouldResumeAfterInterruption = false
        @unknown default:
            break
        }
    }

    private func handleRouteChange(rawReason: UInt?) {
        guard let rawReason,
              AVAudioSession.RouteChangeReason(rawValue: rawReason) == .oldDeviceUnavailable else {
            return
        }
        pause()
    }

    private func loadArtwork(for song: EmbyAudioItem, session: EmbySession) {
        artworkTask?.cancel()
        currentArtwork = nil

        guard let resource = client.imageURL(for: song, session: session, size: 600) else {
            syncNowPlaying(force: true)
            return
        }
        if let cached = ArtworkLoader.shared.cachedImage(for: resource) {
            currentArtwork = cached
            syncNowPlaying(force: true)
            return
        }

        artworkTask = Task { [weak self] in
            guard let image = await ArtworkLoader.shared.image(for: resource),
                  !Task.isCancelled, let self, self.session == session,
                  (self.currentSong ?? self.restoredSong)?.id == song.id else { return }
            self.currentArtwork = image
            self.syncNowPlaying(force: true)
        }
    }

    /// NetEase streams carry no lyrics tags; NetEase serves the LRC text separately. Its lookup
    /// answers nil both on failure and for a song without lyrics, so nil is asked again on the
    /// next open.
    private func loadNeteaseLyrics(for song: EmbyAudioItem) {
        lyricsTask?.cancel()
        lyrics = []
        lyricsSongId = song.id
        lyricsNeedRetry = false
        guard let netease else {
            isLoadingLyrics = false
            lyricsNeedRetry = true
            return
        }
        isLoadingLyrics = true
        let songId = song.id
        lyricsTask = Task { [weak self] in
            let rawLyrics = await netease.lyrics(for: song)
            let lines = rawLyrics.map { Self.parseLyrics($0) } ?? []
            guard let self, !Task.isCancelled, self.lyricsSongId == songId else { return }
            self.lyrics = lines
            self.lyricsNeedRetry = rawLyrics == nil
            self.isLoadingLyrics = false
        }
    }

    private func loadEmbeddedLyrics(from resource: AuthenticatedURL?, songId: String) {
        lyricsTask?.cancel()
        lyrics = []
        lyricsSongId = songId
        lyricsNeedRetry = false
        isLoadingLyrics = false
        guard let resource else { return }

        isLoadingLyrics = true
        lyricsTask = Task { [weak self] in
            let lines = await Self.readEmbeddedLyrics(from: resource)
            guard let self, !Task.isCancelled, self.lyricsSongId == songId else { return }
            self.lyrics = lines ?? []
            self.lyricsNeedRetry = lines == nil
            self.isLoadingLyrics = false
        }
    }

    /// The lyrics in the file's tags: empty when it has none, nil when it couldn't be read.
    private nonisolated static func readEmbeddedLyrics(from resource: AuthenticatedURL) async -> [LyricLine]? {
        let asset = AVURLAsset(url: resource.url, options: resource.avAssetOptions)
        do {
            var metadata: [AVMetadataItem] = []
            metadata += try await asset.load(.commonMetadata)
            for format in try await asset.load(.availableMetadataFormats) {
                metadata += try await asset.loadMetadata(for: format)
            }

            for item in metadata {
                let identifier = item.identifier?.rawValue.lowercased() ?? ""
                let commonKey = item.commonKey?.rawValue.lowercased() ?? ""
                let key = item.key.map { String(describing: $0).lowercased() } ?? ""
                guard identifier.contains("lyric") ||
                    identifier.contains("uslt") ||
                    commonKey.contains("description") ||
                    key.contains("lyric") ||
                    key.contains("uslt") else {
                    continue
                }

                if let value = try? await item.load(.stringValue),
                   !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return parseLyrics(value)
                }
            }
        } catch {
            print("[Player] Failed to read embedded lyrics: \(error.localizedDescription)")
            return nil
        }

        return []
    }

    /// The LRC `[offset:…]` value in seconds, or 0 when absent.
    private nonisolated static func lyricOffset(in rawLyrics: String) -> TimeInterval {
        guard let regex = try? NSRegularExpression(
            pattern: #"\[offset:\s*([+-]?\d+)\s*\]"#,
            options: [.caseInsensitive]
        ) else {
            return 0
        }
        let range = NSRange(rawLyrics.startIndex..., in: rawLyrics)
        guard let match = regex.firstMatch(in: rawLyrics, range: range),
              let valueRange = Range(match.range(at: 1), in: rawLyrics),
              let milliseconds = Double(rawLyrics[valueRange]) else {
            return 0
        }
        return milliseconds / 1000
    }

    private nonisolated static func parseLyrics(_ rawLyrics: String) -> [LyricLine] {
        let pattern = #"\[(\d{1,2}):(\d{2})(?:[\.:](\d{1,3}))?\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return rawLyrics.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .enumerated()
                .map { LyricLine(id: $0.offset, time: nil, text: $0.element) }
        }

        var timedLines: [(time: TimeInterval, text: String)] = []
        var plainLines: [String] = []
        // LRC `[offset:±ms]` shifts every timestamp; positive values make lyrics appear earlier.
        let offset = lyricOffset(in: rawLyrics)

        for line in rawLyrics.components(separatedBy: .newlines) {
            let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedLine.isEmpty else { continue }

            let nsLine = trimmedLine as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            let matches = regex.matches(in: trimmedLine, range: fullRange)
            let text = regex.stringByReplacingMatches(
                in: trimmedLine,
                range: fullRange,
                withTemplate: ""
            ).trimmingCharacters(in: .whitespacesAndNewlines)

            guard !text.isEmpty else { continue }

            if matches.isEmpty {
                plainLines.append(text)
                continue
            }

            for match in matches {
                guard let time = lyricTime(from: nsLine, match: match) else { continue }
                timedLines.append((max(time - offset, 0), text))
            }
        }

        if !timedLines.isEmpty {
            return timedLines
                .sorted { $0.time < $1.time }
                .enumerated()
                .map { LyricLine(id: $0.offset, time: $0.element.time, text: $0.element.text) }
        }

        return plainLines
            .enumerated()
            .map { LyricLine(id: $0.offset, time: nil, text: $0.element) }
    }

    private nonisolated static func lyricTime(from line: NSString, match: NSTextCheckingResult) -> TimeInterval? {
        guard match.numberOfRanges >= 3 else { return nil }

        let minutesRange = match.range(at: 1)
        let secondsRange = match.range(at: 2)
        guard minutesRange.location != NSNotFound,
              secondsRange.location != NSNotFound,
              let minutes = Double(line.substring(with: minutesRange)),
              let seconds = Double(line.substring(with: secondsRange)) else {
            return nil
        }

        var fraction = 0.0
        if match.numberOfRanges > 3 {
            let fractionRange = match.range(at: 3)
            if fractionRange.location != NSNotFound {
                let rawFraction = line.substring(with: fractionRange)
                let divisor = pow(10.0, Double(rawFraction.count))
                fraction = (Double(rawFraction) ?? 0) / divisor
            }
        }

        return minutes * 60 + seconds + fraction
    }
}

/// One Emby playback report, captured when it was made.
private struct PlaybackReport: Sendable {
    enum Kind: Sendable {
        case started
        case progress
        case stopped
    }

    let kind: Kind
    let item: EmbyAudioItem
    let session: EmbySession
    let playSessionId: String
    let playMethod: EmbyPlaybackReportMethod
    let position: TimeInterval
    let isPaused: Bool
}

/// Sends Emby playback reports one at a time, in the order they were made. As separate tasks
/// they could arrive out of order (a progress report after the stop), and cancelling one in
/// flight lost it. Queued reports are never dropped, except that a progress report still
/// waiting is replaced by a newer one of the same play session.
@MainActor
private final class PlaybackReportQueue {
    private let client = EmbyClient()
    private var pending: [PlaybackReport] = []
    private var isSending = false
    /// A report the server turned down for its session's token (expired or revoked). Those used
    /// to be dropped without a word.
    var onUnauthorized: ((EmbySession) -> Void)?

    func enqueue(_ report: PlaybackReport) {
        if report.kind == .progress,
           let last = pending.last,
           last.kind == .progress,
           last.playSessionId == report.playSessionId {
            pending[pending.count - 1] = report
        } else {
            pending.append(report)
        }
        guard !isSending else { return }
        isSending = true
        Task {
            while !self.pending.isEmpty {
                let report = self.pending.removeFirst()
                await self.send(report)
            }
            self.isSending = false
        }
    }

    private func send(_ report: PlaybackReport) async {
        do {
            switch report.kind {
            case .started:
                try await client.reportPlaybackStarted(
                    item: report.item,
                    session: report.session,
                    playSessionId: report.playSessionId,
                    playMethod: report.playMethod,
                    position: report.position,
                    isPaused: report.isPaused
                )
            case .progress:
                try await client.reportPlaybackProgress(
                    item: report.item,
                    session: report.session,
                    playSessionId: report.playSessionId,
                    playMethod: report.playMethod,
                    position: report.position,
                    isPaused: report.isPaused
                )
            case .stopped:
                try await client.reportPlaybackStopped(
                    item: report.item,
                    session: report.session,
                    playSessionId: report.playSessionId,
                    playMethod: report.playMethod,
                    position: report.position
                )
            }
        } catch EmbyError.unauthorized {
            print("[Player] Emby turned down the playback report \(report.kind): the session's token isn't accepted")
            onUnauthorized?(report.session)
        } catch {
            print("[Player] Failed to report Emby playback \(report.kind): \(error.localizedDescription)")
        }
    }
}

/// The Wi-Fi or wired network a path runs over: its interfaces and gateways.
private struct NetworkIdentity: Sendable {
    let interfaces: Set<String>
    let gateways: Set<String>

    init(path: NWPath) {
        interfaces = Set(
            path.availableInterfaces
                .filter { $0.type == .wifi || $0.type == .wiredEthernet }
                .map(\.name)
        )
        gateways = Set(path.gateways.map { "\($0)" })
    }

    /// Gateways come and go while a network settles (the IPv6 router can show up after IPv4),
    /// so a shared gateway, or one side not knowing its gateways yet, counts as the same network.
    func isSameNetwork(as other: NetworkIdentity) -> Bool {
        interfaces == other.interfaces
            && (gateways.isEmpty || other.gateways.isEmpty || !gateways.isDisjoint(with: other.gateways))
    }
}

enum DiskCacheMaintenance {
    private struct CachedFile {
        let url: URL
        let size: Int64
        let lastUsed: Date
    }

    static var cachesBaseURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    /// Removes the least recently used files until the directory fits within `maxBytes`.
    static func trim(_ directory: URL, toBytes maxBytes: Int64) {
        let files = files(in: directory)
        var total = files.reduce(0) { $0 + $1.size }
        guard total > maxBytes else { return }

        for file in files.sorted(by: { $0.lastUsed < $1.lastUsed }) where total > maxBytes {
            if (try? FileManager.default.removeItem(at: file.url)) != nil {
                total -= file.size
            }
        }
    }

    static func markUsed(_ url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    /// Deletes storage left behind by older builds (pre-rename folders, artwork kept in
    /// Application Support, song files from the retired audio cache) and by audio downloads
    /// interrupted when the app was killed. Runs at launch; once a folder is gone it costs nothing.
    static func removeOrphanedFiles() {
        let fileManager = FileManager.default
        let applicationSupportURL = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let legacyDirectories = [
            cachesBaseURL.appendingPathComponent("MusicEmby", isDirectory: true),
            cachesBaseURL.appendingPathComponent("PrivSong/CurrentPlaybackAudio", isDirectory: true),
            applicationSupportURL?.appendingPathComponent("MusicEmby", isDirectory: true),
            applicationSupportURL?.appendingPathComponent("PrivSong/ArtworkCache", isDirectory: true)
        ]
        for directory in legacyDirectories.compactMap({ $0 }) {
            try? fileManager.removeItem(at: directory)
        }

        let temporaryFiles = (try? fileManager.contentsOfDirectory(
            at: fileManager.temporaryDirectory,
            includingPropertiesForKeys: nil
        )) ?? []
        for url in temporaryFiles where url.lastPathComponent.hasPrefix("CFNetworkDownload_") {
            try? fileManager.removeItem(at: url)
        }
    }

    private static func files(in directory: URL) -> [CachedFile] {
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .totalFileAllocatedSizeKey,
            .fileSizeKey,
            .contentModificationDateKey
        ]
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: Array(keys)
        ) else {
            return []
        }

        var files: [CachedFile] = []
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true else {
                continue
            }
            files.append(CachedFile(
                url: url,
                size: Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0),
                lastUsed: values.contentModificationDate ?? .distantPast
            ))
        }
        return files
    }
}

private extension AuthenticatedURL {
    var avAssetOptions: [String: Any]? {
        guard !httpHeaders.isEmpty else { return nil }
        return ["AVURLAssetHTTPHeaderFieldsKey": httpHeaders]
    }

    /// Options for the asset that is actually played. Precise timing makes seeks in
    /// variable-bitrate files (FLAC, VBR MP3) land where the reported time says. Without it
    /// AVFoundation estimates the byte offset from the average bitrate, so after a seek the
    /// audio drifted away from the clock that drives the progress bar and lyrics.
    var playbackAssetOptions: [String: Any] {
        var options = avAssetOptions ?? [:]
        options[AVURLAssetPreferPreciseDurationAndTimingKey] = true
        return options
    }
}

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

/// When to reconnect a playing stream that a network change left on the old network's
/// connection, or a quality change at the old quality. With a long buffer ahead it plays on from
/// that buffer (up to 45 s, `preferredForwardBufferDuration`), and the reconnect waits until the
/// buffer runs low: reconnecting at once made a dropout and a rebuffer on every Wi-Fi↔cellular
/// handoff. A connection that really died drains the buffer, so the reconnect still comes in time.
enum DeferredReconnect {
    /// The reconnect waits only with more than this buffered ahead.
    static let deferAbove: TimeInterval = 15
    /// A waiting reconnect runs once less than this is buffered ahead.
    static let reconnectBelow: TimeInterval = 10

    /// Whether a reconnect can wait: the track is playing, with more than `deferAbove` buffered
    /// ahead of where it plays. Paused, or with little buffered, it reconnects at once.
    static func canDefer(bufferedAhead: TimeInterval?, isPlaying: Bool) -> Bool {
        guard isPlaying, let bufferedAhead else { return false }
        return bufferedAhead > deferAbove
    }

    /// Whether a waiting reconnect is due: less than `reconnectBelow` is buffered ahead, and the
    /// buffer doesn't reach the end of the track (`remaining`). One that does plays out, and the
    /// next track starts on the new network anyway.
    static func isDue(bufferedAhead: TimeInterval?, remaining: TimeInterval) -> Bool {
        let ahead = bufferedAhead ?? 0
        if remaining.isFinite, ahead >= remaining - 0.5 { return false }
        return ahead < reconnectBelow
    }

    /// Seconds loaded ahead of `position` in `ranges` (an item's loaded time ranges), or nil
    /// when none covers it. A position a moment before a range counts as in it: a seek can land
    /// just short of where loading resumed.
    static func bufferedAhead(of position: TimeInterval, in ranges: [ClosedRange<TimeInterval>]) -> TimeInterval? {
        guard position.isFinite else { return nil }
        return ranges
            .filter { $0.lowerBound - 0.5 <= position && position <= $0.upperBound }
            .map { $0.upperBound - position }
            .max()
    }
}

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

private extension TimeInterval {
    func validDuration(fallback: TimeInterval) -> TimeInterval {
        guard isFinite, self > 0 else { return fallback }
        return self
    }
}
