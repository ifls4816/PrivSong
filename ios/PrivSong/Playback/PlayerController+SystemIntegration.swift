import AVFoundation
import Foundation
import UIKit

/// What the lock screen, Control Center, CarPlay and headphones may do with the current track.
struct RemoteCommandAvailability: Equatable {
    let canGoNext: Bool
    let canGoPrevious: Bool
    let canSeek: Bool
    let isSpokenAudio: Bool
    let hasPlayableItem: Bool
}

// The player's side of the system: remote commands, the engine's and its items' observers, audio
// session notifications, and what Now Playing shows.
extension PlayerController {
    // MARK: Remote commands and observers

    func configureRemoteCommands() {
        remoteCommands.onPlay = { [weak self] in
            Task { @MainActor in self?.resume() }
        }
        remoteCommands.onPause = { [weak self] in
            Task { @MainActor in self?.pause() }
        }
        remoteCommands.onTogglePlayPause = { [weak self] in
            Task { @MainActor in self?.togglePlayPauseFromRemote() }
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

    /// On Apple TV one press of the remote's play button can come twice, to the page on screen and
    /// as the system's remote command.
    func togglePlayPauseFromRemote() {
        #if os(tvOS)
        let now = Date()
        guard now.timeIntervalSince(lastRemoteToggle) > 0.4 else { return }
        lastRemoteToggle = now
        #endif
        togglePlayPause()
    }

    /// The observers that belong to the engine itself. A new engine (after a media services reset)
    /// gets them again; `removeEngineObservers` takes them off the old one first.
    func configureEngineObservers() {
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
    func removeEngineObservers() {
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
    func configureItemObservers() {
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

    func configureAudioSessionObservers() {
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

    func observeStatus(of item: AVPlayerItem) {
        itemStatusObserver = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            Task { @MainActor in
                self?.handleStatusChange(of: observedItem)
            }
        }
    }

    func observeBuffering(of item: AVPlayerItem) {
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

    // MARK: Now Playing

    func syncNowPlaying(force: Bool) {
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
    func syncRemoteCommandAvailability() {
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

    // MARK: Audio session

    private func handleInterruption(rawType: UInt?, rawOptions: UInt?) {
        guard let rawType,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else {
            return
        }

        switch type {
        case .began:
            // `pause()` clears it, so that a pause made during the interruption lasts.
            let wasPlaying = isPlaying
            pause()
            shouldResumeAfterInterruption = wasPlaying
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
        // Nobody asked for this pause, and a call can move Bluetooth headphones to another route
        // on its own: what the interruption's end does stays as it was.
        let resumesAfterInterruption = shouldResumeAfterInterruption
        pause()
        shouldResumeAfterInterruption = resumesAfterInterruption
    }

    func loadArtwork(for song: AudioItem, session: ServerSession) {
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
}
