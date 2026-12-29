import AVFoundation
import Foundation

// Keeping the current track playing through what goes wrong: a stream that stalls, a network
// that goes away or changes (and the server moving on or off the local network with it), a
// quality change, and sources that fail in turn.
extension PlayerController {
    // MARK: Network changes

    /// The network went away (`PlaybackNetworkMonitor.onOffline`). Nothing can be reconnected
    /// until one is back, and its return counts as a change.
    func handleNetworkLoss() {
        networkRecoveryTask?.cancel()
        networkRecoveryTask = nil
        discardPreparedNextTrack()
    }

    /// Back online, or on another network (`PlaybackNetworkMonitor.onNetworkChange`).
    func handleNetworkChange(isCellular: Bool) {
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

    /// The local check settled the network kind (`PlaybackNetworkMonitor.onLocalServerSettled`);
    /// only a failed check downgrades 局域网 to 外网 Wi-Fi.
    func handleLocalServerSettled(addressChanged: Bool, kindChanged: Bool) {
        if addressChanged || kindChanged {
            // A next track opened ahead at the old address or quality doesn't fit any more.
            discardPreparedNextTrack()
        }
        if hasPendingNetworkRecovery {
            // The reconnect that waited for this check runs now, once, at the new address and quality.
            performNetworkRecovery()
        } else if kindChanged {
            restartIfQualityChanged(waitsForBuffer: true)
        }
    }

    /// Restarts a streaming Emby track at its position when the quality for the current network
    /// now serves it differently. NetEase songs are left alone. A quality the user has just
    /// picked applies at once. One that changed because the network did (`waitsForBuffer`) waits
    /// as any reconnect for a network change does, while the track plays on from its buffer.
    func restartIfQualityChanged(waitsForBuffer: Bool) {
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
        guard waitsForBuffer else {
            // The buffer of a healthy stream never runs low, so waiting for it would leave the
            // rest of the track (an hour of an audiobook) at the quality the user just changed.
            reconnectCurrentTrack()
            return
        }
        // Playing from a long buffer, the new quality applies once that runs low, or from the
        // next track: restarting at once only makes a dropout.
        reconnectWhenBufferRunsLow(reason: "quality change")
    }

    // MARK: Long pauses

    func beginLongPause() {
        endLongPause()
        guard currentStreamURL?.transcode != nil else { return }
        pausedAt = Date()
        longPauseTask = Task { [weak self, longPause] in
            try? await Task.sleep(for: .seconds(longPause))
            guard !Task.isCancelled else { return }
            self?.releaseTranscode()
        }
    }

    func endLongPause() {
        pausedAt = nil
        longPauseTask?.cancel()
        longPauseTask = nil
    }

    // MARK: Stalls

    /// Arms an 8 s timer whenever a network stream is waiting for data or a seek hasn't landed.
    /// A connection that died with the network (e.g. Wi-Fi to cellular) otherwise leaves the
    /// player waiting forever: no sound, frozen clock, until the next track.
    func updateStallWatchdog() {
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
    func clearStallRecoveryIfSettled() {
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
    func reconnectCurrentTrack(at position: TimeInterval? = nil) {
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
            // recovery itself (`handleLocalServerSettled`), so the track restarts only once.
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
    func runDeferredReconnectIfDue() -> Bool {
        guard hasDeferredReconnect, wantsPlayback, !isSwitchingTracks, !isSeeking, sourceLookupTask == nil,
              let item = activeItem, engine.currentItem === item,
              DeferredReconnect.isDue(bufferedAhead: bufferedAhead(in: item), remaining: remainingPlaybackTime)
        else { return false }
        runDeferredReconnect()
        return true
    }

    func runDeferredReconnect(at position: TimeInterval? = nil) {
        guard hasDeferredReconnect else { return }
        hasDeferredReconnect = false
        print("[Player] Reconnecting for the earlier network or quality change")
        // `start` drops the prepared next track too, as a reconnect at once would have.
        reconnectCurrentTrack(at: position)
    }

    /// Seconds of `item` loaded ahead of `position` (its current time by default), or nil when
    /// nothing loaded covers that position.
    func bufferedAhead(in item: AVPlayerItem, at position: TimeInterval? = nil) -> TimeInterval? {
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
    func retryFailedPlayback() {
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
    func handleAllSourcesFailed() {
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

        failedStreamSources = FailedStreamSources()
        // The retry path restarts the track on the network as it is then.
        hasDeferredReconnect = false
        // A failed track doesn't reach its end, so nothing should follow on from it.
        discardPreparedNextTrack(adoptingAdvance: false)
        // Stops the engine too, so a stream that later recovers on its own can't start playing
        // behind a "failed" UI.
        showPlaybackFailure()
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

    // MARK: Failover

    /// The item's status and its failed-to-play-to-end notification can both report one
    /// failure; only the first moves on to the next source.
    func handleFailure(of item: AVPlayerItem, error: Error?) {
        guard item === activeItem, item !== failedItem else { return }
        failedItem = item
        handleItemFailure(error)
    }

    func handleItemFailure(_ error: Error?) {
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

        // The server stopped answering at its local address. Its other URLs there would each
        // time out in turn, so go straight to its public address and check the network again.
        let localServerStoppedAnswering = isLocalCandidate(failedCandidate)
            && StreamSources.isConnectionFailure(error)
        let nextIndex = StreamSources.fallbackIndex(
            after: streamCandidateIndex,
            in: streamCandidates,
            skippingLocal: localServerStoppedAnswering,
            localServerURL: streamLocalServerURL,
            signedInServerURL: session?.serverURL
        )
        if localServerStoppedAnswering {
            forgetLocalServer()
        }
        guard nextIndex < streamCandidates.count else {
            handleAllSourcesFailed()
            return
        }

        setBuffering(true)
        currentPlaybackReportMethod = StreamSources.playbackReportMethod(for: streamCandidates[nextIndex])
        print("[Player] Retrying with fallback stream URL \(nextIndex + 1)/\(streamCandidates.count)")
        replaceCurrentItem(
            with: streamCandidates[nextIndex],
            startAt: elapsed,
            candidateIndex: nextIndex
        )
    }

    /// Remembers that `resource` failed for `song`, so reconnects skip it.
    private func markCandidateFailed(_ resource: AuthenticatedURL, for song: AudioItem) {
        failedStreamSources.insert(resource, for: song.id)
    }

    /// Whether `resource` points at the server's local address rather than the one signed in with.
    private func isLocalCandidate(_ resource: AuthenticatedURL) -> Bool {
        StreamSources.isLocal(resource, localServerURL: streamLocalServerURL, signedInServerURL: session?.serverURL)
    }

    /// The server stopped answering at its local address: later tracks go through its public
    /// address until a fresh check finds it there again.
    func forgetLocalServer() {
        guard localServerURL != nil else { return }
        networkMonitor.forgetLocalServerAddress()
        discardPreparedNextTrack()
        detectLocalServer()
    }
}
