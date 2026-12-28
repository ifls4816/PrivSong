import Foundation
import os
import XCTest
@testable import PrivSong

/// The parts split out of `PlayerController`, tested on their own: lyrics, stream sources and
/// failover, the network checks, the queue model and the playback report queue.
final class PlaybackPartsTests: XCTestCase {
    // MARK: Lyrics

    func testLRCLinesAreTimedSortedAndRepeatedLinesKeepEveryTimestamp() {
        let lines = LRCParser.parse("""
        [ti:Song]
        [ar:Singer]
        [00:12.50]second
        [00:01.2]first
        [00:20.00][01:02.345]chorus

        [00:30:50]colon separated
        [00:40.00]
        """)
        XCTAssertEqual(lines.map(\.text), ["first", "second", "chorus", "colon separated", "chorus"])
        XCTAssertEqual(lines.map(\.id), [0, 1, 2, 3, 4])
        let times = lines.map { $0.time ?? -1 }
        for (time, expected) in zip(times, [1.2, 12.5, 20, 30.5, 62.345]) {
            XCTAssertEqual(time, expected, accuracy: 0.0001)
        }
    }

    func testLRCOffsetShiftsEveryLineButNeverBeforeTheStart() {
        // A positive offset shows the lyrics earlier.
        let earlier = LRCParser.parse("[offset:500]\n[00:00.20]a\n[00:10.00]b")
        XCTAssertEqual(earlier.map(\.text), ["a", "b"])
        XCTAssertEqual(earlier.compactMap(\.time), [0, 9.5])
        // A negative one later.
        let later = LRCParser.parse("[offset: -250]\n[00:10.00]b")
        XCTAssertEqual(later.first?.time ?? -1, 10.25, accuracy: 0.0001)

        XCTAssertEqual(LRCParser.lyricOffset(in: "[OFFSET:+100]"), 0.1, accuracy: 0.0001)
        XCTAssertEqual(LRCParser.lyricOffset(in: "[00:01.00]no offset"), 0)
        XCTAssertEqual(LRCParser.lyricOffset(in: "[offset:soon]"), 0)
    }

    func testLyricsWithoutTimestampsStayPlainInTheirOrder() {
        let lines = LRCParser.parse("  first line \n\n second line\n")
        XCTAssertEqual(lines.map(\.text), ["first line", "second line"])
        XCTAssertEqual(lines.map(\.time), [nil, nil])
        XCTAssertTrue(LRCParser.parse("\n  \n").isEmpty)
    }

    // MARK: Stream sources and failover

    func testStreamSourcesGoLocalBeforePublicAndTranscodeBeforeDirectBeforeDownload() throws {
        let item = try song("track")
        let candidates = streamCandidates(for: item, playSessionId: "first", transcodeBitrate: 192_000)
        XCTAssertEqual(candidates.map(shape), [
            "http://192.168.1.5:8096 universal",
            "http://192.168.1.5:8096 stream",
            "http://192.168.1.5:8096 Download",
            "https://music.example.test:443 universal",
            "https://music.example.test:443 stream",
            "https://music.example.test:443 Download"
        ])
        // The original quality skips the transcode; off the local network only the public address is left.
        let direct = EmbyClient().playbackURLCandidates(
            for: item, session: account, playSessionId: "first", transcodeBitrate: nil, localServerURL: nil
        )
        XCTAssertEqual(direct.map(shape), ["https://music.example.test:443 stream", "https://music.example.test:443 Download"])

        XCTAssertEqual(StreamSources.playbackReportMethod(for: candidates[0]), .transcode)
        XCTAssertEqual(StreamSources.playbackReportMethod(for: candidates[1]), .directStream)
        XCTAssertEqual(StreamSources.playbackReportMethod(for: nil), .directStream)
    }

    func testLocalSourcesAreThoseAtTheLocalAddressOnly() throws {
        let candidates = streamCandidates(for: try song("track"), playSessionId: "first", transcodeBitrate: 192_000)
        let isLocal = candidates.map {
            StreamSources.isLocal($0, localServerURL: localAddress, signedInServerURL: account.serverURL)
        }
        XCTAssertEqual(isLocal, [true, true, true, false, false, false])
        // Signed in at the local address itself, nothing is "local" to fail over from.
        XCTAssertFalse(StreamSources.isLocal(candidates[0], localServerURL: localAddress, signedInServerURL: localAddress))
        XCTAssertFalse(StreamSources.isLocal(candidates[0], localServerURL: nil, signedInServerURL: account.serverURL))

        XCTAssertEqual(StreamSources.serverKey(URL(string: "https://Music.Example.test/emby")!), "https://music.example.test:443")
        XCTAssertEqual(StreamSources.serverKey(URL(string: "http://nas.local/")!), "http://nas.local:80")
        XCTAssertEqual(StreamSources.serverKey(URL(string: "http://192.168.1.5:8096")!), "http://192.168.1.5:8096")
    }

    func testFailoverMovesToTheNextSourceOrPastTheLocalAddressWhenItStopsAnswering() throws {
        let candidates = streamCandidates(for: try song("track"), playSessionId: "first", transcodeBitrate: 192_000)
        func fallback(after index: Int, skippingLocal: Bool) -> Int {
            StreamSources.fallbackIndex(
                after: index,
                in: candidates,
                skippingLocal: skippingLocal,
                localServerURL: localAddress,
                signedInServerURL: account.serverURL
            )
        }
        // The transcode refused at the local address: its original file there is next.
        XCTAssertEqual(fallback(after: 0, skippingLocal: false), 1)
        // The local address stopped answering: straight to the public address.
        XCTAssertEqual(fallback(after: 0, skippingLocal: true), 3)
        XCTAssertEqual(fallback(after: 2, skippingLocal: true), 3)
        XCTAssertEqual(fallback(after: 4, skippingLocal: true), 5)
        // Nothing left.
        XCTAssertEqual(fallback(after: 5, skippingLocal: false), candidates.count)
    }

    func testSourcesThatFailedAreSkippedOnReconnectUntilAllHave() throws {
        let item = try song("track")
        let candidates = streamCandidates(for: item, playSessionId: "first", transcodeBitrate: 192_000)
        var failed = FailedStreamSources()
        XCTAssertEqual(failed.remaining(of: candidates, for: "track"), candidates)

        failed.insert(candidates[0], for: "track")
        // A reconnect opens the same sources under another play session; the one that failed is
        // still recognised.
        let reconnect = streamCandidates(for: item, playSessionId: "second", transcodeBitrate: 192_000)
        XCTAssertNotEqual(reconnect[0], candidates[0])
        XCTAssertEqual(failed.remaining(of: reconnect, for: "track"), Array(reconnect.dropFirst()))
        XCTAssertTrue(failed.contains(reconnect[0], for: "track"))
        XCTAssertFalse(failed.contains(reconnect[1], for: "track"))
        // Another song starts with every source.
        XCTAssertFalse(failed.contains(reconnect[0], for: "other"))
        XCTAssertEqual(failed.remaining(of: reconnect, for: "other"), reconnect)

        // Once every source failed, all of them are tried again.
        for candidate in candidates {
            failed.insert(candidate, for: "track")
        }
        XCTAssertEqual(failed.remaining(of: reconnect, for: "track"), reconnect)
        // A failure for another song forgets this one's.
        failed.insert(candidates[1], for: "next")
        XCTAssertFalse(failed.contains(candidates[0], for: "track"))
    }

    func testConnectionFailuresAreToldApartFromRefusedSources() {
        XCTAssertTrue(StreamSources.isConnectionFailure(URLError(.cannotConnectToHost)))
        XCTAssertTrue(StreamSources.isConnectionFailure(URLError(.cannotFindHost)))
        XCTAssertTrue(StreamSources.isConnectionFailure(URLError(.timedOut)))
        XCTAssertTrue(StreamSources.isConnectionFailure(URLError(.networkConnectionLost)))
        XCTAssertTrue(StreamSources.isConnectionFailure(NSError(domain: NSPOSIXErrorDomain, code: Int(ECONNREFUSED))))
        // AVFoundation reports the cause underneath an error of its own, sometimes a few levels down.
        let wrapped = NSError(domain: "AVFoundationErrorDomain", code: -11800, userInfo: [
            NSUnderlyingErrorKey: NSError(domain: "CoreMediaErrorDomain", code: -12938, userInfo: [
                NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EHOSTUNREACH))
            ])
        ])
        XCTAssertTrue(StreamSources.isConnectionFailure(wrapped))

        XCTAssertFalse(StreamSources.isConnectionFailure(nil))
        XCTAssertFalse(StreamSources.isConnectionFailure(URLError(.badServerResponse)))
        XCTAssertFalse(StreamSources.isConnectionFailure(URLError(.userAuthenticationRequired)))
        XCTAssertFalse(StreamSources.isConnectionFailure(NSError(domain: "AVFoundationErrorDomain", code: -11828)))
    }

    // MARK: Network

    func testSameNetworkToleratesGatewaysSettling() {
        let home = NetworkIdentity(interfaces: ["en0"], gateways: ["192.168.1.1"])
        // The IPv6 router showing up later, or gateways not known yet: still the same network.
        XCTAssertTrue(home.isSameNetwork(as: NetworkIdentity(interfaces: ["en0"], gateways: ["192.168.1.1", "fe80::1"])))
        XCTAssertTrue(home.isSameNetwork(as: NetworkIdentity(interfaces: ["en0"], gateways: [])))
        XCTAssertTrue(NetworkIdentity(interfaces: ["en0"], gateways: []).isSameNetwork(as: home))
        // Another router, or another interface: another network.
        XCTAssertFalse(home.isSameNetwork(as: NetworkIdentity(interfaces: ["en0"], gateways: ["10.0.0.1"])))
        XCTAssertFalse(home.isSameNetwork(as: NetworkIdentity(interfaces: ["en0", "en2"], gateways: ["192.168.1.1"])))
    }

    func testOnlyAnotherNetworkCountsAsANetworkChange() {
        let home = NetworkIdentity(interfaces: ["en0"], gateways: ["192.168.1.1"])
        let settling = NetworkIdentity(interfaces: ["en0"], gateways: ["192.168.1.1", "fe80::1"])
        let office = NetworkIdentity(interfaces: ["en0"], gateways: ["10.0.0.1"])
        let cellular = NetworkIdentity(interfaces: [], gateways: [])
        func isChange(
            wasAvailable: Bool = true,
            wasCellular: Bool = false,
            isCellular: Bool = false,
            previous: NetworkIdentity?,
            current: NetworkIdentity
        ) -> Bool {
            NetworkIdentity.isNetworkChange(
                wasAvailable: wasAvailable,
                wasCellular: wasCellular,
                isCellular: isCellular,
                previous: previous,
                current: current
            )
        }

        // Routine updates on the same Wi-Fi change nothing.
        XCTAssertFalse(isChange(previous: home, current: settling))
        XCTAssertFalse(isChange(previous: home, current: home))
        // Another Wi-Fi, or the first one seen.
        XCTAssertTrue(isChange(previous: home, current: office))
        XCTAssertTrue(isChange(previous: nil, current: home))
        // Back online, even on the same network.
        XCTAssertTrue(isChange(wasAvailable: false, previous: home, current: home))
        // Between Wi-Fi and cellular, either way.
        XCTAssertTrue(isChange(wasCellular: false, isCellular: true, previous: home, current: cellular))
        XCTAssertTrue(isChange(wasCellular: true, isCellular: false, previous: home, current: home))
        // Updates while on cellular.
        XCTAssertFalse(isChange(wasCellular: true, isCellular: true, previous: nil, current: cellular))
    }

    // MARK: Queue

    func testQueueKeepsEntryIDsAndChangesRevisionOnlyWithTheOrder() throws {
        var queue = PlaybackQueue()
        let songs = try ["A", "B", "A", "C"].map { try song($0) }
        let empty = queue.revision
        queue.replace(with: songs)
        XCTAssertNotEqual(queue.revision, empty)
        let ids = queue.entries.map(\.id)
        XCTAssertEqual(Set(ids).count, 4)

        // The same list again: the same entries, nothing new to save.
        let revision = queue.revision
        queue.replace(with: songs)
        XCTAssertEqual(queue.entries.map(\.id), ids)
        XCTAssertEqual(queue.revision, revision)

        // Another order: each song keeps its entries (a repeated song both of its own, in order).
        queue.replace(with: [songs[3], songs[2], songs[1], songs[0]])
        XCTAssertEqual(queue.entries.map(\.id), [ids[3], ids[0], ids[1], ids[2]])
        XCTAssertNotEqual(queue.revision, revision)

        // The order from before shuffling is part of what's saved.
        let reordered = queue.revision
        queue.songsBeforeShuffle = songs
        XCTAssertNotEqual(queue.revision, reordered)
    }

    func testNextAndPreviousRulesFollowRepeatMode() {
        XCTAssertEqual(PlaybackQueue.entryIndex(from: 0, offset: -1, queueCount: 4, wraps: true), 3)
        XCTAssertNil(PlaybackQueue.entryIndex(from: 3, offset: 1, queueCount: 4, wraps: false))
        XCTAssertEqual(PlaybackQueue.nextIndex(after: 3, queueCount: 4, repeatMode: .all), 0)
        XCTAssertNil(PlaybackQueue.nextIndex(after: 1, queueCount: 4, repeatMode: .one))
    }

    func testQueueEditKeepsTheCurrentEntryWhereverItMoves() throws {
        var queue = PlaybackQueue()
        let songs = try ["A", "B", "C", "D"].map { try song($0) }
        queue.replace(with: songs)
        XCTAssertEqual(queue.upcoming(after: 1).map(\.song.id), ["C", "D"])
        XCTAssertEqual(queue.upcoming(after: nil).map(\.song.id), ["A", "B", "C", "D"])

        // B plays; moving its row to the end takes the current place along.
        let moved = queue.moving(from: 1, to: 3)
        XCTAssertEqual(moved.map(\.song.id), ["A", "C", "D", "B"])
        let index = queue.applyEdit(moved.map(\.song), entries: moved, activeIndex: 1, reference: songs[1], isShuffled: false)
        XCTAssertEqual(index, 3)
        XCTAssertEqual(queue.upcoming(after: index).map(\.song.id), [])

        // Songs set again without entries keep theirs, so the playing one is still found.
        let rebuilt = try ["D", "B", "A"].map { try song($0) }
        XCTAssertEqual(queue.applyEdit(rebuilt, activeIndex: 3, reference: songs[1], isShuffled: false), 1)
        // Without a current entry, the playing song is looked up by itself.
        XCTAssertEqual(queue.applyEdit(songs, activeIndex: nil, reference: songs[2], isShuffled: false), 2)
        // A song no longer queued has no place.
        XCTAssertNil(queue.applyEdit([songs[0]], activeIndex: 1, reference: songs[1], isShuffled: false))
        XCTAssertNil(queue.index(of: nil, near: 0))
    }

    func testPlayNextGoesRightAfterTheCurrentEntryAndQueuesASongOnce() throws {
        var queue = PlaybackQueue()
        queue.replace(with: try ["A", "B", "A", "C"].map { try song($0) })
        // After the second A, where playback is.
        let next = try XCTUnwrap(queue.inserting(try song("D"), offsetFromCurrent: 1, after: 2))
        XCTAssertEqual(next.map(\.song.id), ["A", "B", "A", "D", "C"])
        // A song already queued moves there rather than playing twice.
        let movedUp = try XCTUnwrap(queue.inserting(try song("C"), offsetFromCurrent: 1, after: 0))
        XCTAssertEqual(movedUp.map(\.song.id), ["A", "C", "B", "A"])
        let atEnd = try XCTUnwrap(queue.inserting(try song("B"), offsetFromCurrent: nil, after: 0))
        XCTAssertEqual(atEnd.map(\.song.id), ["A", "A", "C", "B"])
        XCTAssertNil(queue.inserting(try song("D"), offsetFromCurrent: 1, after: 9))
    }

    func testShuffleKeepsThePlayingSongFirstAndEditsReachTheOriginalOrder() throws {
        let songs = try (0..<20).map { try song("s\($0)") }
        let shuffled = PlaybackQueue.shuffled(songs, keeping: songs[7])
        XCTAssertEqual(shuffled.first?.id, "s7")
        XCTAssertEqual(shuffled.map(\.id).sorted(), songs.map(\.id).sorted())
        XCTAssertEqual(PlaybackQueue.shuffled(songs, keeping: nil).count, songs.count)

        var queue = PlaybackQueue()
        let abc = try ["A", "B", "C"].map { try song($0) }
        queue.songsBeforeShuffle = abc
        queue.replace(with: [abc[2], abc[0], abc[1]])
        // B taken out of the shuffled queue and D added: the order to go back to follows.
        let edited = [abc[2], abc[0], try song("D")]
        XCTAssertEqual(queue.applyEdit(edited, activeIndex: 0, reference: abc[2], isShuffled: true), 0)
        XCTAssertEqual(queue.songsBeforeShuffle?.map(\.id), ["A", "C", "D"])
        XCTAssertEqual(queue.songs.map(\.id), ["C", "A", "D"])
        // Not shuffled: the old order is left alone.
        _ = queue.applyEdit([abc[2]], activeIndex: 0, reference: abc[2], isShuffled: false)
        XCTAssertEqual(queue.songsBeforeShuffle?.map(\.id), ["A", "C", "D"])
    }

    // MARK: Playback reports

    @MainActor
    func testPlaybackReportsGoOutInOrderAndAWaitingProgressReportIsReplaced() async throws {
        let sent = OSAllocatedUnfairLock<[String]>(initialState: [])
        let queue = PlaybackReportQueue(deliver: { report in
            sent.withLock { $0.append("\(report.kind) \(Int(report.position)) \(report.playSessionId)") }
        })
        let item = try song("track")
        let session = account
        func report(_ kind: PlaybackReport.Kind, _ position: TimeInterval, _ playSession: String = "p1") -> PlaybackReport {
            PlaybackReport(
                kind: kind, item: item, session: session, playSessionId: playSession,
                playMethod: .directStream, position: position, isPaused: false
            )
        }

        queue.enqueue(report(.started, 0))
        queue.enqueue(report(.progress, 10))
        queue.enqueue(report(.progress, 20))
        queue.enqueue(report(.stopped, 25))
        queue.enqueue(report(.started, 0, "p2"))
        queue.enqueue(report(.progress, 5, "p2"))
        try await waitUntil { sent.withLock { $0.count } == 5 }
        XCTAssertEqual(sent.withLock { $0 }, [
            "started 0 p1", "progress 20 p1", "stopped 25 p1", "started 0 p2", "progress 5 p2"
        ])
    }

    @MainActor
    func testReportTurnedDownForTheTokenTellsTheStore() async throws {
        let queue = PlaybackReportQueue(deliver: { _ in throw ServerError.unauthorized })
        var refused: [ServerSession] = []
        queue.onUnauthorized = { refused.append($0) }
        queue.enqueue(PlaybackReport(
            kind: .progress, item: try song("track"), session: account, playSessionId: "p1",
            playMethod: .transcode, position: 3, isPaused: true
        ))
        try await waitUntil { refused.count == 1 }
        XCTAssertEqual(refused, [account])
    }

    // MARK: Helpers

    private let account = ServerSession(
        serverURL: URL(string: "https://music.example.test/")!,
        userId: "user", username: "user", accessToken: "token"
    )
    private let localAddress = URL(string: "http://192.168.1.5:8096/")!

    private func song(_ id: String) throws -> AudioItem {
        try JSONDecoder().decode(
            AudioItem.self,
            from: JSONSerialization.data(withJSONObject: ["Id": id, "Name": id, "Type": "Audio"])
        )
    }

    private func streamCandidates(
        for item: AudioItem,
        playSessionId: String,
        transcodeBitrate: Int?
    ) -> [AuthenticatedURL] {
        EmbyClient().playbackURLCandidates(
            for: item,
            session: account,
            playSessionId: playSessionId,
            transcodeBitrate: transcodeBitrate,
            localServerURL: localAddress
        )
    }

    /// Which server a source is on, and what it is: `universal` (the transcode), `stream` (the
    /// original file) or `Download`.
    private func shape(_ resource: AuthenticatedURL) -> String {
        "\(StreamSources.serverKey(resource.url)) \(resource.url.lastPathComponent)"
    }

    @MainActor
    private func waitUntil(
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
}
