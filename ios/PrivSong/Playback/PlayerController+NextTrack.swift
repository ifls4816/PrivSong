import AVFoundation
import Foundation

// MARK: Next-track preload
//
// About 20 s before the current track ends, the entry that follows it is opened the way
// `start` would open it (sources for this network and quality, or a NetEase stream URL), and
// its first source is loaded far enough to know it plays. Once the current item is loaded to
// its end, the next one waits in the engine's queue and follows it without a gap; otherwise
// the end of the track swaps it in. When anything goes wrong, the track starts the usual way.
// `NextTrackPreload` keeps track of what was prepared for which entry; this drives it.

extension PlayerController {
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
    #endif

    /// Runs on each periodic tick: drops a prepared next track that no longer fits, starts
    /// preparing one near the end of the track, and queues it once the current item allows.
    func updateNextTrackPreload() {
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
    func dropStalePreparedNextTrack() {
        guard nextTrackPreload.isStale(comparedWith: currentNextTrackTarget(), now: Date()) else { return }
        discardPreparedNextTrack()
    }

    /// Drops the prepared next track: the preparation in flight, its stream and its place in the
    /// engine's queue. `adoptingAdvance` first makes a queued track the engine has already moved
    /// on to the current one, so it isn't left playing behind the player's back.
    func discardPreparedNextTrack(adoptingAdvance: Bool = true) {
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
    func dequeuePreparedNextItem() {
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
              let index = PlaybackQueue.nextIndex(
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
    var remainingPlaybackTime: TimeInterval {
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
        let ordered = failedStreamSources.remaining(of: candidates, for: media.id)
        guard let resource = ordered.first else { return nil }
        let localServer = target.route.localServerURL
        let isLocal = localServer.map { StreamSources.serverKey(resource.url) == StreamSources.serverKey($0) } ?? false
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
            if isLocal, !Task.isCancelled, localServerURL == localServer, StreamSources.isConnectionFailure(error) {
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

    func makePlayerItem(asset: AVURLAsset) -> AVPlayerItem {
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 45
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = true
        return item
    }

    /// Whether the prepared stream is one that already failed for its song since it was opened.
    private func preparedStreamHasFailed(_ prepared: PreparedNextTrack) -> Bool {
        failedStreamSources.contains(prepared.resource, for: prepared.song.id)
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
    /// Makes the prepared track's item the engine's current one: already there when the engine
    /// moved on to it by itself, one step on when it waits in the queue (keeping what it has
    /// loaded), otherwise a new item on the stream opened ahead.
    func installPreparedItem(_ prepared: PreparedNextTrack) -> AVPlayerItem {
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
    func adoptQueuedNextTrackIfAdvanced() -> Bool {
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
    func handleEngineCurrentItemChange() {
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
    func waitForQueuedAdvance() {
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
}
