import AVFoundation
import Foundation
import XCTest
@testable import PrivSong

/// 飞牛音乐's protocol, and the client against a real server: tests/media-server, when
/// PRIVSONG_TEST_SERVER has its address (CI starts it).
@MainActor
final class FnosTests: XCTestCase {
    /// tests/fixtures/fnos-protocol.json, the same line in every app's tests; scripts/check-parity.ps1
    /// compares them.
    private static let shared = #"{"addresses":[["192.168.1.5","http://192.168.1.5:5666/"],["192.168.1.5:8000","http://192.168.1.5:8000/"],["10.0.0.2:5667","https://10.0.0.2:5667/"],["nas.local","http://nas.local:5666/"],["localhost:5666","http://localhost:5666/"],["172.32.0.1","https://172.32.0.1/"],["nas.example.com","https://nas.example.com/"],["nas.example.com:5666","http://nas.example.com:5666/"],[" http://nas.example.com:8080/music/ ","http://nas.example.com:8080/"],["https://nas.example.com:5667/music/login","https://nas.example.com:5667/"],["https://example.com/nas/music","https://example.com/nas/"],["https://example.com/nas","https://example.com/nas/"]],"badAddresses":["","http://","http://user:pw@nas.local/","https://nas.example.com/?a=1"],"password":["中文 Pass+1","29293f9d6671c9cd755d1b2d41623dd853786f0c5f727188eecbb2453c206d23"],"signatures":[{"method":"GET","path":"/music/api/v1/track/list","query":{"size":"200","page":"1","sort":"title,asc"},"body":"","nonce":"123456","timestamp":"1767225600000","sign":"20b4951e3c403285b7c2e8d4bf41029b"},{"method":"GET","path":"/music/api/v1/search/track","query":{"q":"周杰伦 C++ & 100%","page":"1","size":"50"},"body":"","nonce":"654321","timestamp":"1767225600123","sign":"09b6ef21eb9171e59416679dc3287e45"},{"method":"GET","path":"/music/api/v1/user/me","query":{},"body":"","nonce":"100000","timestamp":"1767225600456","sign":"47efff9ef4a2feceb0b8beba77fd43b9"},{"method":"POST","path":"/music/api/v1/favorite-track/create","query":{},"body":"{\"trackGUID\":\"0cc175b9c0f1b6a831c399e269772661\"}","nonce":"999999","timestamp":"1767225600789","sign":"4f2e13360132f405121edecfdf7798e0"},{"method":"POST","path":"/music/api/v1/user/logout","query":{},"body":"","nonce":"222222","timestamp":"1767225600999","sign":"9c2f88dc2e3f2190e19b3b3a07082d56"}]}"#

    private struct Shared: Decodable {
        struct Signature: Decodable {
            let method: String, path: String, query: [String: String], body: String
            let nonce: String, timestamp: String, sign: String
        }

        let addresses: [[String]]
        let badAddresses: [String]
        let password: [String]
        let signatures: [Signature]
    }

    private func shared() throws -> Shared {
        try JSONDecoder().decode(Shared.self, from: Data(Self.shared.utf8))
    }

    func testAddressesAreCompletedAsShared() throws {
        let cases = try shared()
        for pair in cases.addresses {
            XCTAssertEqual(try FnosProtocol.normalizedServerURL(pair[0]).absoluteString, pair[1], pair[0])
        }
        for typed in cases.badAddresses {
            XCTAssertThrowsError(try FnosProtocol.normalizedServerURL(typed), typed)
        }
    }

    func testPasswordsAndRequestsAreSignedAsShared() throws {
        let cases = try shared()
        XCTAssertEqual(FnosProtocol.passwordDigest(cases.password[0]), cases.password[1])
        for item in cases.signatures {
            XCTAssertEqual(FnosProtocol.signature(
                method: item.method, path: item.path, query: item.query, body: item.body, nonce: item.nonce, timestamp: item.timestamp
            ), item.sign, item.path)
        }
    }

    func testTracksBecomeLibraryItems() throws {
        let json = #"{"guid":"t1","title":"海风","coverId":"track_t1","year":2019,"discNo":1,"trackNo":2,"duration":215000,"isCue":true,"createdAt":1767225600,"accessStatus":0,"isFavorite":true,"newField":{},"album":{"guid":"a1","name":"晨光"},"artists":[{"name":"林一"},{"name":"Ada Reed"}],"audioSpec":{"format":"cue","codec":"flac","bitrate":911000}}"#
        let item = AudioItem(fnos: try JSONDecoder().decode(FnosTrack.self, from: Data(json.utf8)))
        XCTAssertEqual(item.name, "海风")
        XCTAssertEqual(item.artistLine, "林一, Ada Reed")
        XCTAssertEqual(item.duration, 215)
        XCTAssertEqual(item.qualityTag, "flac 911k")
        XCTAssertEqual(item.dateCreated?.timeIntervalSince1970, 1_767_225_600, "Seconds are recognised")
        XCTAssertEqual(item.userData?.isFavorite, true)
        // Saved and read again, as in a queue snapshot.
        let saved = try SnapshotDateCoding.makeDecoder().decode(AudioItem.self, from: SnapshotDateCoding.makeEncoder().encode(item))
        XCTAssertEqual(saved.isCue, true)
        XCTAssertEqual(saved.albumId, "a1")
    }

    func testStreamsFollowQualityAndWhatTheDeviceDecodes() throws {
        func track(_ format: String, cue: Bool = false) throws -> AudioItem {
            let json = #"{"guid":"t1","isCue":\#(cue),"audioSpec":{"format":"\#(format)","codec":"\#(format)"}}"#
            return AudioItem(fnos: try JSONDecoder().decode(FnosTrack.self, from: Data(json.utf8)))
        }
        func order(_ item: AudioItem, _ bitrate: Int?) -> [String] {
            FnosClient().playbackURLCandidates(
                for: item, session: session, playSessionId: "play", transcodeBitrate: bitrate, localServerURL: nil
            ).map { $0.transcode.map { "\($0.codec) \($0.kbps)" } ?? $0.url.lastPathComponent }
        }
        XCTAssertEqual(order(try track("flac"), nil), ["stream", "flac 320"])
        XCTAssertEqual(order(try track("flac"), 192_000), ["flac 192", "stream"])
        XCTAssertEqual(order(try track("ape"), nil), ["flac 320", "stream"])
        XCTAssertEqual(order(try track("flac", cue: true), nil), ["flac 320"], "The whole disc's file isn't the song")
    }

    func testTheCookieStaysWithItsServer() throws {
        let stream = try XCTUnwrap(FnosClient().originalAudioStreamURL(
            for: AudioItem(fnos: try JSONDecoder().decode(FnosTrack.self, from: Data(#"{"guid":"t1"}"#.utf8))), session: session
        ))
        XCTAssertEqual(stream.request.value(forHTTPHeaderField: "Cookie"), "music-token=to%2Bken%2F%3D")
        let cookies = try XCTUnwrap(stream.avAssetOptions?[AVURLAssetHTTPCookiesKey] as? [HTTPCookie])
        XCTAssertEqual(cookies.map(\.domain), ["nas.local"])

        let elsewhere = SameServerCookies.redirected(
            withCookie("https://drive.example.com/song.mp3"), from: URL(string: "http://nas.local:5666/music/api/v1/track/stream")
        )
        XCTAssertNil(elsewhere.value(forHTTPHeaderField: "Cookie"))
        let sameServer = SameServerCookies.redirected(
            withCookie("http://nas.local:5666/proxy/song.mp3"), from: URL(string: "http://nas.local:5666/music/api/v1/track/stream")
        )
        XCTAssertNotNil(sameServer.value(forHTTPHeaderField: "Cookie"))
    }

    private func withCookie(_ url: String) -> URLRequest {
        var request = URLRequest(url: URL(string: url)!)
        request.setValue("music-token=x", forHTTPHeaderField: "Cookie")
        return request
    }

    private let session = ServerSession(
        serverURL: URL(string: "http://nas.local:5666/")!, userId: "me", username: "demo", accessToken: "to+ken/=", kind: .fnos
    )

    // MARK: Against a server

    private struct ServerState: Decodable {
        struct Transcode: Decodable { let guid: String; let codec: String }
        let plays: [String]
        let quits: [String]
        let transcodes: [Transcode]
        let activeTranscodes: [String]
        let badSignatures: [String]
        let leakedCookies: Int
        let leakedLogins: Int
        let favorites: [String]
    }

    private func server() throws -> URL {
        guard let address = ProcessInfo.processInfo.environment["PRIVSONG_TEST_SERVER"], let url = URL(string: address) else {
            throw XCTSkip("PRIVSONG_TEST_SERVER isn't set")
        }
        return url
    }

    private func state(_ server: URL) async throws -> ServerState {
        let (data, _) = try await URLSession.shared.data(from: server.appending(path: "__mock__/state"))
        return try JSONDecoder().decode(ServerState.self, from: data)
    }

    private func signIn(_ kind: ServerKind, _ server: URL) async throws -> (MusicClient, ServerSession) {
        _ = try await URLSession.shared.data(from: server.appending(path: "__mock__/reset"))
        let client = MusicClient()
        await client.invalidateCachedLibraryViews()
        // The server has forgotten the last test's transcodes, and the app is to as well.
        _ = await FnosState.shared.endAll()
        return (client, try await client.authenticate(kind: kind, server: server.absoluteString, username: "demo", password: "demo-pass"))
    }

    func testAWrongPasswordIsNotAnExpiredSession() async throws {
        let server = try server()
        do {
            _ = try await MusicClient().authenticate(kind: .fnos, server: server.absoluteString, username: "demo", password: "wrong")
            XCTFail("Signed in")
        } catch ServerError.invalidCredentials {}
    }

    func testAPasswordFollowsNoRedirect() async throws {
        let server = try server()
        _ = try await signIn(.fnos, server)
        do {
            _ = try await MusicClient().authenticate(kind: .fnos, server: server.absoluteString, username: "moved", password: "demo-pass")
            XCTFail("Signed in")
        } catch ServerError.server(statusCode: let status) {
            XCTAssertEqual(status, 307)
        }
        let seen = try await state(server)
        XCTAssertEqual(seen.leakedLogins, 0)
    }

    func testSigningOutEndsTheLogin() async throws {
        let (client, session) = try await signIn(.fnos, try server())
        let before = await client.isSessionAuthorized(session)
        XCTAssertEqual(before, true)
        await client.signOut(session)
        let after = await client.isSessionAuthorized(session)
        XCTAssertEqual(after, false)
    }

    func testLibraryPlaylistsAndFavoritesOnBothKindsOfServer() async throws {
        let server = try server()
        for kind in ServerKind.allCases {
            let (client, session) = try await signIn(kind, server)
            let songs = try await client.fetchSongs(session: session)
            let episodes = try await client.fetchAudiobookEpisodes(session: session)
            XCTAssertGreaterThan(songs.count, 30)
            XCTAssertEqual(episodes.count, 3)
            XCTAssertTrue(Set(songs.map(\.id)).isDisjoint(with: episodes.map(\.id)))
            let home = try await client.fetchInitialHomeContent(session: session)
            XCTAssertEqual(home.playlists?.count, 2)
            XCTAssertFalse(home.recentlyAddedSongs?.isEmpty ?? true)

            let picked = ["海风", "Lift"].compactMap { name in songs.first { $0.name == name } }
            let made = try await client.createPlaylist(name: "测试歌单", songs: picked, resumingId: nil, session: session)
            XCTAssertEqual(made.songs.map(\.id), picked.map(\.id))
            try await client.renamePlaylist(playlistId: made.id, name: "改名", session: session)
            try await client.replacePlaylistSongs(playlistId: made.id, songs: [picked[1]], session: session)
            let kept = try await client.fetchPlaylistSongs(playlistId: made.id, session: session)
            XCTAssertEqual(kept.map(\.name), ["Lift"])
            try await client.addPlaylistSongs(playlistId: made.id, songs: [picked[0]], session: session)
            let grown = try await client.fetchPlaylistSongs(playlistId: made.id, session: session)
            XCTAssertEqual(Set(grown.map(\.name)), ["Lift", "海风"])
            let names = try await client.fetchPlaylistSummaries(session: session).map(\.name)
            XCTAssertTrue(names.contains("改名"))
            try await client.deletePlaylist(playlistId: made.id, session: session)

            try await client.setFavorite(itemId: picked[0].id, isFavorite: false, session: session)
            let favorites = try await client.fetchFavoriteSongs(session: session)
            XCTAssertEqual(Set(favorites.map(\.name)), ["Lift", "霓虹"])
            let found = try await client.searchSongs(session: session, searchTerm: "C++", limit: 10)
            XCTAssertEqual(found.map(\.name), ["C++ Blues"])
            let folders = try await client.fetchMusicFolders(session: session)
            XCTAssertFalse(folders.isEmpty)
            let inFolder = try await client.fetchFolderSongs(folderId: folders[0].id, session: session)
            XCTAssertFalse(inFolder.isEmpty)
        }
        let seen = try await state(server)
        XCTAssertEqual(seen.badSignatures, [])
    }

    func testFoldersAndSongsWhoseFileIsGone() async throws {
        let (client, session) = try await signIn(.fnos, try server())
        let supportsFolders = await client.supportsFolders(session: session)
        XCTAssertEqual(supportsFolders, true)
        let songs = try await client.fetchSongs(session: session)
        let folders = try await client.fetchMusicFolders(session: session)
        XCTAssertEqual(folders.first?.name, "音乐", "The library's own folder comes first")
        XCTAssertTrue(folders.contains { $0.name == "林一" })
        let everything = try await client.fetchFolderSongs(folderId: folders[0].id, session: session)
        XCTAssertEqual(Set(everything.map(\.id)), Set(songs.map(\.id)))

        let playlists = try await client.fetchPlaylistSummaries(session: session)
        let quiet = try XCTUnwrap(playlists.first { $0.name == "安静" })
        let listed = try await client.fetchPlaylistSongs(playlistId: quiet.id, session: session)
        XCTAssertEqual(listed.map(\.name), ["雪", "丢失的歌", "Hiss"])
        XCTAssertEqual(listed.map { $0.isMissing == true }, [false, true, false])
        XCTAssertEqual(listed[1].statusTags, ["文件不可用"])
        // The queue goes without it, wherever playing begins.
        func start(_ index: Int) -> [String]? {
            PlaybackQueue.playable(listed, from: listed[index], at: index).map { [$0.song.name, "\($0.index ?? -1)"] + $0.songs.map(\.name) }
        }
        XCTAssertEqual(start(0), ["雪", "0", "雪", "Hiss"])
        XCTAssertEqual(start(1), ["Hiss", "1", "雪", "Hiss"])
        XCTAssertEqual(start(2), ["Hiss", "1", "雪", "Hiss"])
        XCTAssertNil(PlaybackQueue.playable([listed[1]], from: listed[1], at: nil))
    }

    func testALongPauseLetsGoOfTheTranscode() async throws {
        let server = try server()
        let (client, session) = try await signIn(.fnos, server)
        let songs = try await client.fetchSongs(session: session)
        let song = try XCTUnwrap(songs.first { $0.name == "母带" })
        let player = PlayerController()
        player.longPause = 1
        player.play(song: song, in: [song], session: session)
        try await wait("the transcode plays") { player.isPlaying && player.precisePlaybackTime > 1.5 }
        player.pause()
        try await wait("the stream is let go of") { player.activeItem == nil }
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline, try await !state(server).activeTranscodes.isEmpty { try await Task.sleep(for: .milliseconds(200)) }
        let paused = try await state(server)
        XCTAssertEqual(paused.activeTranscodes, [])
        XCTAssertGreaterThan(player.elapsed, 1.4, "It stays where it was paused")
        player.seek(toSeconds: 6)
        player.resume()
        try await wait("it goes on from there") { player.isPlaying && player.precisePlaybackTime > 7 }
        XCTAssertLessThan(player.precisePlaybackTime, 12)
        let resumed = try await state(server)
        // More than once more, should the network settling have it reconnect.
        XCTAssertGreaterThan(resumed.transcodes.count, paused.transcodes.count, "Asked for again")
        XCTAssertEqual(resumed.activeTranscodes, [song.id])
        player.pause()
    }

    func testPlaysOriginalsTranscodesAndRedirects() async throws {
        let server = try server()
        let (client, session) = try await signIn(.fnos, server)
        let songs = try await client.fetchSongs(session: session)
        let player = PlayerController()
        player.setPlaybackQualityPreferences(PlaybackQualityPreferences(
            cellularQuality: .lossless, wifiQuality: .lossless, localNetworkQuality: .lossless
        ))
        // A file as it is, a track of a disc and a format nothing decodes (both transcoded), and a
        // file on a cloud drive.
        let titles = ["出发", "现场 第一首", "母带", "云端"]
        let picked = titles.compactMap { title in songs.first { $0.name == title } }
        XCTAssertEqual(picked.count, titles.count)
        for song in picked {
            player.play(song: song, in: [song], session: session)
            try await wait("\(song.name) plays") { player.currentSong?.id == song.id && player.isPlaying && player.precisePlaybackTime > 1.5 }
        }
        // 上一首 changes song however far in it is; before the first song there is none.
        player.play(song: picked[3], in: [picked[0], picked[3]], session: session)
        try await wait("the second song is well under way") { player.currentSong?.id == picked[3].id && player.elapsed > 3.5 }
        player.previous()
        try await wait("the first song plays") { player.currentSong?.id == picked[0].id && player.isPlaying && player.elapsed > 3.5 }
        player.previous()
        try await wait("the first song starts over") { player.currentSong?.id == picked[0].id && player.elapsed < 3 }

        player.play(song: picked[0], in: [picked[0]], session: session)
        player.loadLyricsIfNeeded(for: picked[0])
        try await wait("the lyrics come") { player.lyrics.count == 4 }
        XCTAssertEqual(player.lyrics[1].time ?? 0, 4.5, accuracy: 0.01, "The server's offset is applied")
        player.seek(toSeconds: 12)
        try await wait("the seek lands") { player.precisePlaybackTime > 12 }
        player.pause()

        let transcoded = [picked[1].id, picked[2].id]
        let deadline = Date().addingTimeInterval(15)
        var seen = try await state(server)
        while Date() < deadline, !Set(seen.quits).isSuperset(of: transcoded) || !Set(seen.plays).isSuperset(of: picked.map(\.id)) {
            try await Task.sleep(for: .milliseconds(300))
            seen = try await state(server)
        }
        XCTAssertEqual(seen.transcodes.map(\.guid), transcoded)
        XCTAssertTrue(Set(seen.quits).isSuperset(of: transcoded), "Finished transcodes are let go")
        XCTAssertTrue(Set(seen.plays).isSuperset(of: picked.map(\.id)), "Every play is reported")
        XCTAssertEqual(seen.leakedCookies, 0, "The cloud drive never sees the token")
        XCTAssertEqual(seen.badSignatures, [])
    }

    private func wait(_ what: String, timeout: TimeInterval = 40, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("Waited \(timeout) s until \(what)") }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
