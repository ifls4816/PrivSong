import Foundation
import os
import SwiftUI
import XCTest
@testable import PrivSong

final class RegressionTests: XCTestCase {
    @MainActor
    func testPlayerTitleInkTracksTheDragAndBothAppearances() {
        var page = EnvironmentValues()
        page.colorScheme = .dark
        var bar = page
        bar.colorScheme = .light
        for label in [Color.primary, Color.secondary] {
            func ink(_ progress: CGFloat, from scheme: ColorScheme) -> Color.Resolved {
                PlayerTitleInk(label: label, sourceScheme: scheme, progress: progress)
                    .color(in: page).resolve(in: page)
            }
            let start = label.resolve(in: bar)
            let end = label.resolve(in: page)
            XCTAssertEqual(ink(0, from: .light).red, start.red, accuracy: 0.001)
            XCTAssertEqual(ink(0, from: .light).opacity, start.opacity, accuracy: 0.001)
            XCTAssertEqual(ink(1, from: .light).red, end.red, accuracy: 0.001)
            XCTAssertEqual(ink(1, from: .light).opacity, end.opacity, accuracy: 0.001)
            XCTAssertGreaterThan(ink(0.5, from: .light).red, start.red)
            XCTAssertLessThan(ink(0.5, from: .light).red, end.red)
            XCTAssertEqual(ink(0.5, from: .dark).red, end.red, accuracy: 0.001)
        }
    }

    func testPlayerPullCanCancelOrFinishFromTheSamePosition() {
        XCTAssertTrue(PlayerPull.startsDismissal(CGSize(width: 3, height: 12)))
        XCTAssertFalse(PlayerPull.startsDismissal(CGSize(width: 15, height: 3)))
        XCTAssertFalse(PlayerPull.startsDismissal(CGSize(width: 1, height: -10)))
        let height: CGFloat = 800
        XCTAssertEqual(PlayerPull.expansion(distance: -20, height: height), 1)
        XCTAssertEqual(PlayerPull.expansion(distance: 272, height: height), 0.5, accuracy: 0.001)
        XCTAssertEqual(PlayerPull.expansion(distance: 800, height: height), 0)
        XCTAssertFalse(PlayerPull.shouldDismiss(distance: 50, velocity: 100, height: height))
        XCTAssertTrue(PlayerPull.shouldDismiss(distance: 50, velocity: 700, height: height))
        XCTAssertTrue(PlayerPull.shouldDismiss(distance: 280, velocity: 0, height: height))
    }

    func testPullInterruptsOpeningFromTheVisibleFrame() {
        let height: CGFloat = 800
        for start: CGFloat in [0.08, 0.35, 0.80] {
            XCTAssertEqual(PlayerPull.expansion(from: start, distance: 0, height: height), start)
            XCTAssertLessThan(PlayerPull.expansion(from: start, distance: 8, height: height), start)
            XCTAssertFalse(PlayerPull.shouldDismiss(from: start, distance: 8, velocity: 0, height: height))
            XCTAssertTrue(PlayerPull.shouldDismiss(from: start, distance: 8, velocity: 800, height: height))
            XCTAssertTrue(PlayerPull.shouldDismiss(from: start, distance: height * start * 0.35, velocity: 0, height: height))
            XCTAssertEqual(PlayerPull.expansion(from: start, distance: height, height: height), 0)
        }
    }

    @MainActor
    func testDragCancelsThePreviousAnimationAndItsCompletion() async throws {
        let presentation = PlayerPresentationProgress()
        presentation.track(0.45)
        var finishedOpening = false
        presentation.animate(to: 1, duration: 0.04, curve: PlayerPresentationProgress.openingCurve) { finishedOpening = true }
        presentation.track(0.40)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(presentation.visible, 0.40)
        XCTAssertFalse(finishedOpening)
    }

    @MainActor
    func testPlayerOpeningSettlesContinuouslyAtTheScreenEdge() {
        let curve = PlayerPresentationProgress.openingCurve
        for refreshRate in [60.0, 120.0] {
            let step = 1 / (0.38 * refreshRate)
            let last = 1 - curve.value(at: 1 - step)
            let previous = curve.value(at: 1 - step) - curve.value(at: 1 - 2 * step)
            XCTAssertGreaterThan(last, 0)
            XCTAssertLessThan(last, previous)
            XCTAssertLessThan(last * 740, 1) // Remaining travel in points on a typical phone.
        }
        XCTAssertEqual(curve.value(at: 1), 1)
    }

    @MainActor
    func testPlayerPanelGrowsFromEitherAccessoryPlacement() {
        let screen = CGRect(x: 0, y: 0, width: 390, height: 844)
        for bar in [CGRect(x: 12, y: 710, width: 366, height: 48),
                    CGRect(x: 92, y: 760, width: 236, height: 48)] {
            let start = PlayerPanelMask(source: bar, progress: 0).panel(in: screen)
            let middle = PlayerPanelMask(source: bar, progress: 0.5).panel(in: screen)
            let end = PlayerPanelMask(source: bar, progress: 1).panel(in: screen)
            XCTAssertEqual(start, bar)
            XCTAssertEqual(middle.midY, (screen.midY + bar.midY) / 2, accuracy: 0.001)
            XCTAssertEqual(end, screen)
        }
    }

    @MainActor
    func testPlaybackModeCyclesThroughRepeatAndShuffle() throws {
        let player = PlayerController()
        player.addToQueueEnd(try song("first"))
        player.addToQueueEnd(try song("second"))

        player.cyclePlaybackMode()
        XCTAssertEqual(player.repeatMode, .all)
        XCTAssertFalse(player.isShuffleEnabled)
        player.cyclePlaybackMode()
        XCTAssertEqual(player.repeatMode, .one)
        XCTAssertFalse(player.isShuffleEnabled)
        player.cyclePlaybackMode()
        XCTAssertEqual(player.repeatMode, .none)
        XCTAssertTrue(player.isShuffleEnabled)
        player.cyclePlaybackMode()
        XCTAssertEqual(player.repeatMode, .none)
        XCTAssertFalse(player.isShuffleEnabled)
    }

    @MainActor
    func testPauseDuringAnInterruptionLastsPastItsEnd() {
        let player = PlayerController()
        player.shouldResumeAfterInterruption = true
        // The sleep timer or a pause tap.
        player.pause()
        XCTAssertFalse(player.shouldResumeAfterInterruption)
    }

    @MainActor
    func testUpcomingTracksKeepTheirEntryIDsWhenMovedInEitherDirection() throws {
        let player = PlayerController()
        let repeated = try song("repeated")
        player.addToQueueEnd(repeated)
        player.addToQueueEnd(try song("middle"))
        player.addToQueueEnd(repeated)
        player.addToQueueEnd(try song("last"))
        let initial = player.upcomingQueueSnapshot.map(\.id)
        XCTAssertEqual(Set(initial).count, 4)

        player.moveUpcomingQueueItem(from: 0, to: 3)
        XCTAssertEqual(player.upcomingQueueSnapshot.map(\.id), [initial[1], initial[2], initial[3], initial[0]])
        XCTAssertEqual(player.upcomingQueueSnapshot.map(\.song.id), ["middle", "repeated", "last", "repeated"])

        player.moveUpcomingQueueItem(from: 3, to: 0)
        XCTAssertEqual(player.upcomingQueueSnapshot.map(\.id), initial)
    }

    @MainActor
    func testPlayNextAfterSecondOccurrenceKeepsQueuePosition() throws {
        let player = PlayerController()
        let tracks = try ["A", "B", "A", "C"].map { try song($0) }
        player.play(song: tracks[2], in: tracks, selectedQueueIndex: 2, session: session())
        defer { player.setSession(nil, forgetPreviousAccount: true) }
        XCTAssertEqual(player.upcomingQueueSnapshot.map(\.song.id), ["C"])
        player.playNext(try song("D"))
        XCTAssertEqual(player.upcomingQueueSnapshot.map(\.song.id), ["D", "C"])
    }

    /// Views pass the whole library as the list; another tap in it used to encode and write the
    /// whole queue again, and rebuild every entry.
    @MainActor
    func testPlayingFromTheSameListAgainDoesNotRewriteTheQueue() throws {
        let tracks = try ["A", "B", "C"].map { try song($0) }
        let account = session()
        let player = PlayerController()
        player.play(song: tracks[0], in: tracks, selectedQueueIndex: 0, session: account)
        defer { player.setSession(nil, forgetPreviousAccount: true) }
        XCTAssertTrue(player.hasPendingQueueWriteForTesting)
        player.flushQueueSnapshot()
        let revision = player.queueRevisionForTesting
        let upcoming = player.upcomingQueueSnapshot.map(\.id)

        // Another song of the same list: only the small state is saved, and the entries stay.
        player.play(song: tracks[1], in: tracks, selectedQueueIndex: 1, session: account)
        XCTAssertEqual(player.queueRevisionForTesting, revision)
        XCTAssertFalse(player.hasPendingQueueWriteForTesting)
        XCTAssertEqual(player.upcomingQueueSnapshot.map(\.id), Array(upcoming.dropFirst()))

        // Another list is another queue to save.
        player.play(song: tracks[0], in: Array(tracks.prefix(2)), selectedQueueIndex: 0, session: account)
        XCTAssertNotEqual(player.queueRevisionForTesting, revision)
        XCTAssertTrue(player.hasPendingQueueWriteForTesting)
    }

    /// At launch the current song is read ahead of the saved queue. A song added to the queue
    /// before the queue was read used to be added to that one song, which was then saved in the
    /// saved queue's place.
    @MainActor
    func testQueueEditsMadeWhileTheSavedQueueIsReadAreMadeOnIt() throws {
        let tracks = try ["A", "B", "C", "D"].map { try song($0) }
        let player = PlayerController()
        player.setSession(session())
        defer { player.setSession(nil, forgetPreviousAccount: true) }
        let state = PlaybackQueueSnapshotStore.State(
            queueRevision: UUID(), currentSongID: "B", currentQueueIndex: 1,
            currentPosition: 12, isShuffleEnabled: false, repeatMode: .none, currentSong: tracks[1]
        )
        player.applyRestoredCurrentSongForTesting(state)
        XCTAssertEqual(player.restoredSong?.id, "B")

        // Until the queue is read nothing is changed, and nothing is saved over it.
        player.playNext(try song("X"))
        player.addToQueueEnd(try song("Y"))
        player.clearUpcomingQueue()
        XCTAssertEqual(player.queue.map(\.id), ["B"])
        XCTAssertFalse(player.hasPendingQueueWriteForTesting)

        player.applyRestoredQueueSnapshotForTesting(queueSnapshot(of: tracks, state: state))
        XCTAssertEqual(player.queue.map(\.id), ["A", "B", "X", "C", "D", "Y"])
        XCTAssertEqual(player.restoredSong?.id, "B")
        XCTAssertEqual(player.restoredQueuePosition, 12)
        XCTAssertTrue(player.hasPendingQueueWriteForTesting)
    }

    /// With no saved queue to read, the song read ahead is the queue, and the edits are made on it.
    @MainActor
    func testQueueEditsAreMadeOnTheSongReadAheadWhenNoQueueWasSaved() throws {
        let saved = try song("B")
        let player = PlayerController()
        player.applyRestoredCurrentSongForTesting(PlaybackQueueSnapshotStore.State(
            queueRevision: UUID(), currentSongID: "B", currentQueueIndex: 0,
            currentPosition: 0, isShuffleEnabled: false, repeatMode: .none, currentSong: saved
        ))
        player.playNext(try song("X"))
        XCTAssertEqual(player.queue.map(\.id), ["B"])

        player.applyRestoredQueueSnapshotForTesting(nil)
        XCTAssertEqual(player.queue.map(\.id), ["B", "X"])
        XCTAssertEqual(player.restoredSong?.id, "B")
    }

    /// Playing from another list before the saved queue is read replaces it, and the edits that
    /// were waiting for it go with it.
    @MainActor
    func testPlayingAnotherListWhileTheSavedQueueIsReadReplacesIt() throws {
        let tracks = try ["A", "B", "C", "D"].map { try song($0) }
        let other = try ["P", "Q"].map { try song($0) }
        let account = session()
        let player = PlayerController()
        player.setSession(account)
        defer { player.setSession(nil, forgetPreviousAccount: true) }
        let state = PlaybackQueueSnapshotStore.State(
            queueRevision: UUID(), currentSongID: "B", currentQueueIndex: 1,
            currentPosition: 12, isShuffleEnabled: false, repeatMode: .none, currentSong: tracks[1]
        )
        player.applyRestoredCurrentSongForTesting(state)
        player.playNext(try song("X"))
        player.play(song: other[0], in: other, selectedQueueIndex: 0, session: account)

        player.applyRestoredQueueSnapshotForTesting(queueSnapshot(of: tracks, state: state))
        XCTAssertEqual(player.queue.map(\.id), ["P", "Q"])
    }

    /// The playback mode can change in that time as well. Shuffling the one song read ahead used
    /// to take the saved queue's place; now the saved queue is put in the new mode's order once
    /// it's read.
    @MainActor
    func testShuffleSwitchedWhileTheSavedQueueIsReadReordersIt() throws {
        let tracks = try ["A", "B", "C", "D"].map { try song($0) }

        // Saved on 单曲循环, in order; the next mode is 随机.
        let shuffling = PlayerController()
        let inOrder = PlaybackQueueSnapshotStore.State(
            queueRevision: UUID(), currentSongID: "C", currentQueueIndex: 2,
            currentPosition: 0, isShuffleEnabled: false, repeatMode: .one, currentSong: tracks[2]
        )
        shuffling.applyRestoredCurrentSongForTesting(inOrder)
        shuffling.cyclePlaybackMode()
        XCTAssertTrue(shuffling.isShuffleEnabled)
        shuffling.applyRestoredQueueSnapshotForTesting(queueSnapshot(of: tracks, state: inOrder))
        XCTAssertTrue(shuffling.isShuffleEnabled)
        XCTAssertEqual(shuffling.repeatMode, .none)
        XCTAssertEqual(shuffling.queue.first?.id, "C")
        XCTAssertEqual(shuffling.restoredSong?.id, "C")
        XCTAssertEqual(Set(shuffling.queue.map(\.id)), ["A", "B", "C", "D"])
        // Back to 顺序播放: the order the queue was saved in.
        shuffling.cyclePlaybackMode()
        XCTAssertEqual(shuffling.queue.map(\.id), ["A", "B", "C", "D"])
        XCTAssertEqual(shuffling.restoredSong?.id, "C")

        // Saved on 随机; the next mode is 顺序播放.
        let ordering = PlayerController()
        let shuffledOrder = [tracks[1], tracks[3], tracks[0], tracks[2]]
        let shuffled = PlaybackQueueSnapshotStore.State(
            queueRevision: UUID(), currentSongID: "B", currentQueueIndex: 0,
            currentPosition: 0, isShuffleEnabled: true, repeatMode: .none, currentSong: tracks[1]
        )
        ordering.applyRestoredCurrentSongForTesting(shuffled)
        ordering.cyclePlaybackMode()
        XCTAssertFalse(ordering.isShuffleEnabled)
        ordering.applyRestoredQueueSnapshotForTesting(
            queueSnapshot(of: shuffledOrder, beforeShuffle: tracks, state: shuffled)
        )
        XCTAssertFalse(ordering.isShuffleEnabled)
        XCTAssertEqual(ordering.queue.map(\.id), ["A", "B", "C", "D"])
        XCTAssertEqual(ordering.restoredSong?.id, "B")
    }

    /// A network change used to restart a stream playing fine from a long buffer: a dropout and
    /// a rebuffer on every Wi-Fi↔cellular handoff.
    func testNetworkReconnectWaitsWhileTheBufferLasts() throws {
        // Playing with plenty buffered ahead: the reconnect waits. Paused or short: at once.
        XCTAssertTrue(DeferredReconnect.canDefer(bufferedAhead: 40, isPlaying: true))
        XCTAssertFalse(DeferredReconnect.canDefer(bufferedAhead: 12, isPlaying: true))
        XCTAssertFalse(DeferredReconnect.canDefer(bufferedAhead: 40, isPlaying: false))
        XCTAssertFalse(DeferredReconnect.canDefer(bufferedAhead: nil, isPlaying: true))

        // It runs once less than 10 s is buffered ahead, or nothing covers the position.
        XCTAssertFalse(DeferredReconnect.isDue(bufferedAhead: 30, remaining: 200))
        XCTAssertFalse(DeferredReconnect.isDue(bufferedAhead: 10.5, remaining: 200))
        XCTAssertTrue(DeferredReconnect.isDue(bufferedAhead: 9, remaining: 200))
        XCTAssertTrue(DeferredReconnect.isDue(bufferedAhead: nil, remaining: 200))
        // Not when the buffer reaches the end of the track: it plays out, and the next track
        // starts on the new network.
        XCTAssertFalse(DeferredReconnect.isDue(bufferedAhead: 8, remaining: 8.2))
        XCTAssertFalse(DeferredReconnect.isDue(bufferedAhead: nil, remaining: 0.3))

        XCTAssertEqual(DeferredReconnect.bufferedAhead(of: 40, in: [0...70]), 30)
        XCTAssertEqual(DeferredReconnect.bufferedAhead(of: 40, in: [0...20, 35...90]), 50)
        XCTAssertEqual(try XCTUnwrap(DeferredReconnect.bufferedAhead(of: 39.8, in: [40...60])), 20.2, accuracy: 0.001)
        XCTAssertNil(DeferredReconnect.bufferedAhead(of: 80, in: [0...70]))
        XCTAssertNil(DeferredReconnect.bufferedAhead(of: .nan, in: [0...70]))
        XCTAssertNil(DeferredReconnect.bufferedAhead(of: 10, in: []))
    }

    func testNextAndPreviousMoveThroughTheQueueAndWrapOnlyWhenAsked() {
        XCTAssertEqual(PlaybackQueue.entryIndex(from: 1, offset: 1, queueCount: 3, wraps: false), 2)
        XCTAssertEqual(PlaybackQueue.entryIndex(from: 1, offset: -1, queueCount: 3, wraps: false), 0)
        XCTAssertNil(PlaybackQueue.entryIndex(from: 2, offset: 1, queueCount: 3, wraps: false))
        XCTAssertNil(PlaybackQueue.entryIndex(from: 0, offset: -1, queueCount: 3, wraps: false))
        XCTAssertEqual(PlaybackQueue.entryIndex(from: 2, offset: 1, queueCount: 3, wraps: true), 0)
        XCTAssertEqual(PlaybackQueue.entryIndex(from: 0, offset: -1, queueCount: 3, wraps: true), 2)
        XCTAssertNil(PlaybackQueue.entryIndex(from: 0, offset: 1, queueCount: 0, wraps: true))
    }

    func testNextTrackPreloadPicksWhatPlaysWhenTheTrackEnds() {
        XCTAssertEqual(PlaybackQueue.nextIndex(after: 0, queueCount: 3, repeatMode: .none), 1)
        XCTAssertNil(PlaybackQueue.nextIndex(after: 2, queueCount: 3, repeatMode: .none))
        XCTAssertEqual(PlaybackQueue.nextIndex(after: 2, queueCount: 3, repeatMode: .all), 0)
        XCTAssertEqual(PlaybackQueue.nextIndex(after: 0, queueCount: 1, repeatMode: .all), 0)
        // Repeat-one replays the current track: nothing to prepare.
        XCTAssertNil(PlaybackQueue.nextIndex(after: 0, queueCount: 3, repeatMode: .one))
        XCTAssertNil(PlaybackQueue.nextIndex(after: 0, queueCount: 0, repeatMode: .all))
    }

    func testNextTrackIsPreparedOnceNearTheEnd() {
        var preload = NextTrackPreload()
        let target = preloadTarget()
        XCTAssertNil(preload.beginIfDue(target, remaining: 45, canPrepare: true))
        XCTAssertNil(preload.beginIfDue(target, remaining: 15, canPrepare: false))
        XCTAssertNil(preload.beginIfDue(nil, remaining: 15, canPrepare: true))
        XCTAssertNil(preload.beginIfDue(target, remaining: 1, canPrepare: true))
        XCTAssertEqual(preload.beginIfDue(target, remaining: 19.5, canPrepare: true), target)
        // One preparation per track: the next ticks don't start another.
        XCTAssertNil(preload.beginIfDue(target, remaining: 19, canPrepare: true))
        let now = Date()
        XCTAssertFalse(preload.canStart(target, now: now))
        XCTAssertTrue(preload.markReady(target, now: now))
        XCTAssertTrue(preload.canStart(target, now: now.addingTimeInterval(20)))
        XCTAssertNil(preload.beginIfDue(target, remaining: 10, canPrepare: true))
    }

    func testFailedPreparationWaitsForAChangeBeforeTryingAgain() {
        var preload = NextTrackPreload()
        let target = preloadTarget()
        XCTAssertNotNil(preload.beginIfDue(target, remaining: 20, canPrepare: true))
        preload.markFailed(target)
        XCTAssertEqual(preload.phase, .failed(target))
        XCTAssertNil(preload.beginIfDue(target, remaining: 18, canPrepare: true))
        XCTAssertFalse(preload.isStale(comparedWith: target, now: Date()))
        XCTAssertFalse(preload.canStart(target, now: Date()))
        // A seek or a network change resets it; then it may be tried again.
        preload.reset()
        XCTAssertNotNil(preload.beginIfDue(target, remaining: 18, canPrepare: true))
        // Another entry coming next makes the failed attempt stale too.
        preload.markFailed(target)
        XCTAssertTrue(preload.isStale(comparedWith: preloadTarget(entryID: UUID()), now: Date()))
    }

    func testPreparedNextTrackIsDroppedWhenWhatPlaysNextChanges() {
        let target = preloadTarget()
        var preload = NextTrackPreload()
        preload.beginIfDue(target, remaining: 20, canPrepare: true)
        let now = Date()
        XCTAssertTrue(preload.markReady(target, now: now))
        XCTAssertFalse(preload.isStale(comparedWith: target, now: now))
        // A queue edit that leaves the same entry next keeps it.
        XCTAssertFalse(preload.isStale(comparedWith: preloadTarget(), now: now))
        let changes: [NextTrackPreload.Target?] = [
            nil, // the end of the queue, or repeat-one
            preloadTarget(entryID: UUID()),
            preloadTarget(queueIndex: 4),
            preloadTarget(songID: "other"),
            preloadTarget(repeatMode: .all),
            preloadTarget(isShuffleEnabled: true),
            preloadTarget(route: .init(networkKind: .cellular, localServerURL: nil, quality: .veryHigh)),
            preloadTarget(route: .init(networkKind: .wifi, localServerURL: nil, quality: .standard)),
            preloadTarget(route: .init(
                networkKind: .localNetwork,
                localServerURL: URL(string: "http://192.168.1.5:8096")!,
                quality: .veryHigh
            ))
        ]
        for change in changes {
            XCTAssertTrue(preload.isStale(comparedWith: change, now: now))
            if let change {
                XCTAssertFalse(preload.canStart(change, now: now))
            }
        }
        let tooLate = now.addingTimeInterval(NextTrackPreload.maximumAge + 1)
        XCTAssertTrue(preload.isStale(comparedWith: target, now: tooLate))
        XCTAssertFalse(preload.canStart(target, now: tooLate))
        XCTAssertFalse(NextTrackPreload().isStale(comparedWith: nil, now: now))
    }

    func testDroppedPreparationCannotCompleteLater() {
        var preload = NextTrackPreload()
        let target = preloadTarget()
        preload.beginIfDue(target, remaining: 20, canPrepare: true)
        preload.reset() // e.g. a seek while the stream was opening
        XCTAssertFalse(preload.markReady(target, now: Date()))
        XCTAssertEqual(preload.phase, .idle)
        // A newer preparation for another entry isn't completed or failed by the old one.
        let other = preloadTarget(entryID: UUID())
        preload.beginIfDue(other, remaining: 20, canPrepare: true)
        XCTAssertFalse(preload.markReady(target, now: Date()))
        preload.markFailed(target)
        XCTAssertEqual(preload.phase, .preparing(other))
        XCTAssertEqual(preload.target, other)
    }

    func testNextTrackQueuesOnlyBehindATrackLoadedToItsEnd() {
        XCTAssertTrue(NextTrackPreload.canQueueBehindCurrent(bufferedUntil: 179.8, itemDuration: 180, remaining: 15))
        XCTAssertFalse(NextTrackPreload.canQueueBehindCurrent(bufferedUntil: 170, itemDuration: 180, remaining: 15))
        XCTAssertFalse(NextTrackPreload.canQueueBehindCurrent(bufferedUntil: nil, itemDuration: 180, remaining: 15))
        XCTAssertFalse(NextTrackPreload.canQueueBehindCurrent(bufferedUntil: 180, itemDuration: .nan, remaining: 15))
        XCTAssertFalse(NextTrackPreload.canQueueBehindCurrent(bufferedUntil: 180, itemDuration: 180, remaining: 0.2))
    }

    @MainActor
    func testQueueModeSeekAndQualityChangesDropThePreparedNextTrack() throws {
        let tracks = try ["A", "B", "C"].map { try song($0) }
        let player = PlayerController()
        player.play(song: tracks[0], in: tracks, selectedQueueIndex: 0, session: session())
        defer { player.setSession(nil, forgetPreviousAccount: true) }

        player.markNextTrackPreparedForTesting()
        XCTAssertEqual(player.preparedNextTrackTarget?.songID, "B")
        // Adding to the end leaves B next: it stays prepared.
        player.addToQueueEnd(try song("E"))
        XCTAssertEqual(player.preparedNextTrackTarget?.songID, "B")
        // 下一首播放 puts D next.
        player.playNext(try song("D"))
        XCTAssertNil(player.preparedNextTrackTarget)

        player.markNextTrackPreparedForTesting()
        XCTAssertEqual(player.preparedNextTrackTarget?.songID, "D")
        player.cyclePlaybackMode()
        XCTAssertNil(player.preparedNextTrackTarget)

        player.markNextTrackPreparedForTesting()
        XCTAssertNotNil(player.preparedNextTrackTarget)
        player.seek(toElapsed: 10)
        XCTAssertNil(player.preparedNextTrackTarget)

        player.markNextTrackPreparedForTesting()
        XCTAssertNotNil(player.preparedNextTrackTarget)
        player.setPlaybackQualityPreferences(PlaybackQualityPreferences(
            cellularQuality: .low, wifiQuality: .low, localNetworkQuality: .low
        ))
        XCTAssertNil(player.preparedNextTrackTarget)

        // Repeat-one replays the current track, so nothing is prepared for it.
        player.cyclePlaybackMode()
        XCTAssertEqual(player.repeatMode, .one)
        player.markNextTrackPreparedForTesting()
        XCTAssertNil(player.preparedNextTrackTarget)
    }

    @MainActor
    func testPreparedNextTrackGoesOnlyToTheEntryItWasPreparedFor() throws {
        let tracks = try ["A", "B", "C"].map { try song($0) }
        let player = PlayerController()
        player.play(song: tracks[0], in: tracks, selectedQueueIndex: 0, session: session())
        defer { player.setSession(nil, forgetPreviousAccount: true) }

        player.markNextTrackPreparedForTesting()
        XCTAssertNil(player.takePreparedNextTrack(for: tracks[2], queueIndex: 2))
        XCTAssertNil(player.takePreparedNextTrack(for: tracks[2], queueIndex: 1))
        XCTAssertNil(player.takePreparedNextTrack(for: tracks[1], queueIndex: nil))
        // Refused, so it's still there for its own entry.
        XCTAssertEqual(player.preparedNextTrackTarget?.songID, "B")
        XCTAssertEqual(player.takePreparedNextTrack(for: tracks[1], queueIndex: 1)?.song.id, "B")
        XCTAssertNil(player.preparedNextTrackTarget)
    }

    private func preloadTarget(
        queueIndex: Int = 3,
        entryID: UUID = preloadEntryID,
        songID: String = "next",
        repeatMode: RepeatMode = .none,
        isShuffleEnabled: Bool = false,
        route: NextTrackPreload.Route = .init(networkKind: .wifi, localServerURL: nil, quality: .veryHigh)
    ) -> NextTrackPreload.Target {
        NextTrackPreload.Target(
            queueIndex: queueIndex,
            entryID: entryID,
            songID: songID,
            repeatMode: repeatMode,
            isShuffleEnabled: isShuffleEnabled,
            route: route
        )
    }

    func testRetryPlaylistCreationAppendsOnlyMissingTracks() async throws {
        let ids = (0..<162).map { "song-\($0)" }
        let fixture = PlaylistFixture(songs: Array(ids.prefix(160)))
        MockEmbyProtocol.handler.withLock { $0 = { fixture.reply(to: $0) } }
        defer { MockEmbyProtocol.handler.withLock { $0 = nil } }
        let playlist = try await mockClient().createPlaylist(
            name: "Mix", songs: try ids.map { try song($0) }, resumingId: "playlist", session: session()
        )
        XCTAssertEqual(playlist.id, "playlist")
        XCTAssertEqual(fixture.songIDs, ids)
    }

    func testServerAddressDefaultsToHTTPSAndPreservesExplicitHTTP() throws {
        XCTAssertEqual(try EmbyClient.normalizedServerURL(" music.example.test/emby ").scheme, "https")
        XCTAssertEqual(try EmbyClient.normalizedServerURL("http://192.168.1.5:8096/emby").scheme, "http")
        XCTAssertThrowsError(try EmbyClient.normalizedServerURL("ftp://music.example.test"))
    }

    func testLocalDetectionGetsAddressesWithTheSessionTokenAndProbesWithoutIt() async throws {
        let account = session()
        let localURL = try XCTUnwrap(URL(string: "http://192.168.1.5:8096/emby"))
        let localProbe = localURL.appending(path: "System/Info/Public")
        let signedInInfo = account.serverURL.appending(path: "System/Info")
        let publicInfo = account.serverURL.appending(path: "System/Info/Public")
        MockEmbyProtocol.handler.withLock { $0 = { request in
            let hasToken = request.value(forHTTPHeaderField: "X-Emby-Authorization")?
                .contains("Token=\"\(account.accessToken)\"") == true
            switch request.url {
            case signedInInfo where hasToken:
                return .json(200, ["Id": "server", "LocalAddresses": [localURL.absoluteString]])
            case publicInfo where !hasToken, localProbe where !hasToken:
                return .json(200, ["Id": "server", "LocalAddresses": []])
            default:
                return .json(403, [:])
            }
        } }
        defer {
            MockEmbyProtocol.handler.withLock { $0 = nil }
            UserDefaults.standard.removeObject(forKey: "LocalServerAddress.\(account.account.id)")
        }

        let result = await mockClient().reachableLocalAddress(for: account)
        XCTAssertEqual(result, localURL)
    }

    func testLocalDetectionFallsBackToPublicInfoAndChecksTheServerID() async throws {
        let account = session()
        let localURL = try XCTUnwrap(URL(string: "http://192.168.1.5:8096"))
        let localProbe = localURL.appending(path: "System/Info/Public")
        let publicInfo = account.serverURL.appending(path: "System/Info/Public")
        let localServerId = OSAllocatedUnfairLock(initialState: "other-server")
        MockEmbyProtocol.handler.withLock { $0 = { request in
            switch request.url {
            case publicInfo:
                return .json(200, ["Id": "server", "LocalAddress": localURL.absoluteString])
            case localProbe:
                return .json(200, ["Id": localServerId.withLock { $0 }])
            default:
                return .json(404, [:])
            }
        } }
        defer {
            MockEmbyProtocol.handler.withLock { $0 = nil }
            UserDefaults.standard.removeObject(forKey: "LocalServerAddress.\(account.account.id)")
        }

        let mismatched = await mockClient().reachableLocalAddress(for: account)
        XCTAssertNil(mismatched)
        localServerId.withLock { $0 = "server" }
        let matched = await mockClient().reachableLocalAddress(for: account)
        XCTAssertEqual(matched, localURL)
    }

    func testPlaylistRestoredAfterSecondDeleteBatchFails() async throws {
        let original = (0..<95).map { "song-\($0)" }
        let playlist = PlaylistFixture(songs: original)
        MockEmbyProtocol.handler.withLock { $0 = { playlist.reply(to: $0) } }
        defer { MockEmbyProtocol.handler.withLock { $0 = nil } }

        let client = mockClient()
        let replacement = [try song("new")]
        do {
            try await client.replacePlaylistSongs(playlistId: "playlist", songs: replacement, session: session())
            XCTFail("The second delete request should fail")
        } catch ServerError.playlistReplacementFailed(_, let restored) {
            XCTAssertTrue(restored)
        }
        XCTAssertEqual(playlist.songIDs, original)
    }

    func testQueueMigrationKeepsLegacyAfterFailedWrite() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacy = directory.appendingPathComponent("playback-queue-snapshot.json")
        let current = directory.appendingPathComponent("playback-queue.json")
        let item = try song("saved")
        let checkpoint = PlaybackQueueSnapshotStore.State(
            queueRevision: UUID(), currentSongID: item.id, currentQueueIndex: 0,
            currentPosition: 30, isShuffleEnabled: false, repeatMode: .all
        )
        let previous = PlaybackQueueSnapshot(
            version: 1, savedAt: .now, queue: [item], queueBeforeShuffle: nil,
            currentSongID: item.id, currentQueueIndex: nil, queueRevision: nil,
            currentPosition: 30, isShuffleEnabled: false, repeatMode: .all
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(previous).write(to: legacy)
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: false)

        let store = PlaybackQueueSnapshotStore(directory: directory)
        XCTAssertFalse(store.saveQueue(queue: [item], queueBeforeShuffle: nil, checkpoint: checkpoint))
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.path))
        XCTAssertEqual(store.load()?.version, 1)
        try FileManager.default.removeItem(at: current)
        XCTAssertTrue(store.saveQueue(queue: [item], queueBeforeShuffle: nil, checkpoint: checkpoint))
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
        XCTAssertEqual(store.load()?.currentPosition, 30)

        let stale = PlaybackQueueSnapshotStore.State(
            queueRevision: UUID(), currentSongID: item.id, currentQueueIndex: 0,
            currentPosition: 800, isShuffleEnabled: true, repeatMode: .one
        )
        store.saveState(stale)
        XCTAssertEqual(store.load()?.currentPosition, 30)
        XCTAssertEqual(store.load()?.repeatMode, .all)
    }

    /// A whole-library queue used to be saved as every song over again: several MB, rewritten
    /// on every tap and read in full before a play command could work at launch.
    func testQueueSnapshotListsLibrarySongsByIDAndLooksThemUpWhenRead() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try song("first")
        let second = try song("second")
        let episode = try song("episode")
        // Not in the library, e.g. a NetEase song.
        let outside = try song("outside")
        let library = LibrarySnapshotStore(directory: directory)
        library.save(LibrarySnapshot(
            savedAt: .now, songs: [first, second], playlists: [], audiobookEpisodes: [episode], mostPlayedSongs: []
        ))
        let store = PlaybackQueueSnapshotStore(directory: directory)
        let checkpoint = PlaybackQueueSnapshotStore.State(
            queueRevision: UUID(), currentSongID: "first", currentQueueIndex: 2,
            currentPosition: 42, isShuffleEnabled: true, repeatMode: .all, currentSong: first
        )
        let inLibrary: QueueLibraryFilter = { ["first", "second", "episode"].contains($0) }
        XCTAssertTrue(store.saveQueue(
            queue: [second, outside, first, episode],
            queueBeforeShuffle: [first, second, outside, episode],
            checkpoint: checkpoint,
            isLibraryItem: inLibrary
        ))

        // Only the song the library doesn't hold is saved whole.
        let queueURL = directory.appendingPathComponent("playback-queue.json")
        let file = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: queueURL)) as? [String: Any])
        XCTAssertEqual(file["version"] as? Int, PlaybackQueueSnapshotStore.currentVersion)
        XCTAssertEqual(file["songIds"] as? [String], ["second", "outside", "first", "episode"])
        XCTAssertEqual((file["items"] as? [[String: Any]])?.compactMap { $0["Id"] as? String }, ["outside"])
        XCTAssertNil(file["queue"])

        let loaded = try XCTUnwrap(store.load())
        XCTAssertEqual(loaded.queue.map(\.id), ["second", "outside", "first", "episode"])
        XCTAssertEqual(loaded.queueBeforeShuffle?.map(\.id), ["first", "second", "outside", "episode"])
        XCTAssertEqual(loaded.currentSongID, "first")
        XCTAssertEqual(loaded.currentQueueIndex, 2)
        XCTAssertEqual(loaded.currentPosition, 42)
        XCTAssertEqual(loaded.repeatMode, .all)
        XCTAssertEqual(loaded.version, PlaybackQueueSnapshotStore.currentVersion)

        // The state file, read first at launch, carries the current song whole.
        store.saveState(checkpoint)
        XCTAssertEqual(store.loadState()?.currentSong?.id, "first")

        // Songs the library no longer has are left out, and the current song's place moves with
        // them; the current song itself is kept from the state.
        library.save(LibrarySnapshot(
            savedAt: .now, songs: [], playlists: [], audiobookEpisodes: [episode], mostPlayedSongs: []
        ))
        let pruned = try XCTUnwrap(store.load())
        XCTAssertEqual(pruned.queue.map(\.id), ["outside", "first", "episode"])
        XCTAssertEqual(pruned.currentQueueIndex, 1)
        XCTAssertEqual(pruned.queueBeforeShuffle?.map(\.id), ["first", "outside", "episode"])
    }

    /// Queue files of versions 2 and 3 kept every song whole. They still load, report their older
    /// version (so the player saves the queue again), and the next save lists songs by ID.
    func testQueueSavedWithEverySongWholeStillLoadsAndIsSavedAgainByID() throws {
        struct Version3QueueFile: Encodable {
            let version: Int
            let queue: [AudioItem]
            let queueBeforeShuffle: [AudioItem]?
            let checkpoint: PlaybackQueueSnapshotStore.State
        }
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try song("first")
        let second = try song("second")
        LibrarySnapshotStore(directory: directory).save(LibrarySnapshot(
            savedAt: .now, songs: [first, second], playlists: [], audiobookEpisodes: [], mostPlayedSongs: []
        ))
        let checkpoint = PlaybackQueueSnapshotStore.State(
            queueRevision: UUID(), currentSongID: "second", currentQueueIndex: 1,
            currentPosition: 12, isShuffleEnabled: false, repeatMode: .none
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let queueURL = directory.appendingPathComponent("playback-queue.json")
        try encoder.encode(Version3QueueFile(
            version: 3, queue: [first, second], queueBeforeShuffle: nil, checkpoint: checkpoint
        )).write(to: queueURL)

        let store = PlaybackQueueSnapshotStore(directory: directory)
        let loaded = try XCTUnwrap(store.load())
        XCTAssertEqual(loaded.version, 3)
        XCTAssertLessThan(loaded.version, PlaybackQueueSnapshotStore.currentVersion)
        XCTAssertEqual(loaded.queue.map(\.id), ["first", "second"])
        XCTAssertEqual(loaded.currentQueueIndex, 1)
        XCTAssertEqual(loaded.currentPosition, 12)

        XCTAssertTrue(store.saveQueue(
            queue: loaded.queue, queueBeforeShuffle: nil, checkpoint: checkpoint, isLibraryItem: { _ in true }
        ))
        let file = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: queueURL)) as? [String: Any])
        XCTAssertEqual(file["version"] as? Int, PlaybackQueueSnapshotStore.currentVersion)
        XCTAssertNil(file["queue"])
        XCTAssertEqual((file["items"] as? [Any])?.count, 0)
        let migrated = try XCTUnwrap(store.load())
        XCTAssertEqual(migrated.queue.map(\.id), ["first", "second"])
        XCTAssertEqual(migrated.currentQueueIndex, 1)
    }

    /// A 401 was the generic 「状态码 401」: nothing noticed an expired or revoked token.
    func testUnauthorizedResponsesAreToldApartFromOtherFailures() async throws {
        let account = session()
        let reply = OSAllocatedUnfairLock<MockReply>(initialState: .json(401, [:]))
        MockEmbyProtocol.handler.withLock { $0 = { request in
            if request.url?.path.hasSuffix("/AuthenticateByName") == true { return .json(401, [:]) }
            return reply.withLock { $0 }
        } }
        defer { MockEmbyProtocol.handler.withLock { $0 = nil } }
        let client = mockClient()

        do {
            _ = try await client.fetchItems(itemIds: ["a"], session: account)
            XCTFail("A 401 should fail the request")
        } catch ServerError.unauthorized {
        } catch {
            XCTFail("Expected unauthorized, got \(error)")
        }
        let rejectedToken = await client.isSessionAuthorized(account)
        XCTAssertEqual(rejectedToken, false)

        // At sign-in, a 401 turns down the name and password.
        do {
            _ = try await client.authenticate(server: account.serverURL.absoluteString, username: "u", password: "p")
            XCTFail("A 401 should fail sign-in")
        } catch ServerError.invalidCredentials {
        } catch {
            XCTFail("Expected invalid credentials, got \(error)")
        }

        // 403 stays a plain server error (no permission), but for the user's own record it
        // means the token is turned down.
        reply.withLock { $0 = .json(403, [:]) }
        do {
            _ = try await client.fetchItems(itemIds: ["a"], session: account)
            XCTFail("A 403 should fail the request")
        } catch ServerError.server(let statusCode) {
            XCTAssertEqual(statusCode, 403)
        } catch {
            XCTFail("Expected a server error, got \(error)")
        }
        let forbidden = await client.isSessionAuthorized(account)
        XCTAssertEqual(forbidden, false)

        reply.withLock { $0 = .json(200, ["Id": account.userId]) }
        let accepted = await client.isSessionAuthorized(account)
        XCTAssertEqual(accepted, true)
        // Unreachable, or another failure, says nothing about the token.
        reply.withLock { $0 = .json(500, [:]) }
        let serverError = await client.isSessionAuthorized(account)
        XCTAssertNil(serverError)
        reply.withLock { $0 = .failure(URLError(.notConnectedToInternet)) }
        let offline = await client.isSessionAuthorized(account)
        XCTAssertNil(offline)
    }

    /// An expired token used to fail every request forever with nothing asking to sign in again.
    @MainActor
    func testExpiredTokenKeepsTheCachedLibraryAndAsksToSignInAgain() async throws {
        let environment = try StoreTestEnvironment()
        defer { environment.tearDown() }
        let account = session()
        let item = try song("saved")
        LibrarySnapshotStore(directory: account.account.directory(in: environment.directory)).save(LibrarySnapshot(
            savedAt: Date(timeIntervalSince1970: 100), songs: [item], playlists: [],
            audiobookEpisodes: [], mostPlayedSongs: []
        ))
        MockEmbyProtocol.handler.withLock { $0 = { request in
            if request.url?.path.hasSuffix("/AuthenticateByName") == true { return loginReply(account.userId) }
            return .json(401, [:])
        } }
        let store = environment.makeStore()
        await store.signIn(server: account.serverURL.absoluteString, username: account.username, password: "test")
        await store.refreshLibrary()

        XCTAssertTrue(store.isSessionExpired)
        XCTAssertTrue(store.isSessionExpiredPromptPresented)
        XCTAssertEqual(store.songs.map(\.id), ["saved"])
        XCTAssertEqual(store.errorMessage, ServerError.unauthorized.errorDescription)

        // Put off, it isn't asked again for the next background failure, but is for a failed play.
        let expired = try XCTUnwrap(store.session)
        store.isSessionExpiredPromptPresented = false
        store.reportSessionExpired(expired)
        XCTAssertFalse(store.isSessionExpiredPromptPresented)
        store.reportSessionExpired(expired, prompts: true)
        XCTAssertTrue(store.isSessionExpiredPromptPresented)

        // 重新登录 opens sign-in over the app; signing in again keeps the account's library.
        store.beginReauthentication()
        XCTAssertTrue(store.isReauthenticating)
        XCTAssertFalse(store.isSessionExpiredPromptPresented)
        MockEmbyProtocol.handler.withLock { $0 = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/AuthenticateByName") { return loginReply(account.userId) }
            if path.hasSuffix("/Views") { return musicViewsReply() }
            return .json(200, ["Items": [audioItem("saved")], "TotalRecordCount": 1])
        } }
        await store.signIn(server: account.serverURL.absoluteString, username: account.username, password: "test")
        XCTAssertFalse(store.isSessionExpired)
        XCTAssertFalse(store.isReauthenticating)
        XCTAssertEqual(store.songs.map(\.id), ["saved"])
    }

    @MainActor
    func testOldAccountSnapshotIsAvailableWhenEmbyIsOffline() async throws {
        let environment = try StoreTestEnvironment()
        defer { environment.tearDown() }
        let previous = session()
        let item = try song("saved")
        let snapshot = LibrarySnapshotStore(directory: previous.account.directory(in: environment.directory))
        snapshot.save(LibrarySnapshot(
            savedAt: Date(timeIntervalSince1970: 100), songs: [item], playlists: [],
            audiobookEpisodes: [], mostPlayedSongs: []
        ))
        MockEmbyProtocol.handler.withLock { $0 = { request in
            if request.url?.path.hasSuffix("/AuthenticateByName") == true { return loginReply(previous.userId) }
            return .failure(URLError(.notConnectedToInternet))
        } }
        let store = environment.makeStore()

        await store.signIn(server: previous.serverURL.absoluteString, username: previous.username, password: "test")
        XCTAssertEqual(store.songs.map(\.id), ["saved"])
        await store.refreshLibrary()
        XCTAssertEqual(store.songs.map(\.id), ["saved"])
    }

    @MainActor
    func testLateSearchDoesNotPublishAfterAccountChange() async throws {
        let environment = try StoreTestEnvironment()
        defer { environment.tearDown() }
        let previous = session()
        let next = session()
        let desktopSearchStarted = OSAllocatedUnfairLock(initialState: false)
        MockEmbyProtocol.handler.withLock { $0 = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/AuthenticateByName") {
                return loginReply(request.url?.host == previous.serverURL.host ? previous.userId : next.userId)
            }
            if path.hasSuffix("/Views") {
                return .json(200, ["Items": [["Id": "music", "Name": "Music", "CollectionType": "music"]]])
            }
            if request.url?.query?.contains("SearchTerm=late") == true {
                desktopSearchStarted.withLock { $0 = true }
                return .json(200, ["Items": [["Id": "old-only", "Name": "Late", "Type": "Audio"]]], delay: 0.4)
            }
            return .json(200, ["Items": [], "TotalRecordCount": 0])
        } }
        let store = environment.makeStore()
        await store.signIn(server: previous.serverURL.absoluteString, username: "old", password: "test")
        let oldRequest = Task { await store.search("late") }
        let deadline = ContinuousClock.now + slowestWait
        while ContinuousClock.now < deadline {
            if desktopSearchStarted.withLock({ $0 }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(desktopSearchStarted.withLock { $0 })

        await store.signIn(server: next.serverURL.absoluteString, username: "new", password: "test")
        await oldRequest.value
        XCTAssertEqual(store.session?.account, next.account)
        XCTAssertTrue(store.searchResults.isEmpty)
        XCTAssertFalse(store.isSearching)
    }

    /// URLSession reports a cancelled request as `URLError(.cancelled)`, which used to surface
    /// as a library error and could leave 搜索中 spinning.
    @MainActor
    func testCancelledSearchStopsSpinnerWithoutReportingAnError() async throws {
        let environment = try StoreTestEnvironment()
        defer { environment.tearDown() }
        let account = session()
        let searchStarted = OSAllocatedUnfairLock(initialState: false)
        MockEmbyProtocol.handler.withLock { $0 = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/AuthenticateByName") { return loginReply(account.userId) }
            if path.hasSuffix("/Views") { return musicViewsReply() }
            if request.url?.query?.contains("SearchTerm=slow") == true {
                searchStarted.withLock { $0 = true }
                return .json(200, ["Items": [], "TotalRecordCount": 0], delay: 5)
            }
            return .json(200, ["Items": [], "TotalRecordCount": 0])
        } }
        let store = environment.makeStore()
        await store.signIn(server: account.serverURL.absoluteString, username: account.username, password: "test")

        let search = Task { await store.search("slow") }
        let deadline = ContinuousClock.now + slowestWait
        while ContinuousClock.now < deadline {
            if searchStarted.withLock({ $0 }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(searchStarted.withLock { $0 })
        XCTAssertTrue(store.isSearching)

        search.cancel()
        await search.value
        XCTAssertFalse(store.isSearching)
        XCTAssertNil(store.errorMessage)
        XCTAssertNil(store.searchErrorMessage)
    }

    /// Clearing the search field (or leaving only spaces) runs a blank search, which must drop
    /// the previous term's songs rather than leave them under the empty field.
    @MainActor
    func testBlankSearchClearsResults() async throws {
        let environment = try StoreTestEnvironment()
        defer { environment.tearDown() }
        let account = session()
        MockEmbyProtocol.handler.withLock { $0 = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/AuthenticateByName") { return loginReply(account.userId) }
            if path.hasSuffix("/Views") { return musicViewsReply() }
            if request.url?.query?.contains("SearchTerm=hit") == true {
                return .json(200, ["Items": [audioItem("hit")], "TotalRecordCount": 1])
            }
            return .json(200, ["Items": [], "TotalRecordCount": 0])
        } }
        let store = environment.makeStore()
        await store.signIn(server: account.serverURL.absoluteString, username: account.username, password: "test")

        await store.search("hit")
        XCTAssertEqual(store.searchResults.map(\.id), ["hit"])

        await store.search(" \n ")
        XCTAssertTrue(store.searchResults.isEmpty)
        XCTAssertFalse(store.isSearching)
        XCTAssertNil(store.searchErrorMessage)
    }

    /// 最近搜索 lists each term once, newest first, keeps ten at most, and is saved for the
    /// account, so the next launch shows the same list.
    @MainActor
    func testRecentSearchesAreDeduplicatedCappedAndSaved() async throws {
        let account = session()
        MockEmbyProtocol.handler.withLock { $0 = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/AuthenticateByName") { return loginReply(account.userId) }
            if path.hasSuffix("/Views") { return musicViewsReply() }
            return .json(200, ["Items": [], "TotalRecordCount": 0])
        } }
        let environment = try StoreTestEnvironment()
        defer { environment.tearDown() }
        func launch() async -> AppStore {
            let store = environment.makeStore()
            await store.signIn(server: account.serverURL.absoluteString, username: account.username, password: "test")
            return store
        }

        let store = await launch()
        XCTAssertEqual(store.recentSearches, [])
        for index in 1...12 {
            store.addRecentSearch("song \(index)")
        }
        store.addRecentSearch("  SONG 5 ")
        store.addRecentSearch(" \n ")
        XCTAssertEqual(store.recentSearches, [
            "SONG 5", "song 12", "song 11", "song 10", "song 9", "song 8", "song 7", "song 6", "song 4", "song 3"
        ])

        store.removeRecentSearch("song 12")
        XCTAssertEqual(Array(store.recentSearches.prefix(2)), ["SONG 5", "song 11"])
        let relaunched = await launch()
        XCTAssertEqual(relaunched.recentSearches, store.recentSearches)

        store.clearRecentSearches()
        XCTAssertEqual(store.recentSearches, [])
        let afterClearing = await launch()
        XCTAssertEqual(afterClearing.recentSearches, [])
    }

    /// URLComponents leaves "+" as is and Emby reads it as a space.
    func testPlusSignsInQueryValuesAreEscaped() async throws {
        let account = session()
        let requested = OSAllocatedUnfairLock<[URL]>(initialState: [])
        MockEmbyProtocol.handler.withLock { $0 = { request in
            if let url = request.url { requested.withLock { $0.append(url) } }
            let path = request.url?.path ?? ""
            if path.hasSuffix("/Views") { return musicViewsReply() }
            if path.hasSuffix("/Playlists") { return .json(200, ["Id": "created"]) }
            return .json(200, ["Items": [], "TotalRecordCount": 0])
        } }
        defer { MockEmbyProtocol.handler.withLock { $0 = nil } }

        let client = mockClient()
        _ = try await client.searchSongs(session: account, searchTerm: "C++", limit: 10)
        _ = try await client.createPlaylist(name: "Rock+Pop", songs: [], session: account)

        let queries = requested.withLock { $0 }.compactMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        let search = try XCTUnwrap(queries.first { components in
            components.queryItems?.contains { $0.name == "SearchTerm" } == true
        })
        XCTAssertEqual(search.queryItems?.first { $0.name == "SearchTerm" }?.value, "C++")
        XCTAssertTrue(search.percentEncodedQuery?.contains("SearchTerm=C%2B%2B") == true)
        let creation = try XCTUnwrap(queries.first { $0.path.hasSuffix("/Playlists") })
        XCTAssertEqual(creation.queryItems?.first { $0.name == "Name" }?.value, "Rock+Pop")
        XCTAssertTrue(creation.percentEncodedQuery?.contains("Name=Rock%2BPop") == true)
    }

    func testLibrarySnapshotRoundTripKeepsMostPlayedAndPlaylistSongs() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try song("first")
        let second = try song("second")
        // Not in the library, e.g. a cover song or a most-played song from another view.
        let outside = try song("outside")
        let savedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let store = LibrarySnapshotStore(directory: directory)
        store.save(LibrarySnapshot(
            savedAt: savedAt,
            songs: [first, second],
            playlists: [MusicPlaylist(id: "mix", name: "Mix", description: "3 首歌曲", songs: [second, outside, second], songCount: 3)],
            audiobookEpisodes: [],
            mostPlayedSongs: [outside, first]
        ))

        let loaded = try XCTUnwrap(store.load())
        XCTAssertEqual(loaded.savedAt, savedAt)
        XCTAssertEqual(loaded.songs.map(\.id), ["first", "second"])
        XCTAssertEqual(loaded.playlists.map(\.id), ["mix"])
        XCTAssertEqual(loaded.playlists.first?.songs.map(\.id), ["second", "outside", "second"])
        XCTAssertEqual(loaded.playlists.first?.songCount, 3)
        XCTAssertEqual(loaded.mostPlayedSongs?.map(\.id), ["outside", "first"])
    }

    /// Snapshots written before 最常播放 was saved (version 2) must still restore the library.
    func testVersion2LibrarySnapshotStillLoads() throws {
        struct Version2Snapshot: Encodable {
            let version: Int
            let savedAt: Date
            let songs: [AudioItem]
            let playlists: [MusicPlaylist]
            let audiobookEpisodes: [AudioItem]
        }
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let item = try song("kept")
        let savedAt = Date(timeIntervalSince1970: 1_600_000_000)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(Version2Snapshot(
            version: 2,
            savedAt: savedAt,
            songs: [item],
            playlists: [MusicPlaylist(id: "list", name: "List", description: "1 首歌曲", songs: [item], songCount: 1)],
            audiobookEpisodes: []
        )).write(to: directory.appendingPathComponent(LibrarySnapshotStore.fileName))

        let loaded = try XCTUnwrap(LibrarySnapshotStore(directory: directory).load())
        XCTAssertEqual(loaded.savedAt, savedAt)
        XCTAssertEqual(loaded.songs.map(\.id), ["kept"])
        XCTAssertEqual(loaded.playlists.map(\.id), ["list"])
        XCTAssertEqual(loaded.playlists.first?.songs.map(\.id), ["kept"])
        XCTAssertNil(loaded.mostPlayedSongs)
    }

    /// Opening a playlist used to count as a playlist edit, so a library refresh running at the
    /// same time threw away the server's playlist list (and still marked the cache fresh).
    @MainActor
    func testOpeningPlaylistDuringRefreshKeepsServerPlaylists() async throws {
        let environment = try StoreTestEnvironment()
        defer { environment.tearDown() }
        let account = session()
        let cover = try song("s1")
        LibrarySnapshotStore(directory: account.account.directory(in: environment.directory)).save(LibrarySnapshot(
            savedAt: Date(timeIntervalSince1970: 100),
            songs: [],
            playlists: [MusicPlaylist(id: "p1", name: "A", description: "2 首歌曲", songs: [cover], songCount: 2)],
            audiobookEpisodes: [],
            mostPlayedSongs: []
        ))
        let summariesRequested = OSAllocatedUnfairLock(initialState: false)
        MockEmbyProtocol.handler.withLock { $0 = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/AuthenticateByName") { return loginReply(account.userId) }
            if path.hasSuffix("/Views") { return musicViewsReply() }
            if request.url?.query?.contains("IncludeItemTypes=Playlist") == true {
                summariesRequested.withLock { $0 = true }
                // Held back so the playlist is opened while the refresh waits for this list.
                return .json(200, [
                    "Items": [["Id": "p1", "Name": "A", "ChildCount": 2], ["Id": "p2", "Name": "B", "ChildCount": 1]],
                    "TotalRecordCount": 2
                ], delay: 0.5)
            }
            if path.hasSuffix("/Playlists/p1/Items") {
                return .json(200, ["Items": [audioItem("s1"), audioItem("s2")], "TotalRecordCount": 2])
            }
            if path.hasSuffix("/Playlists/p2/Items") {
                return .json(200, ["Items": [audioItem("s3")], "TotalRecordCount": 1])
            }
            return .json(200, ["Items": [], "TotalRecordCount": 0])
        } }
        let store = environment.makeStore()

        // The cached library restores p1; sign-in then starts a full refresh.
        await store.signIn(server: account.serverURL.absoluteString, username: account.username, password: "test")
        XCTAssertEqual(store.playlists.map(\.id), ["p1"])
        let deadline = ContinuousClock.now + slowestWait
        while ContinuousClock.now < deadline {
            if summariesRequested.withLock({ $0 }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(summariesRequested.withLock { $0 })

        let opened = try await store.loadPlaylistSongsIfNeeded(playlistId: "p1")
        XCTAssertEqual(opened.map(\.id), ["s1", "s2"])
        await store.refreshLibrary()

        XCTAssertEqual(store.playlists.map(\.id), ["p1", "p2"])
        XCTAssertEqual(store.playlists.first?.songs.map(\.id), ["s1", "s2"])
        XCTAssertEqual(store.playlists.last?.songs.map(\.id), ["s3"])
    }

    /// An ebook-only "books" library was listed item by item and then walked folder by folder,
    /// about a thousand requests, on every refresh and before sign-in finished.
    func testTypedBooksLibraryWithoutAudioIsNotCrawled() async throws {
        let account = session()
        let requested = OSAllocatedUnfairLock<[URL]>(initialState: [])
        MockEmbyProtocol.handler.withLock { $0 = { request in
            guard let url = request.url else { return .failure(URLError(.badURL)) }
            if url.path.hasSuffix("/Views") {
                return .json(200, ["Items": [["Id": "books", "Name": "Books", "CollectionType": "books"]]])
            }
            requested.withLock { $0.append(url) }
            if queryValue("Recursive", in: url) == nil {
                return .json(200, ["Items": [folderItem("ebooks")], "TotalRecordCount": 1])
            }
            return .json(200, ["Items": [], "TotalRecordCount": 0])
        } }
        defer { MockEmbyProtocol.handler.withLock { $0 = nil } }

        let client = mockClient()
        let content = try await client.fetchInitialHomeContent(session: account)
        XCTAssertEqual(content.audiobookEpisodes?.map(\.id), [])
        let episodes = try await client.fetchAudiobookEpisodes(session: account)
        XCTAssertTrue(episodes.isEmpty)

        let libraryRequests = requested.withLock { $0 }.filter { queryValue("ParentId", in: $0) == "books" }
        XCTAssertFalse(libraryRequests.isEmpty)
        XCTAssertEqual(crawledFolders(in: requested.withLock { $0 }), [])
    }

    /// A "Music Videos" library counted as music by its name: every refresh downloaded all of it,
    /// and its folders were listed among the music folders.
    func testMusicVideosLibraryIsNotTreatedAsMusic() async throws {
        let musicVideos = EmbyLibraryView(id: "videos", name: "Music Videos", collectionType: "musicvideos")
        XCTAssertFalse(musicVideos.isMusicLibrary)
        XCTAssertFalse(musicVideos.isAudiobookLibrary)
        XCTAssertFalse(EmbyLibraryView(id: "b", name: "Music Books", collectionType: "books").isMusicLibrary)
        XCTAssertTrue(EmbyLibraryView(id: "m", name: "有声书", collectionType: "music").isAudiobookLibrary)
        // The name still decides when the type doesn't say what the library holds.
        XCTAssertTrue(EmbyLibraryView(id: "n", name: "我的音乐", collectionType: nil).isMusicLibrary)
        XCTAssertTrue(EmbyLibraryView(id: "x", name: "Music", collectionType: "mixed").isMusicLibrary)

        let account = session()
        let requested = OSAllocatedUnfairLock<[URL]>(initialState: [])
        MockEmbyProtocol.handler.withLock { $0 = { request in
            guard let url = request.url else { return .failure(URLError(.badURL)) }
            if url.path.hasSuffix("/Views") {
                return .json(200, ["Items": [
                    ["Id": "videos", "Name": "Music Videos", "CollectionType": "musicvideos"],
                    ["Id": "music", "Name": "Music", "CollectionType": "music"]
                ]])
            }
            requested.withLock { $0.append(url) }
            let recursive = queryValue("Recursive", in: url) != nil
            switch queryValue("ParentId", in: url) ?? "" {
            case "music":
                return .json(200, ["Items": [recursive ? audioItem("song") : folderItem("albums")], "TotalRecordCount": 1])
            case "videos":
                return .json(200, ["Items": [folderItem("clips")], "TotalRecordCount": 1])
            default:
                return .json(200, ["Items": [], "TotalRecordCount": 0])
            }
        } }
        defer { MockEmbyProtocol.handler.withLock { $0 = nil } }

        let client = mockClient()
        let folders = try await client.fetchMusicFolders(session: account)
        XCTAssertEqual(folders.map(\.id), ["albums"])
        let songs = try await client.fetchSongs(session: account)
        XCTAssertEqual(songs.map(\.id), ["song"])
        XCTAssertFalse(requested.withLock { $0 }.contains { queryValue("ParentId", in: $0) == "videos" })
    }

    /// A library without a meaningful type may hold audio only the folder walk finds, so it's still
    /// crawled; but one found empty isn't crawled again on a refresh, and sign-in never waits for it.
    func testUntypedLibraryIsNotCrawledAgainOnceFoundEmpty() async throws {
        let account = session()
        let requested = OSAllocatedUnfairLock<[URL]>(initialState: [])
        MockEmbyProtocol.handler.withLock { $0 = { request in
            guard let url = request.url else { return .failure(URLError(.badURL)) }
            if url.path.hasSuffix("/Views") {
                return .json(200, ["Items": [
                    ["Id": "untagged", "Name": "Music"],
                    ["Id": "empty", "Name": "Music Archive", "CollectionType": "mixed"],
                    ["Id": "books", "Name": "有声书"]
                ]])
            }
            requested.withLock { $0.append(url) }
            // Only listing folders one by one finds the audio.
            guard queryValue("Recursive", in: url) == nil else {
                return .json(200, ["Items": [], "TotalRecordCount": 0])
            }
            switch queryValue("ParentId", in: url) ?? "" {
            case "untagged": return .json(200, ["Items": [folderItem("album")], "TotalRecordCount": 1])
            case "album": return .json(200, ["Items": [audioItem("track")], "TotalRecordCount": 1])
            case "empty": return .json(200, ["Items": [folderItem("documents")], "TotalRecordCount": 1])
            default: return .json(200, ["Items": [], "TotalRecordCount": 0])
            }
        } }
        defer { MockEmbyProtocol.handler.withLock { $0 = nil } }

        let client = mockClient()
        let firstScreen = try await client.fetchInitialHomeContent(session: account)
        XCTAssertNil(firstScreen.audiobookEpisodes, "Left to the full refresh, which crawls")
        XCTAssertEqual(crawledFolders(in: requested.withLock { $0 }), [])

        let songs = try await client.fetchSongs(session: account)
        XCTAssertEqual(songs.map(\.id), ["track"])
        let episodes = try await client.fetchAudiobookEpisodes(session: account)
        XCTAssertTrue(episodes.isEmpty)
        XCTAssertEqual(
            crawledFolders(in: requested.withLock { $0 }),
            ["untagged", "album", "empty", "documents", "books"]
        )

        requested.withLock { $0.removeAll() }
        await client.invalidateCachedLibraryViews()
        let refreshedSongs = try await client.fetchSongs(session: account)
        XCTAssertEqual(refreshedSongs.map(\.id), ["track"])
        _ = try await client.fetchAudiobookEpisodes(session: account)
        let nextScreen = try await client.fetchInitialHomeContent(session: account)
        XCTAssertEqual(nextScreen.audiobookEpisodes?.map(\.id), [])
        XCTAssertEqual(crawledFolders(in: requested.withLock { $0 }), ["untagged", "album"])
    }

    private func song(_ id: String) throws -> AudioItem {
        let json = try JSONSerialization.data(withJSONObject: ["Id": id, "Name": id, "Type": "Audio"])
        return try JSONDecoder().decode(AudioItem.self, from: json)
    }

    private func session() -> ServerSession {
        let id = UUID().uuidString.lowercased()
        return ServerSession(
            serverURL: URL(string: "https://\(id).example.test/")!,
            userId: id, username: id, accessToken: "test-token"
        )
    }

    /// The saved queue as it's read back at launch, with the state it was saved with.
    private func queueSnapshot(
        of queue: [AudioItem],
        beforeShuffle: [AudioItem]? = nil,
        state: PlaybackQueueSnapshotStore.State
    ) -> PlaybackQueueSnapshot {
        PlaybackQueueSnapshot(
            version: PlaybackQueueSnapshotStore.currentVersion, savedAt: .now, queue: queue,
            queueBeforeShuffle: beforeShuffle, currentSongID: state.currentSongID,
            currentQueueIndex: state.currentQueueIndex, queueRevision: state.queueRevision,
            currentPosition: state.currentPosition, isShuffleEnabled: state.isShuffleEnabled,
            repeatMode: state.repeatMode
        )
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// The store's own state: playlists order, 每日推荐, favourites, deleting songs, accounts, the
/// play history and audiobook progress. Each test has UserDefaults and a data folder of its own.
final class StoreStateTests: XCTestCase {
    @MainActor
    func testPlaylistOrderMovesPersistsPerAccountAndClearsOnSignOut() async throws {
        let account = testSession()
        let server = MockLibraryServer(songs: ["s1"], playlists: [
            .init(id: "p1", name: "A", songs: []),
            .init(id: "p2", name: "B", songs: []),
            .init(id: "p3", name: "C", songs: []),
            .init(id: "p4", name: "D", songs: [])
        ])
        let environment = try StoreTestEnvironment(server: server)
        defer { environment.tearDown() }

        let store = await environment.signIn(account)
        XCTAssertEqual(store.orderedPlaylists.map(\.id), ["p1", "p2", "p3", "p4"])

        // Two rows at once, as a list's move hands them over.
        store.movePlaylists(fromOffsets: IndexSet([0, 2]), toOffset: 4)
        XCTAssertEqual(store.orderedPlaylists.map(\.id), ["p2", "p4", "p1", "p3"])
        // To the end.
        store.movePlaylists(fromOffsets: IndexSet(integer: 0), toOffset: 4)
        XCTAssertEqual(store.orderedPlaylists.map(\.id), ["p4", "p1", "p3", "p2"])

        // A playlist created since comes after the arranged ones, even when its name sorts first.
        server.update { $0.playlists.append(.init(id: "p5", name: "0 New", songs: [])) }
        await store.refreshLibrary()
        XCTAssertEqual(store.orderedPlaylists.map(\.id), ["p4", "p1", "p3", "p2", "p5"])

        // Kept for the account: the next launch shows the same order.
        let relaunched = await environment.signIn(account)
        XCTAssertEqual(relaunched.orderedPlaylists.map(\.id), ["p4", "p1", "p3", "p2", "p5"])

        // A deleted playlist leaves the order.
        try await store.deletePlaylist(playlistId: "p1")
        XCTAssertEqual(store.playlistOrder, ["p4", "p3", "p2"])

        let key = "PlaylistOrder.\(account.account.id)"
        XCTAssertNotNil(environment.defaults.object(forKey: key))
        store.signOut()
        XCTAssertNil(environment.defaults.object(forKey: key))
        XCTAssertTrue(store.playlistOrder.isEmpty)
    }

    @MainActor
    func testRefreshKeepsTheCoversOfUnopenedPlaylists() async throws {
        let account = testSession()
        let songs = (1...6).map { "s\($0)" }
        let server = MockLibraryServer(songs: songs, playlists: [.init(id: "p1", name: "Mix", songs: songs)])
        let environment = try StoreTestEnvironment(server: server)
        defer { environment.tearDown() }

        let store = await environment.signIn(account)
        let covers = ["s1", "s2", "s3", "s4"]
        XCTAssertEqual(store.playlists.first?.songs.map(\.id), covers)
        XCTAssertEqual(store.playlists.first?.hasCompleteSongList, false)

        server.update { $0.playlistItemRequests = 0 }
        await store.refreshLibrary()
        XCTAssertEqual(store.playlists.first?.songs.map(\.id), covers)
        XCTAssertEqual(store.playlists.first?.hasCompleteSongList, false, "Opening it still loads every song")
        XCTAssertEqual(server.playlistItemRequests, 0)

        // A playlist changed on the server gets its covers again.
        server.update { $0.playlists[0].songs = ["s6", "s5", "s4", "s3", "s2"] }
        await store.refreshLibrary()
        XCTAssertEqual(store.playlists.first?.songs.map(\.id), ["s6", "s5", "s4", "s3"])
        XCTAssertEqual(store.playlists.first?.songCount, 5)
    }

    @MainActor
    func testASongJoinsAPlaylistAndLeavesTheRestOfItAlone() async throws {
        // One song listed twice, and more than the covers the store starts with.
        let listed = ["s1", "s2", "s1", "s3", "s4", "s5"]
        let server = MockLibraryServer(
            songs: (1...7).map { "s\($0)" },
            playlists: [.init(id: "p1", name: "Mix", songs: listed), .init(id: "p2", name: "Other", songs: ["s1"])]
        )
        let environment = try StoreTestEnvironment(server: server)
        defer { environment.tearDown() }
        let store = await environment.signIn(testSession())
        // Changed by another device since.
        server.update { $0.playlists[0].songs.append("s6") }

        let song = try testSong("s7")
        let isAdded = try await store.addToPlaylist(song, playlistId: "p1")
        XCTAssertTrue(isAdded)
        XCTAssertEqual(server.playlists[0].songs, listed + ["s6", "s7"])
        XCTAssertEqual(server.playlists[1].songs, ["s1"])
        let playlist = try XCTUnwrap(store.playlists.first { $0.id == "p1" })
        XCTAssertEqual(playlist.songs.map(\.id), listed + ["s6", "s7"])
        XCTAssertEqual(playlist.songCount, 8)
        XCTAssertEqual(playlist.name, "Mix")

        let isAddedAgain = try await store.addToPlaylist(song, playlistId: "p1")
        XCTAssertFalse(isAddedAgain)
        XCTAssertEqual(server.playlists[0].songs, listed + ["s6", "s7"])

        // A server that says yes and does nothing isn't believed.
        server.update { $0.ignoresPlaylistAdditions = true }
        do {
            _ = try await store.addToPlaylist(song, playlistId: "p2")
            XCTFail("Not added")
        } catch ServerError.rejected {}
        XCTAssertEqual(store.playlists.first { $0.id == "p2" }?.songCount, 1)
    }

    @MainActor
    func testOnlyTheLibrarysSongsCanJoinPlaylists() throws {
        XCTAssertTrue(try testSong("s1").canJoinPlaylists)
        XCTAssertFalse(try decodedItem(["Id": "e1", "Name": "第1章", "Type": "AudioBook"]).canJoinPlaylists)
        XCTAssertFalse(try decodedItem(["Id": "s2", "Name": "s2", "Type": "Audio", "PrivSongMissing": true]).canJoinPlaylists)
    }

    /// Not a check but a look: the sheet as it's drawn, into PRIVSONG_SCREENSHOTS when that is set.
    @MainActor
    func testTheAddToPlaylistSheetIsDrawn() async throws {
        let server = MockLibraryServer(songs: ["s1", "s2", "s3"], playlists: [
            .init(id: "p1", name: "通勤", songs: ["s1", "s2"]), .init(id: "p2", name: "安静", songs: ["s3"])
        ])
        let environment = try StoreTestEnvironment(server: server)
        defer { environment.tearDown() }
        let store = await environment.signIn(testSession())
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let song = try XCTUnwrap(store.songs.first)
        window.rootViewController = UIHostingController(rootView: AddToPlaylistSheet(song: song) {}.environment(store))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(2))
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let png = try XCTUnwrap(image.pngData())
        if let folder = ProcessInfo.processInfo.environment["PRIVSONG_SCREENSHOTS"] {
            let url = URL(fileURLWithPath: folder, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try png.write(to: url.appendingPathComponent("add-to-playlist.png"))
        }
    }

    @MainActor
    func testFailedRefreshIsTriedAgainOnReturningToTheApp() async throws {
        let server = MockLibraryServer(songs: ["s1", "s2"])
        server.update { $0.failsSongList = true }
        let environment = try StoreTestEnvironment(server: server)
        defer { environment.tearDown() }

        let store = await environment.signIn(testSession())
        XCTAssertTrue(store.songs.isEmpty)
        XCTAssertNotNil(store.errorMessage)

        server.update { $0.failsSongList = false }
        store.refreshIfStale()
        try await waitFor { store.songs.count == 2 }
    }

    @MainActor
    func testDailyRecommendationSeedIsStableForTheDayAndMovesOnWithRefreshes() throws {
        let suiteName = "PrivSongTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let day = 739_000

        XCTAssertEqual(AppStore.dailyRecommendationSeed(day: day, defaults: defaults), day)
        AppStore.recordDailyRecommendationRefresh(on: day, defaults: defaults)
        let refreshed = AppStore.dailyRecommendationSeed(day: day, defaults: defaults)
        XCTAssertNotEqual(refreshed, day)
        XCTAssertEqual(AppStore.dailyRecommendationSeed(day: day, defaults: defaults), refreshed)
        AppStore.recordDailyRecommendationRefresh(on: day, defaults: defaults)
        XCTAssertNotEqual(AppStore.dailyRecommendationSeed(day: day, defaults: defaults), refreshed)
        // A new day starts afresh, and a 刷新 on it doesn't carry over to another day.
        XCTAssertEqual(AppStore.dailyRecommendationSeed(day: day + 1, defaults: defaults), day + 1)
        AppStore.recordDailyRecommendationRefresh(on: day + 1, defaults: defaults)
        XCTAssertNotEqual(AppStore.dailyRecommendationSeed(day: day + 1, defaults: defaults), day + 1)
        XCTAssertEqual(AppStore.dailyRecommendationSeed(day: day, defaults: defaults), day)
    }

    @MainActor
    func testDailyRecommendationStaysForTheDayAndFollowsRefreshAndNewDay() async throws {
        let account = testSession()
        let server = MockLibraryServer(songs: (1...80).map { "song-\($0)" })
        let environment = try StoreTestEnvironment(server: server)
        defer { environment.tearDown() }

        let store = await environment.signIn(account)
        let today = store.dailyRecommendedSongs.map(\.id)
        XCTAssertEqual(today.count, 50)
        let sameDay = await environment.signIn(account)
        XCTAssertEqual(sameDay.dailyRecommendedSongs.map(\.id), today)

        await store.refreshDailyRecommendation()
        let refreshed = store.dailyRecommendedSongs.map(\.id)
        XCTAssertEqual(refreshed.count, 50)
        XCTAssertNotEqual(refreshed, today)
        // The refreshed list stays for the rest of the day, across launches.
        let afterRefresh = await environment.signIn(account)
        XCTAssertEqual(afterRefresh.dailyRecommendedSongs.map(\.id), refreshed)

        // Coming back to the app on the next day moves on to that day's list.
        let tomorrow = Date().addingTimeInterval(86_400)
        store.now = { tomorrow }
        store.refreshIfStale()
        try await waitFor { store.dailyRecommendedSongs.map(\.id) != refreshed }
        XCTAssertNotEqual(store.dailyRecommendedSongs.map(\.id), today)
        XCTAssertEqual(store.dailyRecommendedSongs.count, 50)
    }

    func testEveryMetadataFieldCountsAsAChange() throws {
        let base: [String: Any] = [
            "Id": "song", "Name": "Name", "Album": "Album", "AlbumId": "album",
            "AlbumPrimaryImageTag": "tag", "Artists": ["Artist"], "AlbumArtist": "Album Artist",
            "ParentId": "parent", "PrimaryImageItemId": "image", "Type": "Audio", "MediaType": "Audio",
            "Container": "flac", "Bitrate": 900_000, "MediaSources": [["Id": "source", "Container": "flac"]],
            "IsFolder": false, "RunTimeTicks": 2_000_000_000, "IndexNumber": 1, "ParentIndexNumber": 1,
            "SortName": "name", "ProductionYear": 2020, "ImageTags": ["Primary": "tag"],
            "DateCreated": "2024-05-01T12:34:56.123Z",
            "UserData": ["PlayCount": 3, "Played": true]
        ]
        let changes: [String: Any] = [
            "Id": "other", "Name": "Other", "Album": "Other", "AlbumId": "other",
            "AlbumPrimaryImageTag": "other", "Artists": ["Other"], "AlbumArtist": "Other",
            "ParentId": "other", "PrimaryImageItemId": "other", "Type": "AudioBook", "MediaType": "Video",
            "Container": "mp3", "Bitrate": 320_000, "MediaSources": [["Id": "other", "Container": "mp3"]],
            "IsFolder": true, "RunTimeTicks": 1, "IndexNumber": 2, "ParentIndexNumber": 2,
            "SortName": "other", "ProductionYear": 1999, "ImageTags": ["Primary": "other"],
            "DateCreated": "2024-05-01T12:35:10Z",
            "PrivSongNetease": ["songId": "1", "source": "daily", "isVIP": false]
        ]
        let original = try decodedItem(base)
        for (key, value) in changes {
            var changed = base
            changed[key] = value
            XCTAssertFalse(original.hasSameMetadata(as: try decodedItem(changed)), "\(key) changed")
        }

        // Play data isn't metadata, and neither is a fraction of a second: snapshots from before
        // fractional seconds were kept store this date without them.
        var replayed = base
        replayed["UserData"] = ["PlayCount": 4]
        replayed["DateCreated"] = "2024-05-01T12:34:56Z"
        XCTAssertTrue(original.hasSameMetadata(as: try decodedItem(replayed)))
    }

    func testLibrarySnapshotRoundTripIsNoLibraryChange() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // Emby sends seven fractional digits.
        let songs = try (1...3).map { index in
            try decodedItem([
                "Id": "s\(index)", "Name": "s\(index)", "Type": "Audio",
                "DateCreated": "2024-05-0\(index)T08:00:00.123456\(index)Z",
                "UserData": ["PlayCount": index, "LastPlayedDate": "2024-06-01T10:00:00.9876543Z"]
            ])
        }
        let store = LibrarySnapshotStore(directory: directory)
        store.save(LibrarySnapshot(savedAt: Date(), songs: songs, playlists: [], audiobookEpisodes: [], mostPlayedSongs: []))
        let restored = try XCTUnwrap(store.load()).songs

        XCTAssertTrue(restored.hasSameMetadata(as: songs))
        switch LibraryUpdate.make(from: restored, to: songs, day: 1) {
        case .some(.unchanged), .some(.playDataOnly):
            break
        default:
            XCTFail("A launch from the snapshot must not count as a library change")
        }

        let replayed = try (1...3).map { index in
            try decodedItem([
                "Id": "s\(index)", "Name": "s\(index)", "Type": "Audio",
                "DateCreated": "2024-05-0\(index)T08:00:00.123456\(index)Z",
                "UserData": ["PlayCount": index + 10]
            ])
        }
        guard case .some(.playDataOnly) = LibraryUpdate.make(from: songs, to: replayed, day: 1) else {
            return XCTFail("New play counts alone are play data")
        }
        let renamed = [try decodedItem(["Id": "s1", "Name": "Renamed", "Type": "Audio"])] + Array(songs.dropFirst())
        guard case .some(.changed) = LibraryUpdate.make(from: songs, to: renamed, day: 1) else {
            return XCTFail("A renamed song is a library change")
        }
    }

    func testLibrarySnapshotKeepsItemsApartFromSmallEdits() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try testSong("first")
        let second = try testSong("second")
        // A snapshot of an earlier version, replaced by the first save.
        let legacy = directory.appendingPathComponent(LibrarySnapshotStore.fileName)
        try Data(#"{"version":3}"#.utf8).write(to: legacy)

        let store = LibrarySnapshotStore(directory: directory)
        let mix = MusicPlaylist(id: "mix", name: "Mix", description: "1 首歌曲", songs: [second], songCount: 1)
        let generated = MusicPlaylist(id: "recent", name: "最近播放", description: "按当前资料库生成", songs: [first])
        store.save(LibrarySnapshot(
            savedAt: Date(timeIntervalSince1970: 1), songs: [first, second], playlists: [mix, generated],
            audiobookEpisodes: [], mostPlayedSongs: [first]
        ))
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
        // Generated playlists are derived from the songs and aren't saved.
        XCTAssertEqual(store.load()?.playlists.map(\.id), ["mix"])

        // A rename writes the small file only: these songs never reach the disk.
        let renamed = MusicPlaylist(id: "mix", name: "Renamed", description: "1 首歌曲", songs: [second], songCount: 1)
        store.save(LibrarySnapshot(
            savedAt: Date(timeIntervalSince1970: 2), songs: [first], playlists: [renamed],
            audiobookEpisodes: [], mostPlayedSongs: [first]
        ), includingItems: false)
        let loaded = try XCTUnwrap(store.load())
        XCTAssertEqual(loaded.songs.map(\.id), ["first", "second"])
        XCTAssertEqual(loaded.playlists.map(\.name), ["Renamed"])
        XCTAssertEqual(loaded.playlists.first?.songs.map(\.id), ["second"])
        XCTAssertEqual(loaded.savedAt, Date(timeIntervalSince1970: 2))
    }

    @MainActor
    func testEmptyLibrarySnapshotFallsBackToTheHomeSnapshot() async throws {
        let account = testSession()
        let environment = try StoreTestEnvironment()
        defer { environment.tearDown() }
        let directory = account.account.directory(in: environment.directory)
        let added = try (1...3).map { try testSong("new-\($0)") }
        // Written by a version that saved the library before its songs had loaded.
        LibrarySnapshotStore(directory: directory).save(LibrarySnapshot(
            savedAt: Date(timeIntervalSince1970: 100), songs: [], playlists: [], audiobookEpisodes: [], mostPlayedSongs: []
        ))
        InitialHomeContentSnapshotStore(directory: directory).save(InitialHomeContent(
            playlists: [], audiobookEpisodes: [], dailySeedSongs: added, recentlyAddedSongs: added, mostPlayedSongs: added
        ))
        MockEmbyProtocol.handler.withLock { $0 = { request in
            if request.url?.path.hasSuffix("/AuthenticateByName") == true { return loginReply(account.userId) }
            return .failure(URLError(.notConnectedToInternet))
        } }

        let store = environment.makeStore()
        await store.signIn(server: account.serverURL.absoluteString, username: account.username, password: "test")
        XCTAssertEqual(store.recentlyAddedSongs.map(\.id), ["new-1", "new-2", "new-3"])
        XCTAssertEqual(Set(store.dailyRecommendedSongs.map(\.id)), ["new-1", "new-2", "new-3"])
    }

    @MainActor
    func testNoLibrarySnapshotIsWrittenBeforeTheSongsHaveLoaded() async throws {
        let account = testSession()
        let server = MockLibraryServer(songs: ["s1", "s2"], playlists: [.init(id: "p1", name: "A", songs: [])])
        server.update { $0.failsSongList = true }
        let environment = try StoreTestEnvironment(server: server)
        defer { environment.tearDown() }

        let store = await environment.signIn(account)
        XCTAssertTrue(store.songs.isEmpty)
        XCTAssertEqual(Set(store.recentlyAddedSongs.map(\.id)), ["s1", "s2"])
        // An edit before the songs have loaded doesn't write a library snapshot without them.
        try await store.deletePlaylist(playlistId: "p1")
        accountPersistenceQueue.sync {}
        let directory = account.account.directory(in: environment.directory)
        for name in [LibrarySnapshotStore.fileName, LibrarySnapshotStore.itemsFileName, LibrarySnapshotStore.metadataFileName] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path), name)
        }

        // So the next launch still shows the home snapshot's lists.
        let relaunched = await environment.signIn(account)
        XCTAssertEqual(Set(relaunched.recentlyAddedSongs.map(\.id)), ["s1", "s2"])
        XCTAssertFalse(relaunched.dailyRecommendedSongs.isEmpty)
    }

    @MainActor
    func testServerFavoritesKeepWhatTheFetchDoesNotCover() throws {
        let library = try ["s1", "s2", "s3"].map { try testSong($0) }
        let favorites = FavoritesSync()
        var saved: Set<String> = []
        favorites.onChange = { saved = $0 }
        favorites.restore(["s1", "s2", "episode", "elsewhere"], library: library)
        XCTAssertEqual(favorites.songs.map(\.id), ["s1", "s2"])

        // The server lists s2 and s3: s1 was unfavourited elsewhere. The audiobook episode and the
        // item outside the library aren't covered by the fetch, so they stay.
        favorites.applyServerFavorites([library[1], library[2]], library: library, deletedIds: []) { id in
            library.contains { $0.id == id }
        }
        XCTAssertEqual(favorites.ids, ["s2", "s3", "episode", "elsewhere"])
        XCTAssertEqual(saved, favorites.ids)
        XCTAssertEqual(favorites.songs.map(\.id), ["s2", "s3"])

        // A tap still waiting for the server keeps its own state.
        let change = favorites.begin(toggling: library[0], library: library)
        favorites.applyServerFavorites([library[1]], library: library, deletedIds: ["s3"]) { id in
            library.contains { $0.id == id }
        }
        XCTAssertEqual(favorites.ids, ["s1", "s2", "episode", "elsewhere"])
        favorites.rollback(change, library: library)
        XCTAssertEqual(favorites.ids, ["s2", "episode", "elsewhere"])
    }

    @MainActor
    func testRefusedFavoriteIsRolledBack() async throws {
        let account = testSession()
        let server = MockLibraryServer(songs: ["s1", "s2"], favorites: ["s2"])
        let environment = try StoreTestEnvironment(server: server)
        defer { environment.tearDown() }

        let store = await environment.signIn(account)
        XCTAssertEqual(store.favoriteSongIds, ["s2"])
        let song = try XCTUnwrap(store.songs.first { $0.id == "s1" })

        server.update { $0.failsFavoriteChanges = true }
        store.toggleFavorite(song)
        XCTAssertTrue(store.isFavorite(song), "A tap shows at once")
        try await waitFor { store.favoriteErrorMessage != nil }
        XCTAssertFalse(store.isFavorite(song))
        XCTAssertEqual(store.favoriteSongIds, ["s2"])
        XCTAssertEqual(store.favoriteSongs.map(\.id), ["s2"])

        server.update { $0.failsFavoriteChanges = false }
        store.toggleFavorite(song)
        try await waitFor { server.favorites.contains("s1") }
        XCTAssertTrue(store.isFavorite(song))
        let saved = environment.defaults.stringArray(forKey: "FavoriteSongIds.\(account.account.id)") ?? []
        XCTAssertEqual(Set(saved), ["s1", "s2"])
    }

    @MainActor
    func testDeletingASongCleansUpEverywhere() async throws {
        let account = testSession()
        let server = MockLibraryServer(
            songs: ["s1", "s2", "s3"],
            playlists: [.init(id: "p1", name: "Mix", songs: ["s1", "s2", "s1"])],
            favorites: ["s1", "s2"]
        )
        let environment = try StoreTestEnvironment(server: server)
        defer { environment.tearDown() }

        let store = await environment.signIn(account)
        _ = try await store.loadPlaylistSongsIfNeeded(playlistId: "p1")
        XCTAssertEqual(store.playlists.first { $0.id == "p1" }?.songs.map(\.id), ["s1", "s2", "s1"])
        let doomed = try XCTUnwrap(store.songs.first { $0.id == "s1" })
        store.registerPlayback(song: doomed)
        XCTAssertTrue(store.mostPlayedSongs.contains { $0.id == "s1" })
        XCTAssertTrue(store.favoriteSongIds.contains("s1"))
        XCTAssertEqual(store.recentSongIds, ["s1"])

        try await store.deleteSong(doomed)

        // Both of its entries leave the playlist, which stays complete and so opens offline.
        let playlist = try XCTUnwrap(store.playlists.first { $0.id == "p1" })
        XCTAssertEqual(playlist.songs.map(\.id), ["s2"])
        XCTAssertEqual(playlist.songCount, 1)
        XCTAssertTrue(playlist.hasCompleteSongList)
        XCTAssertFalse(store.songs.contains { $0.id == "s1" })
        XCTAssertFalse(store.mostPlayedSongs.contains { $0.id == "s1" })
        XCTAssertFalse(store.favoriteSongIds.contains("s1"))
        XCTAssertFalse(store.favoriteSongs.contains { $0.id == "s1" })
        XCTAssertTrue(store.recentSongIds.isEmpty)
        XCTAssertTrue(store.recentlyPlayedSongs.isEmpty)
        XCTAssertTrue(store.deletedSongIds.contains("s1"))
        let savedRecent = environment.defaults.stringArray(forKey: "RecentSongIds.\(account.account.id)")
        XCTAssertEqual(savedRecent, [])
    }

    @MainActor
    func testAccountsKeepTheirOwnSettingsAndSignOutClearsThem() async throws {
        let first = testSession()
        let second = testSession()
        let server = MockLibraryServer(songs: ["s1", "s2"], playlists: [
            .init(id: "p1", name: "A", songs: []),
            .init(id: "p2", name: "B", songs: [])
        ])
        let environment = try StoreTestEnvironment(server: server)
        defer { environment.tearDown() }

        let store = await environment.signIn(first)
        let song = try XCTUnwrap(store.songs.first)
        store.registerPlayback(song: song)
        store.addRecentSearch("first")
        store.movePlaylists(fromOffsets: IndexSet(integer: 0), toOffset: 2)
        store.toggleFavorite(song)
        try await waitFor { server.favorites.contains(song.id) }
        // A playlist whose creation didn't finish, kept as `createRealtimePlaylist` keeps one to
        // resume, so sign-out is seen to forget it too.
        environment.defaults.set(
            ["selection": "p3"],
            forKey: "\(AccountPreferences.Key.unfinishedPlaylistWrites.rawValue).\(first.account.id)"
        )
        // What a server without folders leaves.
        environment.defaults.set(["folders"], forKey: "\(AccountPreferences.Key.missingFeatures.rawValue).\(first.account.id)")
        let firstKeys = AccountPreferences.Key.allCases.map { "\($0.rawValue).\(first.account.id)" }
        for key in firstKeys {
            XCTAssertNotNil(environment.defaults.object(forKey: key), key)
        }

        // Another account starts with nothing of the first one's.
        _ = await environment.signIn(second, using: store)
        XCTAssertEqual(store.session?.account, second.account)
        XCTAssertTrue(store.recentSongIds.isEmpty)
        XCTAssertTrue(store.recentSearches.isEmpty)
        XCTAssertTrue(store.playlistOrder.isEmpty)

        // Switching back finds the first account's settings as they were.
        _ = await environment.signIn(first, using: store)
        XCTAssertEqual(store.recentSongIds, [song.id])
        XCTAssertEqual(store.recentSearches, ["first"])
        XCTAssertEqual(store.playlistOrder, ["p2", "p1"])

        store.signOut()
        for key in firstKeys {
            XCTAssertNil(environment.defaults.object(forKey: key), key)
        }
        XCTAssertNil(store.session)
        XCTAssertTrue(store.songs.isEmpty)
        XCTAssertTrue(store.recentSongIds.isEmpty)
        XCTAssertTrue(store.favoriteSongIds.isEmpty)
        accountPersistenceQueue.sync {}
        let folder = first.account.directory(in: environment.directory)
        for name in [LibrarySnapshotStore.itemsFileName, LibrarySnapshotStore.metadataFileName, InitialHomeContentSnapshotStore.fileName] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path), name)
        }
    }

    @MainActor
    func testAccountMovesToTheServerIdKeyWithItsData() async throws {
        let account = testSession()
        let server = MockLibraryServer(songs: ["s1"])
        let environment = try StoreTestEnvironment(server: server)
        defer { environment.tearDown() }

        // Signed in while the server didn't tell its Id: the data is under the address key.
        let store = await environment.signIn(account)
        XCTAssertEqual(store.session?.account, account.account)
        store.registerPlayback(song: try XCTUnwrap(store.songs.first))
        store.addRecentSearch("kept")
        accountPersistenceQueue.sync {}
        let addressFolder = account.account.directory(in: environment.directory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: addressFolder.path))

        // Once it does, signing in keys the account by it and brings the data along.
        server.update { $0.serverId = "server-1" }
        let next = environment.makeStore()
        await next.signIn(server: account.serverURL.absoluteString, username: account.username, password: "test")
        let identified = AccountStorage(serverURL: account.serverURL, userId: account.userId, serverId: "server-1")
        XCTAssertEqual(next.session?.account, identified)
        XCTAssertEqual(next.recentSongIds, ["s1"])
        XCTAssertEqual(next.recentSearches, ["kept"])
        XCTAssertEqual(next.songs.map(\.id), ["s1"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: addressFolder.path))
        XCTAssertNil(environment.defaults.object(forKey: "RecentSongIds.\(account.account.id)"))

        // The same server at another address is the same account.
        let lanAddress = "http://192.168.1.20:8096"
        server.update { $0.userIdsByHost["192.168.1.20"] = account.userId }
        await next.signIn(server: lanAddress, username: account.username, password: "test")
        XCTAssertEqual(next.session?.account, identified)
        XCTAssertEqual(next.session?.serverURL.host, "192.168.1.20")
        XCTAssertEqual(next.recentSongIds, ["s1"])
        await next.refreshLibrary()
    }

    @MainActor
    func testRecentlyPlayedListsLibrarySongsOnly() async throws {
        let account = testSession()
        let server = MockLibraryServer(songs: ["s1", "s2", "s3"])
        let environment = try StoreTestEnvironment(server: server)
        defer { environment.tearDown() }

        let store = await environment.signIn(account)
        XCTAssertNil(store.lastPlayedSong, "Nothing was played, so there's no last song to show")
        let songs = store.songs.sorted { $0.id < $1.id }
        store.registerPlayback(song: songs[0])
        store.registerPlayback(song: songs[1])
        store.registerPlayback(song: songs[0])
        XCTAssertEqual(store.recentSongIds, ["s1", "s2"])
        XCTAssertEqual(store.recentlyPlayedSongs.map(\.id), ["s1", "s2"])
        XCTAssertEqual(store.lastPlayedSong?.id, "s1")

        // Audiobook episodes and NetEase songs stay out of it.
        store.registerPlayback(song: try decodedItem(["Id": "episode", "Name": "Episode", "Type": "AudioBook"]))
        let neteaseTrack = try JSONDecoder().decode(NeteaseSongDTO.self, from: Data(#"{"id":7,"name":"云"}"#.utf8))
        store.registerPlayback(song: AudioItem(netease: neteaseTrack, source: .daily))
        XCTAssertEqual(store.recentSongIds, ["s1", "s2"])

        // Kept for the account.
        let relaunched = await environment.signIn(account)
        XCTAssertEqual(relaunched.recentlyPlayedSongs.map(\.id), ["s1", "s2"])

        // Whatever starts a song, the player reports it and it's recorded once.
        let player = PlayerController()
        store.player = player
        player.onSongStarted?(songs[2])
        XCTAssertEqual(store.recentSongIds, ["s3", "s1", "s2"])
    }

    @MainActor
    func testRefreshingBookKeepsMostRecentlyPlayedEpisode() throws {
        let episodes = try [1, 3].map { index in
            try decodedItem([
                "Id": "e\(index)", "Name": "Episode", "Type": "AudioBook",
                "UserData": ["PlaybackPositionTicks": 200_000_000, "LastPlayedDate": "2026-01-0\(index)T12:00:00Z"]
            ])
        }
        let book = Audiobook(id: "book", title: "Book", author: "Author", episodes: episodes)
        let tracker = AudiobookProgressTracker()
        tracker.mergeServerProgress(from: episodes, updatesExisting: true, currentEpisodeId: nil)
        XCTAssertEqual(tracker.resumeTarget(for: book)?.episode.id, "e3")
        tracker.record(episode: episodes[0], position: 45, duration: 3000, isFinished: false,
                       isCheckpoint: true, at: Date(timeIntervalSince1970: 2_000_000_000))
        tracker.mergeServerProgress(from: episodes, updatesExisting: true, currentEpisodeId: nil)
        XCTAssertEqual(tracker.resumeTarget(for: book)?.position, 45)
    }

    @MainActor
    func testAudiobookProgressThresholds() throws {
        // 50-minute episodes: there the last 30 s and the last 10 s are shorter than the last 2 %.
        let episodes = try (1...3).map { index in
            try decodedItem([
                "Id": "e\(index)", "Name": "Episode \(index)", "Type": "AudioBook", "Album": "Book",
                "AlbumId": "book", "IndexNumber": index, "RunTimeTicks": 30_000_000_000
            ])
        }
        let book = Audiobook(id: "book", title: "Book", author: "Author", episodes: episodes)
        let tracker = AudiobookProgressTracker()
        var saves = 0
        tracker.onChange = { _ in saves += 1 }

        XCTAssertNil(tracker.recordedEpisodeIndex(for: book))
        XCTAssertEqual(tracker.resumeTarget(for: book)?.episode.id, "e1")

        // The first seconds aren't worth resuming or showing.
        tracker.record(episode: episodes[0], position: 4, duration: 3000, isFinished: false, isCheckpoint: true)
        XCTAssertEqual(tracker.resumePosition(for: episodes[0]), 0)
        XCTAssertNil(tracker.progressText(for: episodes[0]))

        tracker.record(episode: episodes[0], position: 125, duration: 3000, isFinished: false, isCheckpoint: true)
        XCTAssertEqual(tracker.resumePosition(for: episodes[0]), 125)
        XCTAssertEqual(tracker.progressText(for: episodes[0]), "上次 2:05")
        XCTAssertEqual(tracker.resumeTarget(for: book)?.episode.id, "e1")
        XCTAssertEqual(tracker.resumeTarget(for: book)?.position, 125)
        XCTAssertEqual(tracker.recordedEpisodeIndex(for: book), 0)

        // In its last 30 s an episode starts over rather than resuming just before the end...
        tracker.record(episode: episodes[0], position: 2975, duration: 3000, isFinished: false, isCheckpoint: true)
        XCTAssertEqual(tracker.progress["e1"]?.isFinished, false)
        XCTAssertEqual(tracker.resumePosition(for: episodes[0]), 0)

        // ...and in its last 10 s it counts as finished: the book goes on with the next episode.
        tracker.record(episode: episodes[0], position: 2991, duration: 3000, isFinished: false, isCheckpoint: true)
        XCTAssertEqual(tracker.progress["e1"]?.isFinished, true)
        XCTAssertEqual(tracker.progressText(for: episodes[0]), "已听完")
        XCTAssertEqual(tracker.resumeTarget(for: book)?.episode.id, "e2")
        XCTAssertEqual(tracker.recordedEpisodeIndex(for: book), 1)

        // Between checkpoints, the position is published at most every 30 s, but counts at once.
        let start = Date()
        let savesBefore = saves
        tracker.record(episode: episodes[1], position: 50, duration: 3000, isFinished: false, isCheckpoint: true, at: start)
        tracker.record(
            episode: episodes[1], position: 60, duration: 3000, isFinished: false, isCheckpoint: false,
            at: start.addingTimeInterval(10)
        )
        XCTAssertEqual(tracker.progress["e2"]?.position, 50)
        XCTAssertEqual(tracker.mergedProgress(for: episodes[1])?.position, 60)
        tracker.record(
            episode: episodes[1], position: 90, duration: 3000, isFinished: false, isCheckpoint: false,
            at: start.addingTimeInterval(31)
        )
        XCTAssertEqual(tracker.progress["e2"]?.position, 90)
        XCTAssertEqual(saves, savesBefore + 2)

        // The whole book finished: 听到 stays on the last episode, and playing starts over.
        for episode in episodes.dropFirst() {
            tracker.record(episode: episode, position: 3000, duration: 3000, isFinished: true, isCheckpoint: true)
        }
        XCTAssertEqual(tracker.recordedEpisodeIndex(for: book), 2)
        XCTAssertEqual(tracker.resumeTarget(for: book)?.episode.id, "e1")
    }
}

/// UserDefaults and a data folder of a test's own, so stores under test never touch the app's.
@MainActor
private final class StoreTestEnvironment {
    let defaults: UserDefaults
    let directory: URL
    private let suiteName: String
    private var stores: [AppStore] = []

    /// With `server`, the mock Emby protocol answers from it.
    init(server: MockLibraryServer? = nil) throws {
        suiteName = "PrivSongTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        if let server {
            MockEmbyProtocol.handler.withLock { $0 = { server.reply(to: $0) } }
        }
    }

    func makeStore() -> AppStore {
        let store = AppStore(
            client: mockClient(),
            restoresSession: false,
            defaults: defaults,
            dataDirectory: directory,
            serverInfoSession: mockSession()
        )
        stores.append(store)
        return store
    }

    /// Signs in (a new store, like a launch, unless `existing` is given) and waits for the full
    /// library refresh sign-in starts, so the library has settled.
    func signIn(_ account: ServerSession, using existing: AppStore? = nil) async -> AppStore {
        let store = existing ?? makeStore()
        await store.signIn(server: account.serverURL.absoluteString, username: account.username, password: "test")
        await store.refreshLibrary()
        return store
    }

    func tearDown() {
        stores.forEach { $0.signOut() }
        MockEmbyProtocol.handler.withLock { $0 = nil }
        defaults.removePersistentDomain(forName: suiteName)
        let directory = self.directory
        // After the writes and deletes the sign-outs queued.
        accountPersistenceQueue.async {
            try? FileManager.default.removeItem(at: directory)
        }
    }
}

/// A small Emby server for store tests: one music library with playlists and favourites, kept in
/// memory and changed by the requests that edit them. A host's first label is its user ID unless
/// `userIdsByHost` says otherwise.
private final class MockLibraryServer: Sendable {
    struct Playlist: Sendable {
        let id: String
        var name: String
        var songs: [String]
    }

    struct State: Sendable {
        var songs: [String]
        var playlists: [Playlist]
        var favorites: [String]
        var serverId: String?
        var userIdsByHost: [String: String] = [:]
        var failsFavoriteChanges = false
        /// The full song list fails; the home page's samples still load.
        var failsSongList = false
        /// Songs added to a playlist are answered with 200 and left out, as Emby does without permission.
        var ignoresPlaylistAdditions = false
        /// Requests for a playlist's songs, its covers included.
        var playlistItemRequests = 0
    }

    private let state: OSAllocatedUnfairLock<State>

    init(songs: [String], playlists: [Playlist] = [], favorites: [String] = [], serverId: String? = nil) {
        state = OSAllocatedUnfairLock(initialState: State(
            songs: songs, playlists: playlists, favorites: favorites, serverId: serverId
        ))
    }

    var favorites: [String] {
        state.withLock { $0.favorites }
    }

    var playlists: [Playlist] {
        state.withLock { $0.playlists }
    }

    var playlistItemRequests: Int {
        state.withLock { $0.playlistItemRequests }
    }

    func update(_ change: @Sendable (inout State) -> Void) {
        state.withLock { change(&$0) }
    }

    func reply(to request: URLRequest) -> MockReply {
        guard let url = request.url else { return .failure(URLError(.badURL)) }
        let method = request.httpMethod ?? "GET"
        return state.withLock { state in
            let path = url.path
            if path.hasSuffix("/AuthenticateByName") {
                let host = url.host ?? ""
                return loginReply(state.userIdsByHost[host] ?? String(host.prefix(while: { $0 != "." })))
            }
            if path.hasSuffix("/System/Info/Public") {
                guard let serverId = state.serverId else { return .json(404, [:]) }
                return .json(200, ["Id": serverId, "ServerName": "Mock"])
            }
            if path.hasSuffix("/Views") { return musicViewsReply() }
            if path.hasSuffix("/Items/Delete") {
                let ids = Set((queryValue("Ids", in: url) ?? "").components(separatedBy: ","))
                state.songs.removeAll { ids.contains($0) }
                state.playlists.removeAll { ids.contains($0.id) }
                for index in state.playlists.indices {
                    state.playlists[index].songs.removeAll { ids.contains($0) }
                }
                state.favorites.removeAll { ids.contains($0) }
                return .json(200, [:])
            }
            if path.contains("/FavoriteItems/") {
                if state.failsFavoriteChanges { return .json(500, [:]) }
                let id = url.lastPathComponent
                state.favorites.removeAll { $0 == id }
                if method != "DELETE" { state.favorites.append(id) }
                return .json(200, ["IsFavorite": method != "DELETE"])
            }
            if path.contains("/Playlists/"), path.hasSuffix("/Items") {
                let playlistId = url.deletingLastPathComponent().lastPathComponent
                if method == "POST" {
                    let added = (queryValue("Ids", in: url) ?? "").components(separatedBy: ",")
                    if !state.ignoresPlaylistAdditions, let index = state.playlists.firstIndex(where: { $0.id == playlistId }) {
                        state.playlists[index].songs += added
                    }
                    return .json(200, [:])
                }
                if method == "DELETE" { return .json(500, [:]) }
                let songs = state.playlists.first { $0.id == playlistId }?.songs ?? []
                state.playlistItemRequests += 1
                let limit = queryValue("Limit", in: url).flatMap { Int($0) } ?? songs.count
                return .json(200, ["Items": songs.prefix(limit).map(audioItem), "TotalRecordCount": songs.count])
            }
            if queryValue("IncludeItemTypes", in: url) == "Playlist" {
                let items: [[String: Any]] = state.playlists.map { ["Id": $0.id, "Name": $0.name, "ChildCount": $0.songs.count] }
                return .json(200, ["Items": items, "TotalRecordCount": items.count])
            }
            if queryValue("Filters", in: url) == "IsFavorite" {
                let favorites = state.favorites.filter { state.songs.contains($0) }
                return .json(200, ["Items": favorites.map(audioItem), "TotalRecordCount": favorites.count])
            }
            if let ids = queryValue("Ids", in: url) {
                let found = ids.components(separatedBy: ",").filter { state.songs.contains($0) }
                return .json(200, ["Items": found.map(audioItem), "TotalRecordCount": found.count])
            }
            if queryValue("IncludeItemTypes", in: url) == "Audio" {
                if state.failsSongList, queryValue("SortBy", in: url) == "SortName" { return .json(500, [:]) }
                return .json(200, ["Items": state.songs.map(audioItem), "TotalRecordCount": state.songs.count])
            }
            return .json(200, ["Items": [], "TotalRecordCount": 0])
        }
    }
}

/// How long a test waits for something that should happen at once: a busy CI simulator can take many
/// seconds over its first request.
let slowestWait = Duration.seconds(30)

@MainActor
private func waitFor(
    _ condition: @MainActor () -> Bool,
    file: StaticString = #filePath,
    line: UInt = #line
) async throws {
    let deadline = ContinuousClock.now + slowestWait
    while ContinuousClock.now < deadline {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("Timed out waiting", file: file, line: line)
}

/// The queue entry the next-track preload tests prepare by default.
private let preloadEntryID = UUID()

private func decodedItem(_ fields: [String: Any]) throws -> AudioItem {
    try JSONDecoder().decode(AudioItem.self, from: JSONSerialization.data(withJSONObject: fields))
}

private func testSong(_ id: String) throws -> AudioItem {
    try decodedItem(audioItem(id))
}

private func testSession() -> ServerSession {
    let id = UUID().uuidString.lowercased()
    return ServerSession(
        serverURL: URL(string: "https://\(id).example.test/")!,
        userId: id, username: id, accessToken: "test-token"
    )
}

private func makeTemporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func mockSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [MockEmbyProtocol.self]
    return URLSession(configuration: configuration)
}

private func mockClient() -> EmbyClient {
    EmbyClient(session: mockSession())
}

private func loginReply(_ userID: String) -> MockReply {
    .json(200, ["User": ["Id": userID, "Name": userID], "AccessToken": "test-token"])
}

private func musicViewsReply() -> MockReply {
    .json(200, ["Items": [["Id": "music", "Name": "Music", "CollectionType": "music"]]])
}

private func audioItem(_ id: String) -> [String: Any] {
    ["Id": id, "Name": id, "Type": "Audio"]
}

private func folderItem(_ id: String) -> [String: Any] {
    ["Id": id, "Name": id, "Type": "Folder", "IsFolder": true]
}

private func queryValue(_ name: String, in url: URL) -> String? {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
}

/// Folders listed without a type filter: the unfiltered library listing and the folder walk.
private func crawledFolders(in urls: [URL]) -> Set<String> {
    Set(urls.compactMap { url -> String? in
        guard queryValue("IncludeItemTypes", in: url) == nil, queryValue("MediaTypes", in: url) == nil else {
            return nil
        }
        return queryValue("ParentId", in: url)
    })
}

private enum MockReply: Sendable {
    case response(Int, Data, TimeInterval)
    case failure(URLError)

    static func json(_ status: Int, _ object: [String: Any], delay: TimeInterval = 0) -> Self {
        do {
            return .response(status, try JSONSerialization.data(withJSONObject: object), delay)
        } catch {
            return .failure(URLError(.cannotParseResponse))
        }
    }
}

private final class MockEmbyProtocol: URLProtocol, @unchecked Sendable {
    static let handler = OSAllocatedUnfairLock<(@Sendable (URLRequest) -> MockReply)?>(initialState: nil)
    private let stopped = OSAllocatedUnfairLock(initialState: false)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handler = Self.handler.withLock { $0 }
        switch handler?(request) ?? .failure(URLError(.unsupportedURL)) {
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        case .response(let status, let data, let delay):
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in
                guard !stopped.withLock({ $0 }), let url = request.url,
                      let response = HTTPURLResponse(
                        url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"]
                      ) else { return }
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            }
        }
    }

    override func stopLoading() {
        stopped.withLock { $0 = true }
    }
}

private final class PlaylistFixture: Sendable {
    private struct State: Sendable {
        var songs: [String]
        var deleteRequests = 0
    }

    private let state: OSAllocatedUnfairLock<State>

    init(songs: [String]) {
        state = OSAllocatedUnfairLock(initialState: State(songs: songs))
    }

    var songIDs: [String] { state.withLock { $0.songs } }

    func reply(to request: URLRequest) -> MockReply {
        let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
        return state.withLock { value in
            switch request.httpMethod {
            case "GET":
                let items = value.songs.map { ["Id": $0, "PlaylistItemId": "entry-\($0)"] }
                return .json(200, ["Items": items, "TotalRecordCount": items.count])
            case "DELETE":
                value.deleteRequests += 1
                if value.deleteRequests == 2 { return .json(503, [:]) }
                let removed = Set(query?.first { $0.name == "EntryIds" }?.value?.components(separatedBy: ",") ?? [])
                value.songs.removeAll { removed.contains("entry-\($0)") }
                return .json(200, [:])
            case "POST":
                value.songs += query?.first { $0.name == "Ids" }?.value?.components(separatedBy: ",") ?? []
                return .json(200, [:])
            default:
                return .json(405, [:])
            }
        }
    }
}
