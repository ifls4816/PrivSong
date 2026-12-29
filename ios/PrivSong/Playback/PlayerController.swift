import AVFoundation
import Foundation
import Observation
import UIKit

private let seekBackwardTolerance: TimeInterval = 0.35
/// How often the position in the saved queue is brought up to date during playback.
private let queuePositionSaveInterval: TimeInterval = 30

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

/// The player the views, the store, CarPlay and the lock screen talk to. It owns the AVPlayer
/// engine and the state of the current track; the parts with rules of their own live in their own
/// types: the queue (`PlaybackQueue`), saving it (`PlaybackQueueSaver`), the network and the local
/// server (`PlaybackNetworkMonitor`), stream failover (`StreamSources`), Emby's session reports
/// (`PlaybackReportQueue`), lyrics (`LyricsSource`, `LRCParser`), the next-track preload
/// (`NextTrackPreload`) and the deferred reconnect (`DeferredReconnect`). Extensions in files of
/// their own drive the next-track preload (`+NextTrack`), recovery from stalls, network changes and
/// failed sources (`+Recovery`), and the lock screen, remote commands and system notifications
/// (`+SystemIntegration`).
@MainActor
@Observable
final class PlayerController {
    private(set) var currentSong: AudioItem?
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
    @ObservationIgnored var onPlaybackPositionChanged: ((AudioItem, TimeInterval, TimeInterval, Bool, Bool) -> Void)?
    /// Called once per play when a song actually begins playing: the first time it reaches the
    /// playing state after it was started (a tap, 下一首/上一首, the queue moving on, the restored
    /// queue resuming). Seeks, resumes and reconnects of the same play don't call it again.
    @ObservationIgnored var onSongStarted: ((AudioItem) -> Void)?
    let timeline = PlaybackTimeline()

    /// A queue player, so a prepared next track can wait right behind the current item and follow
    /// it without a gap. Otherwise it holds one item and acts as a plain AVPlayer: `actionAtItemEnd`
    /// stays `.pause` unless a next track is queued (`queuePreparedNextTrackIfPossible`).
    /// Replaced by a new one when the system's media services reset (`handleMediaServicesReset`),
    /// so it's only ever read through `self`, never kept anywhere else.
    @ObservationIgnored private(set) var engine = AVQueuePlayer()
    private let audioSession = AudioSessionCoordinator.shared
    let nowPlaying = NowPlayingCoordinator.shared
    let remoteCommands = RemoteCommandCoordinator.shared
    let client = MusicClient()
    /// When a remote's play button last did something (`togglePlayPauseFromRemote`).
    @ObservationIgnored var lastRemoteToggle = Date.distantPast
    private let reportQueue = PlaybackReportQueue()
    private let queueSaver = PlaybackQueueSaver()
    let networkMonitor = PlaybackNetworkMonitor()
    @ObservationIgnored private(set) var qualityPreferences = PlaybackQualityPreferences()
    /// Bitrate the current track is being transcoded to, or nil when playing the original.
    @ObservationIgnored private(set) var currentTranscodeBitrate: Int?
    @ObservationIgnored var lastRemoteCommandAvailability: RemoteCommandAvailability?
    /// Set by the store, which knows which tracks belong to audiobooks (they can be plain
    /// `Audio` items inside an audiobook library). Turns on the skip buttons on the lock screen.
    @ObservationIgnored var isAudiobookEpisode: ((AudioItem) -> Bool)?
    /// Set by the store: looks up stream URLs and lyrics for NetEase tracks.
    @ObservationIgnored weak var netease: NeteaseStore?
    /// Set by the store: which items its library snapshot holds, or nil until the whole library
    /// has loaded. The saved queue lists those by ID instead of saving each song whole.
    @ObservationIgnored var libraryItemFilter: (() -> QueueLibraryFilter?)?
    /// Called when the server turns this session's token down (expired, or signed out on the
    /// server). `interruptedPlayback` is set when that's why a track failed to play.
    @ObservationIgnored var onSessionUnauthorized: ((_ session: ServerSession, _ interruptedPlayback: Bool) -> Void)?
    /// The check, after every source of a track failed, of whether the server still accepts the token.
    @ObservationIgnored var authorizationCheck: Task<Void, Never>?
    /// NetEase stream URLs expire. One fresh URL per song is fetched before a failure is shown;
    /// keyed by song so the restart that fetches it doesn't reset the count.
    @ObservationIgnored var neteaseURLRefresh: (songId: String, attempts: Int)?
    /// NetEase tracks skipped in a row because they can't be played; stops a queue of them looping.
    @ObservationIgnored private var neteaseSkipCount = 0
    /// The current NetEase stream is a preview clip, so the clip's length is the track length.
    @ObservationIgnored private var isPlayingNeteaseTrial = false

    @ObservationIgnored private(set) var session: ServerSession?
    /// The songs in play order, their entries, and the order from before shuffling.
    @ObservationIgnored private var playbackQueue = PlaybackQueue()
    /// The queue is only the current song, read ahead of the saved queue at launch so a play
    /// command has something to start; the saved queue takes its place once read. Nothing is
    /// saved meanwhile: it would write over the queue it stands in for.
    @ObservationIgnored private var restoredQueueIsProvisional = false
    /// Queue edits asked for while the queue was only that song. They are made on the saved queue
    /// once it's read, in the order they were asked for: made on the one-song queue, they would
    /// have taken its place, and the saved queue would have been lost.
    @ObservationIgnored private var editsAwaitingRestoredQueue: [QueueEditAwaitingRestore] = []
    /// A play command (headphones, CarPlay, the lock screen) came in at launch before the saved
    /// song was read; it plays as soon as it is.
    @ObservationIgnored private var playsWhenRestored = false
    @ObservationIgnored private(set) var currentQueueIndex: Int?
    /// Observed because `restoredSong` depends on it: the mini player has to show the saved
    /// song once the snapshot finishes loading. Changes only on restore and on the first play.
    private(set) var restoredQueueIndex: Int?
    @ObservationIgnored private(set) var restoredQueuePosition: TimeInterval = 0
    @ObservationIgnored private var queueSessionGeneration = UUID()
    /// Set when every playback source failed; cleared when a track starts. Drives retry on
    /// network recovery and on the next play tap.
    private(set) var hasPlaybackFailed = false
    /// What the user last asked for: play or pause. Deferred steps (a seek landing, a source
    /// lookup, a stream fallback, a NetEase URL refresh) start audio only while it's true, so a
    /// pause tapped meanwhile sticks. `isPlaying` can't serve: it mirrors AVPlayer's status.
    /// Kept through a failure, so a retry on network recovery resumes only what was playing.
    @ObservationIgnored private(set) var wantsPlayback = false
    /// The network changed while the track was paused. Its connection is gone, but rebuilding
    /// it is left to the next play tap rather than buffering a track nobody is listening to.
    @ObservationIgnored var reconnectsOnResume = false
    /// Paused for this long, a transcode is let go of (see `releaseTranscode`).
    @ObservationIgnored var longPause: TimeInterval = 10 * 60
    @ObservationIgnored var pausedAt: Date?
    @ObservationIgnored var longPauseTask: Task<Void, Never>?
    /// Paused with no stream any more: the next play tap opens one at `elapsed`.
    @ObservationIgnored var isTranscodeReleased = false
    @ObservationIgnored private var transcodeRelease: Task<Void, Never>?
    /// A network or quality change asked for a reconnect while the track played from a buffer
    /// well past the change. It runs once that buffer runs low (`runDeferredReconnectIfDue`),
    /// on a stall or a failure of the stream; a track change or any other start drops it.
    @ObservationIgnored var hasDeferredReconnect = false
    @ObservationIgnored var stallWatchdogTask: Task<Void, Never>?
    /// Reconnect attempts for a stalled song; keyed by song so a reconnect (which restarts the
    /// track) doesn't reset the count. Cleared once the song has played smoothly for a while.
    @ObservationIgnored var stallRecovery: (songId: String, attempts: Int)?
    /// When the song started playing smoothly again after a stall reconnect.
    @ObservationIgnored var stallRecoverySettledSince: Date?
    @ObservationIgnored var networkRecoveryTask: Task<Void, Never>?
    /// A network change left the stream's connection dead. On Wi-Fi the reconnect waits for the
    /// local-server check, so the track restarts once, at the address and quality it settles on.
    @ObservationIgnored var hasPendingNetworkRecovery = false
    @ObservationIgnored private(set) var streamCandidates: [AuthenticatedURL] = []
    @ObservationIgnored private(set) var streamCandidateIndex = 0
    /// The local address `streamCandidates` were built with, to tell its URLs apart.
    @ObservationIgnored private(set) var streamLocalServerURL: URL?
    /// Stream URLs that already failed for this song, so a reconnect carries on with the next
    /// source instead of starting over at the one that failed.
    @ObservationIgnored var failedStreamSources = FailedStreamSources()
    /// The item whose failure was handled; its status and a notification can both report it.
    @ObservationIgnored weak var failedItem: AVPlayerItem?
    @ObservationIgnored private(set) var currentStreamURL: AuthenticatedURL?
    /// The item this player installed for the current track. Failover, the stall watchdog and the
    /// end of the track follow it rather than `engine.currentItem`, which the queue player can
    /// change by itself: moving on to a queued next track, or letting go of an item that failed.
    @ObservationIgnored var activeItem: AVPlayerItem?
    @ObservationIgnored private(set) var currentDurationOverride: TimeInterval?
    @ObservationIgnored private(set) var currentPlaySessionId: String?
    @ObservationIgnored var currentPlaybackReportMethod: PlaybackReportMethod = .directStream
    @ObservationIgnored private(set) var currentPlaybackMedia: AudioItem?
    @ObservationIgnored private(set) var sourceLookupTask: Task<Void, Never>?
    /// File details (bitrate, media sources) of upcoming songs, looked up ahead of time so
    /// starting one doesn't wait for `sourceLookupTask`.
    @ObservationIgnored private(set) var mediaDetailsCache: [String: AudioItem] = [:]
    @ObservationIgnored private var mediaPrefetchTask: Task<Void, Never>?
    /// Which queue entry is being got ready to follow the current track, and how far that got.
    @ObservationIgnored var nextTrackPreload = NextTrackPreload()
    /// The next entry's stream, opened ahead so the end of the current track goes straight on to it.
    @ObservationIgnored var preparedNextTrack: PreparedNextTrack?
    @ObservationIgnored var nextTrackPreparation: Task<Void, Never>?
    /// The prepared track's item, waiting in the engine's queue behind the current item.
    @ObservationIgnored var queuedNextItem: AVPlayerItem?
    /// The Emby transcode a next-track preparation may have started (opening an HLS stream can
    /// start one), to end on the server should that track not be played.
    @ObservationIgnored var preparedTranscode: (playSessionId: String, session: ServerSession)?
    /// Drops a prepared next track once it is too old, also while paused, when there are no ticks.
    @ObservationIgnored var nextTrackExpiry: Task<Void, Never>?
    /// The queued item the engine moved on to by itself, while it is made the current track.
    @ObservationIgnored var advancedPreparedItem: AVPlayerItem?
    @ObservationIgnored var queuedAdvanceCheck: Task<Void, Never>?
    @ObservationIgnored private var lastPlaybackProgressReport = Date.distantPast
    @ObservationIgnored private var lastPlaybackPositionNotification = Date.distantPast
    @ObservationIgnored private var lastQueuePositionSave = Date.distantPast
    /// The song started last, until its first moment of actual playback is announced through
    /// `onSongStarted`.
    @ObservationIgnored private var pendingSongStart: AudioItem?
    @ObservationIgnored var currentArtwork: UIImage?
    /// Duration last sent to Now Playing; periodic ticks only resend when it changes.
    @ObservationIgnored var lastNowPlayingDuration: TimeInterval = -1
    @ObservationIgnored var shouldResumeAfterInterruption = false
    @ObservationIgnored private(set) var isSwitchingTracks = false
    @ObservationIgnored private(set) var pendingSeekTarget: TimeInterval?
    @ObservationIgnored private var suppressTimeUpdatesUntil = Date.distantPast
    @ObservationIgnored private(set) var seekGeneration = 0

    @ObservationIgnored var timeObserver: Any?
    @ObservationIgnored var itemStatusObserver: NSKeyValueObservation?
    @ObservationIgnored var itemPlaybackBufferEmptyObserver: NSKeyValueObservation?
    @ObservationIgnored var itemPlaybackLikelyToKeepUpObserver: NSKeyValueObservation?
    @ObservationIgnored var timeControlStatusObserver: NSKeyValueObservation?
    @ObservationIgnored var currentItemObserver: NSKeyValueObservation?
    @ObservationIgnored var endObserver: NSObjectProtocol?
    @ObservationIgnored var playbackStalledObserver: NSObjectProtocol?
    @ObservationIgnored var failedToPlayToEndObserver: NSObjectProtocol?
    @ObservationIgnored var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored var routeChangeObserver: NSObjectProtocol?
    @ObservationIgnored var mediaServicesResetObserver: NSObjectProtocol?
    @ObservationIgnored var artworkTask: Task<Void, Never>?
    @ObservationIgnored private var lyricsTask: Task<Void, Never>?
    @ObservationIgnored private var sleepTimerTask: Task<Void, Never>?
    @ObservationIgnored private(set) var queueRestoreTask: Task<Void, Never>?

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
        networkMonitor.onOffline = { [weak self] in
            self?.handleNetworkLoss()
        }
        networkMonitor.onNetworkChange = { [weak self] isCellular in
            self?.handleNetworkChange(isCellular: isCellular)
        }
        networkMonitor.onLocalServerSettled = { [weak self] addressChanged, kindChanged in
            self?.handleLocalServerSettled(addressChanged: addressChanged, kindChanged: kindChanged)
        }
        networkMonitor.start()
    }

    // MARK: Network

    /// Wi-Fi counts as 外网 Wi-Fi until the server answers at its local address (`localServerURL`).
    var networkKind: PlaybackNetworkKind {
        networkMonitor.kind
    }

    /// The server's own address on this network, while `networkKind` is `.localNetwork`.
    var localServerURL: URL? {
        networkMonitor.localServerURL
    }

    var isDetectingLocalServer: Bool {
        networkMonitor.isDetectingLocalServer
    }

    var isNetworkAvailable: Bool {
        networkMonitor.isAvailable
    }

    /// Looks for the server at its own local address, after joining a Wi-Fi or wired network or
    /// signing in. Answering there makes the network 局域网: songs then stream from that address
    /// at the 局域网 quality. Otherwise it stays 外网 Wi-Fi.
    func detectLocalServer() {
        networkMonitor.detectLocalServer()
    }

    /// Target transcode bitrate for `song` on the current network, or nil to play the original.
    func transcodeBitrate(for song: AudioItem) -> Int? {
        guard song.netease == nil,
              let maxBitrate = qualityPreferences.quality(for: networkKind).bitrate,
              client.shouldTranscode(song, maxBitrate: maxBitrate) else {
            return nil
        }
        return maxBitrate
    }

    // MARK: Queue state

    /// The songs in play order.
    var queue: [AudioItem] {
        playbackQueue.songs
    }

    /// An entry per place in `queue`, whose ID lets the queue list animate a row that moves.
    var queueEntries: [PlaybackQueueEntry] {
        playbackQueue.entries
    }

    private var queueBeforeShuffle: [AudioItem]? {
        get { playbackQueue.songsBeforeShuffle }
        set { playbackQueue.songsBeforeShuffle = newValue }
    }

    /// Changes whenever the order of songs does: a queue file to write.
    private var queueRevision: UUID {
        get { playbackQueue.revision }
        set { playbackQueue.revision = newValue }
    }

    #if DEBUG
    /// For tests: changes whenever the queue file has to be written again.
    var queueRevisionForTesting: UUID {
        queueRevision
    }

    /// For tests: a write of the queue file is waiting to go out.
    var hasPendingQueueWriteForTesting: Bool {
        queueSaver.hasPendingQueueWrite
    }

    /// For tests: the first step of reading the saved queue at launch, the current song alone.
    func applyRestoredCurrentSongForTesting(_ state: PlaybackQueueSnapshotStore.State) {
        applyRestoredCurrentSong(state)
    }

    /// For tests: the second step, the saved queue itself (nil when there is none to read).
    func applyRestoredQueueSnapshotForTesting(_ snapshot: PlaybackQueueSnapshot?) {
        applyRestoredQueueSnapshot(snapshot)
    }
    #endif

    // MARK: Commands

    func setSession(_ session: ServerSession?, migratesLegacy: Bool = false, forgetPreviousAccount: Bool = false) {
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
        playsWhenRestored = false
        authorizationCheck?.cancel()
        authorizationCheck = nil
        isShuffleEnabled = false
        repeatMode = .none
        self.session = session
        networkMonitor.switchAccount(to: session)
        detectLocalServer()
        queueSaver.switchStore(to: session.map { PlaybackQueueSnapshotStore(directory: $0.account.directory) })
        syncQueueSnapshots(persists: false)
        syncRemoteCommandAvailability()
        if let session, let store = queueSaver.store {
            restorePlaybackQueueSnapshot(store: store, account: migratesLegacy ? session.account : nil)
        }
    }

    /// Forgets a song that was deleted from the server: moves on from it if it's the current one
    /// (stopping when nothing follows) and drops it from the queue. A paused song is replaced by
    /// the next one paused too; deleting shouldn't start playback.
    func removeDeletedSong(_ song: AudioItem) {
        adoptQueuedNextTrackIfAdvanced()
        guard !holdsForRestoredQueue(.removeDeleted(song)) else { return }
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
        song: AudioItem,
        in songs: [AudioItem],
        selectedQueueIndex: Int? = nil,
        session: ServerSession,
        startPosition: TimeInterval = 0,
        durationOverride: TimeInterval? = nil,
        shuffle: Bool? = nil
    ) {
        setSession(session)

        var requestedQueue = songs.isEmpty ? [song] : songs
        let selectedIndex: Int
        if let index = selectedQueueIndex, requestedQueue.indices.contains(index), requestedQueue[index].id == song.id {
            selectedIndex = index
        } else if let match = requestedQueue.firstIndex(where: { $0.id == song.id }) {
            selectedIndex = match
        } else {
            requestedQueue.insert(song, at: 0)
            selectedIndex = 0
        }

        // Another tap on the song that is still starting (and will play), from the same list and
        // at the same point, would only restart it. Any other request replaces the pending start.
        if isSwitchingTracks, wantsPlayback, shuffle == nil, selectedIndex == currentQueueIndex, currentSong?.id == song.id,
           abs(elapsed - startPosition) < 1,
           PlaybackQueue.haveSameSongIDs(queueBeforeShuffle ?? queue, requestedQueue) {
            return
        }

        let shouldShuffle = shuffle ?? isShuffleEnabled
        if shuffle != nil {
            repeatMode = .none
        }
        isShuffleEnabled = shouldShuffle
        restoredQueueIndex = nil
        if shouldShuffle {
            queueBeforeShuffle = requestedQueue
            replaceQueue(PlaybackQueue.shuffled(requestedQueue, keeping: song))
        } else {
            queueBeforeShuffle = nil
            replaceQueue(requestedQueue)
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
        restartIfQualityChanged(waitsForBuffer: false)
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

    /// The song before, however far into this one. The first song has none, so it starts over.
    func previous() {
        // At the very end of a track the engine may have moved on already: that track becomes
        // current first, so 上一首 plays the one that ended from its start.
        adoptQueuedNextTrackIfAdvanced()
        guard !playRelative(offset: -1, wrap: repeatMode == .all) else { return }
        if currentSong != nil {
            seek(toSeconds: 0)
        } else if let restoredQueueIndex, restoredQueuePosition > 3 {
            // The queue saved from the last run, before anything has played.
            playQueued(at: restoredQueueIndex)
        }
    }

    private func toggleShuffle() {
        // Only the current song has been read at launch: the mode changes now, and the saved
        // queue is put in that order once it's read (`applyRestoredQueueSnapshot`). Shuffling
        // the one-song queue would have taken the saved queue's place.
        guard !restoredQueueIsProvisional else {
            isShuffleEnabled.toggle()
            return
        }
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
            replaceQueue(PlaybackQueue.shuffled(queue, keeping: reference))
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

    func playNext(_ song: AudioItem) {
        insertIntoUpcoming(song, offsetFromCurrent: 1)
    }

    func addToQueueEnd(_ song: AudioItem) {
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
        // Only the current song has been read at launch: nothing queued is on screen to clear,
        // and the saved queue still being read isn't dropped unseen.
        guard !restoredQueueIsProvisional else { return }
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
        let moved = playbackQueue.moving(from: source, to: destination)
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
    func loadLyricsIfNeeded(for song: AudioItem) {
        guard lyricsSongId != song.id || lyricsNeedRetry, let session else { return }
        if song.netease != nil {
            // Without the NetEase store there's nothing to ask yet: the next open asks again.
            let source = netease.map { LyricsSource.netease($0, song) }
            loadLyrics(songId: song.id, from: source, retriesWithoutSource: true)
            return
        }
        loadLyrics(songId: song.id, from: .library(client, song, session), retriesWithoutSource: false)
    }

    // MARK: Starting a track

    /// `continuesPlay` marks a restart of the song already playing (a reconnect, a retry, a fresh
    /// NetEase URL): the same listening, so `onSongStarted` isn't called for it again.
    func start(
        song: AudioItem,
        session: ServerSession,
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
        endLongPause()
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
            failedStreamSources = FailedStreamSources()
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
        isTranscodeReleased = false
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

    private func openPlayback(media: AudioItem, session: ServerSession, startPosition: TimeInterval) {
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
        streamCandidates = failedStreamSources.remaining(of: candidates, for: media.id)
        streamCandidateIndex = 0

        // Only a track that is about to play takes the audio session (pausing other apps' audio).
        if wantsPlayback {
            audioSession.activate()
        }
        let initialURL = streamCandidates.first
        currentPlaybackReportMethod = StreamSources.playbackReportMethod(for: initialURL)
        replaceCurrentItem(with: initialURL, startAt: startPosition, candidateIndex: 0)
        reportPlaybackStarted(position: startPosition)
    }

    func cacheMediaDetails(_ items: [AudioItem]) {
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
            currentPlaybackReportMethod = StreamSources.playbackReportMethod(for: prepared.resource)
        }
        // Only a track that is about to play takes the audio session (pausing other apps' audio).
        if wantsPlayback {
            audioSession.activate()
        }
        replaceCurrentItem(with: prepared.resource, startAt: 0, candidateIndex: 0, prepared: prepared)
        reportPlaybackStarted(position: 0)
    }

    // MARK: NetEase

    /// NetEase hands out a short-lived stream URL per request, so each start asks for one.
    /// Like the Emby source lookup above, pausing or seeking meanwhile applies once it arrives.
    private func openNeteasePlayback(song: AudioItem) {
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
        showPlaybackFailure()
    }

    /// Shows the track as failed until it's retried: by the next play tap, or by the network
    /// coming back. The engine stops too, so a stream that later recovers on its own can't start
    /// playing behind a "failed" UI, and a seek that never landed (the stall watchdog's case)
    /// doesn't leave the spinner up. Shared by every source of a track failing
    /// (`handleAllSourcesFailed`) and by NetEase having no stream for it.
    func showPlaybackFailure() {
        engine.pause()
        isPlaying = false
        isBuffering = false
        if isSeeking { isSeeking = false }
        hasPlaybackFailed = true
        isSwitchingTracks = false
        syncNowPlaying(force: true)
    }

    // MARK: Play and pause

    /// Loads `resource` and starts it once it's at `startTime`, if playback is still wanted then.
    /// With `prepared`, the item comes from the stream opened ahead for it (`resource` is its URL).
    func replaceCurrentItem(
        with resource: AuthenticatedURL?,
        startAt startTime: TimeInterval? = nil,
        candidateIndex: Int? = nil,
        prepared: PreparedNextTrack? = nil
    ) {
        guard let resource else {
            print("[Player] No playable URL for current item.")
            handleAllSourcesFailed()
            return
        }

        if let candidateIndex {
            streamCandidateIndex = candidateIndex
        }
        currentStreamURL = resource
        if prepared == nil, resource.transcode != nil, let session {
            openAfterPreparing(resource, startAt: startTime, session: session)
            return
        }
        install(resource, startAt: startTime, prepared: prepared)
    }

    /// Asks the server for the transcode first. As with the source lookup in `start`, pausing or
    /// seeking meanwhile applies once it arrives.
    private func openAfterPreparing(_ resource: AuthenticatedURL, startAt startTime: TimeInterval?, session: ServerSession) {
        dequeuePreparedNextItem()
        engine.pause()
        engine.replaceCurrentItem(with: nil)
        activeItem = nil
        sourceLookupTask?.cancel()
        sourceLookupTask = Task { [weak self, client, transcodeRelease] in
            // Ending the last one after this one has begun would end this one.
            await transcodeRelease?.value
            let failure: Error?
            do {
                try await client.prepareStream(resource, session: session)
                failure = nil
            } catch {
                failure = error
            }
            guard let self, !Task.isCancelled, self.session == session, self.currentStreamURL == resource else { return }
            self.sourceLookupTask = nil
            if let failure {
                self.handleItemFailure(failure)
            } else {
                self.install(resource, startAt: startTime == nil ? nil : self.elapsed, prepared: nil)
            }
        }
    }

    private func install(_ resource: AuthenticatedURL, startAt startTime: TimeInterval?, prepared: PreparedNextTrack?) {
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

    func resume() {
        // Asleep in the background, the app may have missed the moment to let go of the transcode.
        if let pausedAt, Date().timeIntervalSince(pausedAt) >= longPause { releaseTranscode() }
        endLongPause()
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
        if reconnectsOnResume || isTranscodeReleased {
            reconnectCurrentTrack()
            return
        }
        audioSession.activate()
        engine.play()
        isPlaying = true
        syncNowPlaying(force: true)
        reportPlaybackProgress(force: true)
    }

    func pause() {
        // A track the engine has just moved on to by itself is the one being paused.
        adoptQueuedNextTrackIfAdvanced()
        wantsPlayback = false
        playsWhenRestored = false
        // Paused during an interruption (by the sleep timer, say): its end doesn't start the music.
        shouldResumeAfterInterruption = false
        // Nothing follows on by itself while paused; the next track is queued again once playing.
        dequeuePreparedNextItem()
        engine.pause()
        isPlaying = false
        syncNowPlaying(force: true)
        reportPlaybackProgress(force: true, isPaused: true)
        // Remember where we paused so the next launch can resume from here.
        persistQueueSnapshot()
        beginLongPause()
    }

    // MARK: Stopping, seeking and the end of a track

    /// Paused for long, a transcode only keeps the server busy. It ends, and with it the stream; the next play
    /// tap asks for another where this one stopped.
    func releaseTranscode() {
        guard !wantsPlayback, !isTranscodeReleased, sourceLookupTask == nil, currentStreamURL?.transcode != nil,
              let currentPlaySessionId, let session else { return }
        elapsed = precisePlaybackTime
        isTranscodeReleased = true
        // A seek still in flight has nowhere to land.
        if isSeeking { isSeeking = false }
        seekTarget = nil
        pendingSeekTarget = nil
        seekGeneration += 1
        engine.replaceCurrentItem(with: nil)
        activeItem = nil
        setBuffering(false)
        transcodeRelease = Task { [client] in
            try? await client.stopTranscoding(playSessionId: currentPlaySessionId, session: session)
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
        failedStreamSources = FailedStreamSources()
        pendingSongStart = nil
        neteaseURLRefresh = nil
        neteaseSkipCount = 0
        isPlayingNeteaseTrial = false
        hasPlaybackFailed = false
        shouldResumeAfterInterruption = false
        wantsPlayback = false
        reconnectsOnResume = false
        endLongPause()
        isTranscodeReleased = false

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

    func seek(toSeconds seconds: TimeInterval) {
        // The engine had already moved on to the next track: the position was for the one before.
        if adoptQueuedNextTrackIfAdvanced() { return }
        // The track's end moves with the seek; the next track is prepared again once it's near.
        discardPreparedNextTrack(adoptingAdvance: false)
        let clamped = max(0, min(seconds, max(duration, 0)))
        if sourceLookupTask != nil || isTranscodeReleased {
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

    /// False when the queue has no song there.
    @discardableResult
    private func playRelative(offset: Int, wrap: Bool, autoplay: Bool = true) -> Bool {
        // Before anything has played since launch, the restored queue's place is the current one,
        // so 上一首 and 下一首 work on the saved queue too.
        guard let currentIndex = currentQueueIndex ?? restoredQueueIndex,
              let targetIndex = PlaybackQueue.entryIndex(
                  from: currentIndex, offset: offset, queueCount: queue.count, wraps: wrap
              ) else { return false }
        playQueued(at: targetIndex, autoplay: autoplay)
        return true
    }

    func handleTrackEnded() {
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
    func moveOnFromEndedTrack() {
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
           let nextIndex = PlaybackQueue.nextIndex(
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

    // MARK: Queue edits

    private func replaceQueue(_ songs: [AudioItem], entries: [PlaybackQueueEntry]? = nil) {
        // Any queue set here replaces the one song read ahead at launch, and with it the edits
        // that were waiting for the saved queue.
        restoredQueueIsProvisional = false
        editsAwaitingRestoredQueue = []
        playbackQueue.replace(with: songs, entries: entries)
    }

    /// While the queue is only the song read ahead at launch, keeps `edit` for the saved queue
    /// (`applyRestoredQueueSnapshot` makes it there) and returns true: the caller leaves the
    /// queue as it is.
    private func holdsForRestoredQueue(_ edit: QueueEditAwaitingRestore) -> Bool {
        guard restoredQueueIsProvisional else { return false }
        editsAwaitingRestoredQueue.append(edit)
        return true
    }

    private func makeQueueEdit(_ edit: QueueEditAwaitingRestore) {
        switch edit {
        case let .insert(song, offsetFromCurrent):
            insertIntoUpcoming(song, offsetFromCurrent: offsetFromCurrent)
        case let .removeDeleted(song):
            removeDeletedSong(song)
        }
    }

    /// Sets the queue after an edit. Never reached while the queue is only the song read ahead at
    /// launch: every edit waits for the saved queue (`holdsForRestoredQueue`), or has nothing
    /// queued to act on.
    private func applyActiveQueue(_ songs: [AudioItem], entries: [PlaybackQueueEntry]? = nil) {
        let reference = currentSong ?? restoredSong
        let activeIndex = currentQueueIndex ?? restoredQueueIndex
        let index = playbackQueue.applyEdit(
            songs,
            entries: entries,
            activeIndex: activeIndex,
            reference: reference,
            isShuffled: isShuffleEnabled
        )
        if currentSong != nil { currentQueueIndex = index } else { restoredQueueIndex = index }
        syncQueueSnapshots()
        syncRemoteCommandAvailability()
        dropStalePreparedNextTrack()
    }

    private func updateQueueReference(to reference: AudioItem?) {
        let index = playbackQueue.index(of: reference, near: currentQueueIndex ?? restoredQueueIndex)
        if currentSong != nil {
            currentQueueIndex = index
        } else {
            restoredQueueIndex = index
        }
    }

    private func insertIntoUpcoming(_ song: AudioItem, offsetFromCurrent: Int?) {
        adoptQueuedNextTrackIfAdvanced()
        guard song.id != currentSong?.id else { return }
        guard song.id != restoredSong?.id else { return }
        guard !holdsForRestoredQueue(.insert(song, offsetFromCurrent: offsetFromCurrent)) else { return }
        guard let index = currentQueueIndex ?? restoredQueueIndex, queueEntries.indices.contains(index) else {
            applyActiveQueue(queue + [song])
            return
        }
        guard let entries = playbackQueue.inserting(song, offsetFromCurrent: offsetFromCurrent, after: index) else {
            return
        }
        applyActiveQueue(entries.map(\.song), entries: entries)
    }

    private func syncQueueSnapshots(persists: Bool = true) {
        upcomingQueueSnapshot = playbackQueue.upcoming(after: currentQueueIndex ?? restoredQueueIndex)
        if persists {
            persistQueueSnapshot()
        }
        // Until something plays, the restored song stands in for the current one on the lock
        // screen, so queue changes before then are reflected there.
        if currentSong == nil {
            syncNowPlaying(force: true)
        }
    }

    // MARK: Saved queue

    /// Reads the queue saved for this account in two steps. The small state file comes first:
    /// its current song is playable at once (from the lock screen, headphones or CarPlay right
    /// after launch) while the queue, and the library snapshot its songs are looked up in, are
    /// still being read.
    private func restorePlaybackQueueSnapshot(store: PlaybackQueueSnapshotStore, account: AccountStorage?) {
        let generation = queueSessionGeneration
        queueRestoreTask?.cancel()
        queueRestoreTask = Task { [weak self] in
            guard self?.queueSessionGeneration == generation else { return }
            let state = await PlaybackQueueSaver.loadState(from: store, migrating: account)
            guard !Task.isCancelled, self?.queueSessionGeneration == generation else { return }
            if let state {
                self?.applyRestoredCurrentSong(state)
                self?.playIfRequestedDuringRestore()
            }
            let snapshot = await PlaybackQueueSaver.load(from: store)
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
        // Edits asked for while it was being read are made on whichever queue this leaves.
        let edits = editsAwaitingRestoredQueue
        editsAwaitingRestoredQueue = []
        defer {
            for edit in edits {
                makeQueueEdit(edit)
            }
        }
        guard let snapshot, !snapshot.queue.isEmpty else { return }
        if replacesProvisional, currentSong != nil {
            adoptRestoredQueueAroundCurrentSong(snapshot)
            return
        }
        // Playback started from another list before the snapshot finished loading; that queue wins.
        guard currentSong == nil, queue.isEmpty || replacesProvisional else { return }

        // The modes read ahead with the current song are the latest, and may have been changed
        // since: the repeat mode stands, and a shuffle mode other than the one the queue was
        // saved in puts the queue in its order below.
        let shuffleChanged = replacesProvisional && isShuffleEnabled != snapshot.isShuffleEnabled
        replaceQueue(snapshot.queue)
        isShuffleEnabled = snapshot.isShuffleEnabled
        if !replacesProvisional {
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
        if shuffleChanged {
            toggleShuffle()
        }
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
        // The shuffle mode may have been changed since the song started: the queue goes in as it
        // was saved, then into the order the mode now asks for.
        let shuffleChanged = isShuffleEnabled != snapshot.isShuffleEnabled
        replaceQueue(snapshot.queue)
        isShuffleEnabled = snapshot.isShuffleEnabled
        queueBeforeShuffle = isShuffleEnabled ? snapshot.queueBeforeShuffle : nil
        currentQueueIndex = index
        adoptRestoredRevision(of: snapshot)
        if shuffleChanged {
            toggleShuffle()
        } else {
            syncQueueSnapshots()
        }
        syncNowPlaying(force: true)
        syncRemoteCommandAvailability()
        dropStalePreparedNextTrack()
        prefetchUpcomingMediaDetails()
    }

    /// The restored queue is the one saved: nothing to write until it changes, unless it was read
    /// from an older format, which the next save writes again in the current one.
    private func adoptRestoredRevision(of snapshot: PlaybackQueueSnapshot) {
        queueSaver.adoptRestoredRevision(of: snapshot)
        guard let revision = snapshot.queueRevision else { return }
        queueRevision = revision
    }

    /// The song the restored queue was on when the app last ran, before anything has played.
    var restoredSong: AudioItem? {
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
    /// songs changed since the last one, of the queue itself (`PlaybackQueueSaver`). This only
    /// captures the values.
    private func persistQueueSnapshot() {
        guard queueSaver.store != nil else { return }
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
        queueSaver.schedule(
            revision: revision,
            state: state,
            queue: queue,
            queueBeforeShuffle: queueBeforeShuffle,
            libraryFilter: libraryItemFilter?()
        )
    }

    /// Writes any pending queue snapshot now, e.g. when the app moves to the background.
    func flushQueueSnapshot() {
        queueSaver.flush()
    }

    private func clearQueueSnapshot() {
        queueSaver.clear()
    }

    // MARK: Engine events

    /// After a media services reset every player object from before is dead: play did nothing
    /// until the app was relaunched. The audio session is set up again, the engine is replaced
    /// with a new one carrying the same observers, and the current track opens again where it
    /// was, playing or paused as it was.
    func handleMediaServicesReset() {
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

    func handleStatusChange(of item: AVPlayerItem) {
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

    func handlePeriodicTime(_ time: CMTime) {
        // The engine moved on to the queued next track; this tick already belongs to it.
        if adoptQueuedNextTrackIfAdvanced() { return }
        guard sourceLookupTask == nil, !isTranscodeReleased, !isSeeking else { return }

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
        saveQueuePositionIfDue()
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

    /// Playing in the background can go on for hours without a pause or a track change, and end with
    /// the app being closed or the battery running out. The next launch resumes from this position.
    private func saveQueuePositionIfDue() {
        guard engine.timeControlStatus == .playing else { return }
        let now = Date()
        guard now.timeIntervalSince(lastQueuePositionSave) >= queuePositionSaveInterval else { return }
        lastQueuePositionSave = now
        persistQueueSnapshot()
    }

    func syncPlaybackStateFromEngine(forceNowPlaying: Bool) {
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
        guard let session, let currentPlaySessionId, currentSong.netease == nil else { return }
        reportQueue.enqueue(PlaybackReport(
            kind: .heard,
            item: currentPlaybackMedia ?? currentSong,
            session: session,
            playSessionId: currentPlaySessionId,
            playMethod: currentPlaybackReportMethod,
            position: max(0, elapsed),
            isPaused: false
        ))
    }

    func setBuffering(_ value: Bool) {
        guard isBuffering != value else { return }
        isBuffering = value
    }

    func handlePlaybackStalled(for itemId: ObjectIdentifier) {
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

    // MARK: Reports

    private func reportPlaybackStarted(position: TimeInterval) {
        guard let currentSong, let session, let currentPlaySessionId else { return }

        let item = currentPlaybackMedia ?? currentSong
        let clampedPosition = max(0, position)
        lastPlaybackProgressReport = Date()
        lastPlaybackPositionNotification = lastPlaybackProgressReport
        notifyPlaybackPosition(position: clampedPosition, isFinished: false, isCheckpoint: true)
        // NetEase tracks aren't in the server's library, so there's nothing to report to it.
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

    // MARK: Lyrics

    /// Reads `songId`'s lyrics from `source`. A read that failed (rather than finding no lyrics)
    /// runs again the next time the lyrics panel opens; so does one without a source to read from
    /// when `retriesWithoutSource`.
    private func loadLyrics(songId: String, from source: LyricsSource?, retriesWithoutSource: Bool) {
        lyricsTask?.cancel()
        lyrics = []
        lyricsSongId = songId
        lyricsNeedRetry = false
        isLoadingLyrics = false
        guard let source else {
            lyricsNeedRetry = retriesWithoutSource
            return
        }

        isLoadingLyrics = true
        lyricsTask = Task { [weak self] in
            let lines = await source.read()
            guard let self, !Task.isCancelled, self.lyricsSongId == songId else { return }
            self.lyrics = lines ?? []
            self.lyricsNeedRetry = lines == nil
            self.isLoadingLyrics = false
        }
    }
}

/// A queue edit asked for at launch while only the current song had been read. It's made once
/// the saved queue is in place (`PlayerController.editsAwaitingRestoredQueue`).
private enum QueueEditAwaitingRestore {
    /// 下一首播放 (`offsetFromCurrent` 1) or 添加到队尾 (nil).
    case insert(AudioItem, offsetFromCurrent: Int?)
    /// The song was deleted from the server.
    case removeDeleted(AudioItem)
}

private extension TimeInterval {
    func validDuration(fallback: TimeInterval) -> TimeInterval {
        guard isFinite, self > 0 else { return fallback }
        return self
    }
}
