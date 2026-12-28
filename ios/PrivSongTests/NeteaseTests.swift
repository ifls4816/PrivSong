import Foundation
import os
import XCTest
@testable import PrivSong

/// Reference values were computed outside the app from NeteaseCloudMusicApi 4.34.1's
/// util/crypto.js algorithm (Node's crypto for AES/MD5, big-integer math for RSA).
final class NeteaseTests: XCTestCase {
    private let weapiText = #"{"ids":"[1974443814]","level":"standard","encodeType":"mp3","trialMode":35,"e_r":false,"csrf_token":"abc"}"#

    func testWeapiMatchesReferenceVector() throws {
        let payload = try NeteaseCrypto.weapi(weapiText, secretKey: "0123456789abcdef")
        XCTAssertEqual(
            payload.params,
            "SSrIwPnvFDrclHHL+teoDmlIVPBBetbQ4pE5wAEvRVSsi7euemc8/nqbANAynnpaNU1qfX2KjdVFduKrSnkk9cwmjJI3rivbNhp9glw9j2jJFuWiV/11VYsoCEWDI2Dcz3MZ6MC0yEYQw4JpOl8vYsJfNO+/8A4JRoh0wlPKmT0iLbZsJLHqYHwyzAApwzooH266acKzmdk8EQJsKG2oDQ=="
        )
        XCTAssertEqual(
            payload.encSecKey,
            "35701388baf89fed412e11269b9c76625d095ecaf17f03fa018abe19ea2d38b949debf242ee39a71ca1f6cda71b1b86a45aa909ee27f7e78e267d34e732f0de948206c3340a788d0003372183e2f753c1f78b66ac23d134ac1fc9b993156520ea826b8aa89a962d4491b4b8d7e08738e1da9b07aa39bf4a7ef0b1c210728cd52"
        )
    }

    /// The widely published encSecKey for this secret key, as an independent check on the RSA step.
    func testWeapiKeyMatchesPublishedConstant() throws {
        let payload = try NeteaseCrypto.weapi("{}", secretKey: "a8LWv2uAtXjzSfkQ")
        XCTAssertEqual(
            payload.encSecKey,
            "2d48fd9fb8e58bc9c1f14a7bda1b8e49a3520a67a2300a1f73766caee29f2411c5350bceb15ed196ca963d6a6d0b61f3734f0a0f4a172ad853f16dd06018bc5ca8fb640eaa8decd1cd41f66e166cea7a3023bd63960e656ec97751cfc7ce08d943928e9db9b35400ff3d138bda1ab511a06fbee75585191cabe0e6e63f7350d6"
        )
    }

    func testWeapiEncodesTextAsUTF8() throws {
        let payload = try NeteaseCrypto.weapi(#"{"keywords":"晴天","e_r":false,"csrf_token":""}"#, secretKey: "0123456789abcdef")
        XCTAssertEqual(
            payload.params,
            "1jdENuvlwTq/zLehc+Lm/z8lgjJttJCr3xml9+Yuc/zN1903IWwOd8T66CGOSPvkhBapNVBUgOiNji4uWgOhBZthEU0eriyv9XmTSDaKxhhzHglVf52SI/SNUZVvlO1c"
        )
    }

    func testRandomSecretKeysAreSixteenBase62Characters() throws {
        let key = NeteaseCrypto.randomSecretKey()
        XCTAssertEqual(key.count, 16)
        XCTAssertTrue(key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) })
        XCTAssertEqual(try NeteaseCrypto.weapi("{}", secretKey: key).encSecKey.count, 256)
    }

    func testEapiMatchesReferenceVector() throws {
        let text = #"{"type":3,"e_r":false,"header":{"os":"pc","appver":"3.1.17.204416"}}"#
        let path = "/api/login/qrcode/unikey"
        XCTAssertEqual(
            NeteaseCrypto.md5Hex("nobody\(path)use\(text)md5forencrypt"),
            "555ba61847912bf56e2872c4a5a56ace"
        )
        XCTAssertEqual(
            try NeteaseCrypto.eapi(path: path, text: text),
            "1CA81A97B7BAEB099F29A9B99A25CD6E58E7BA5B35F25231033065C776830C0ACD212933C9432002B586ED0F458155F6B6F5729A107EC7833927084215B21EAFE57C859A1118A73A46DD97F4AAF9887DA706B04D708346EAB34D2187BD3E8C9DCAD1BCB696E0A276F908384F43CDF64642B961248E58411A76DAC9B6A370BACD380DD314993B6601E592110401C38A7D751DE8A0B2EC272FF09D43547A3E9BF6"
        )
    }

    func testWeapiRequestShape() throws {
        let request = try NeteaseClient.makeRequest(
            path: "/api/song/enhance/player/url/v1",
            params: ["ids": "[1]", "trialMode": 35],
            crypto: .weapi,
            context: context(cookies: ["MUSIC_U": "secret+value", "__csrf": "csrf123"])
        )
        XCTAssertEqual(request.url?.absoluteString, "https://music.163.com/weapi/song/enhance/player/url/v1")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), "https://music.163.com")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")

        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        let fields = formFields(body)
        XCTAssertEqual(Set(fields.keys), ["params", "encSecKey"])
        XCTAssertEqual(fields["encSecKey"]?.count, 256)
        // Base64's "+", "/" and "=" must be percent-encoded in the form body.
        XCTAssertFalse(body.contains("+"))
        XCTAssertFalse(body.contains("/"))

        let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
        XCTAssertTrue(cookie.contains("MUSIC_U=secret%2Bvalue"))
        XCTAssertTrue(cookie.contains("os=pc"))
        XCTAssertTrue(cookie.contains("__remember_me=true"))
        XCTAssertTrue(cookie.contains("deviceId=DEVICE"))
    }

    func testEapiRequestShape() throws {
        let now = Date(timeIntervalSince1970: 1_764_460_800)
        let context = context(cookies: ["MUSIC_U": "token", "__csrf": "csrf123"])
        let request = try NeteaseClient.makeRequest(
            path: "/api/login/qrcode/unikey",
            params: ["type": 3],
            crypto: .eapi,
            context: context,
            now: now
        )
        XCTAssertEqual(request.url?.absoluteString, "https://interfacepc.music.163.com/eapi/login/qrcode/unikey")
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        XCTAssertTrue(body.hasPrefix("params="))
        let params = String(body.dropFirst("params=".count))
        XCTAssertFalse(params.isEmpty)
        XCTAssertTrue(params.allSatisfy { $0.isHexDigit && !$0.isLowercase })

        let header = NeteaseClient.eapiHeader(context, now: now)
        XCTAssertEqual(header["buildver"], "1764460800")
        XCTAssertEqual(header["MUSIC_U"], "token")
        XCTAssertEqual(header["__csrf"], "csrf123")
        XCTAssertEqual(header["os"], "pc")
        XCTAssertTrue(header["requestId"]?.hasPrefix("1764460800000_") == true)
    }

    func testFormAndCookieEncodingMatchJavaScript() {
        XCTAssertEqual(NeteaseClient.formEncode("a+b/c=d e"), "a%2Bb%2Fc%3Dd+e")
        XCTAssertEqual(NeteaseClient.uriComponentEncode("a b,c;!*'()~"), "a%20b%2Cc%3B!*'()~")
    }

    func testPlaybackClassification() throws {
        XCTAssertEqual(classify(#"{"id":1,"url":"https://m701.music.126.net/a.mp3","code":200,"time":200000}"#).kind, .full)
        // A full song granted only for this entry point (e.g. daily VIP tracks) plays like any other.
        XCTAssertEqual(
            classify(#"{"id":1,"url":"http://m801.music.126.net/a.mp3","code":200,"time":200000,"freeTrialPrivilege":{"userConsumable":true,"resConsumable":true}}"#).kind,
            .full
        )
        XCTAssertEqual(
            classify(#"{"id":1,"url":"https://m701.music.126.net/a.mp3","code":200,"time":30000,"freeTrialInfo":{"start":40,"end":70}}"#).kind,
            .trial
        )
        // Over 5 s shorter than the song without freeTrialInfo still counts as a clip.
        let shortened = classify(#"{"id":1,"url":"https://m701.music.126.net/a.mp3","code":200,"time":190000}"#)
        XCTAssertEqual(shortened.kind, .trial)
        XCTAssertEqual(shortened.duration, 190)
        XCTAssertEqual(classify(#"{"id":1,"url":null,"code":404}"#).kind, .unavailable)
        XCTAssertEqual(classify(#"{"id":1,"url":"https://m701.music.126.net/a.mp3","code":404}"#).kind, .unavailable)
        XCTAssertEqual(classify(#"{"id":1,"url":"https://evil.example.com/a.mp3","code":200}"#).kind, .unavailable)
        XCTAssertEqual(classify(#"{"id":1,"url":"https://m701.music.126.net:8443/a.mp3","code":200}"#).kind, .unavailable)
        XCTAssertEqual(classify(#"{"id":1,"url":"ftp://m701.music.126.net/a.mp3","code":200}"#).kind, .unavailable)
        XCTAssertEqual(NeteasePlayback.classify(nil, songDurationMs: 1).kind, .unavailable)
    }

    func testSongDecodingHandlesCurrentAndLegacyFormats() throws {
        let current = try decodeSong(#"{"id":1974443814,"name":" 晴天 ","ar":[{"name":"周杰伦"},{"name":null}],"al":{"name":"叶惠美","picUrl":"https://p1.music.126.net/x.jpg"},"dt":269000,"fee":1}"#)
        let item = AudioItem(netease: current, source: .daily)
        XCTAssertEqual(item.id, "netease:1974443814")
        XCTAssertEqual(item.name, "晴天")
        XCTAssertEqual(item.artists, ["周杰伦"])
        XCTAssertEqual(item.album, "叶惠美")
        XCTAssertEqual(item.duration, 269)
        XCTAssertEqual(item.audioInfoTags, ["VIP"])
        XCTAssertEqual(item.netease?.source, .daily)
        XCTAssertEqual(item.netease?.artworkURL(size: 160)?.url.absoluteString, "https://p1.music.126.net/x.jpg?param=160y160")

        // Older responses use the old field names, with the ID as a string here.
        let legacy = try decodeSong(#"{"id":"33894312","name":"情非得已","artists":[{"name":"庾澄庆"}],"album":{"name":"","picUrl":"http://p2.music.126.net/y.jpg"},"duration":267000,"privilege":{"fee":8}}"#)
        let legacyItem = AudioItem(netease: legacy, source: .radar)
        XCTAssertEqual(legacyItem.id, "netease:33894312")
        XCTAssertEqual(legacyItem.artistLine, "庾澄庆")
        XCTAssertNil(legacyItem.album)
        XCTAssertEqual(legacyItem.duration, 267)
        XCTAssertEqual(legacyItem.audioInfoTags, [])

        XCTAssertThrowsError(try decodeSong(#"{"name":"no id"}"#))
    }

    func testSongTagShowsStreamBitrateBeforeVIP() throws {
        XCTAssertEqual(NeteaseStreamLevel.preferred, .exhigh)

        let vip = try decodeSong(#"{"id":1,"name":"s","fee":1,"l":{"br":128000},"m":{"br":192000},"h":{"br":320000}}"#)
        XCTAssertEqual(AudioItem(netease: vip, source: .daily).audioInfoTags, ["mp3 320k", "VIP"])

        // Songs kept only at lower bitrates are streamed at their best one.
        let noHigh = try decodeSong(#"{"id":2,"name":"s","fee":8,"l":{"br":128000},"m":{"br":192000},"h":null}"#)
        XCTAssertEqual(AudioItem(netease: noHigh, source: .likes).audioInfoTags, ["mp3 192k"])
        let old = try decodeSong(#"{"id":3,"name":"s","l":{"br":96000}}"#)
        XCTAssertEqual(AudioItem(netease: old, source: .likes).audioInfoTags, ["mp3 96k"])
        let unknown = try decodeSong(#"{"id":4,"name":"s","fee":1}"#)
        XCTAssertEqual(AudioItem(netease: unknown, source: .likes).audioInfoTags, ["VIP"])

        // Moving the song to another entry point keeps its tag.
        let moved = AudioItem(netease: vip, source: .daily).withNeteaseSource(.likes)
        XCTAssertEqual(moved.audioInfoTags, ["mp3 320k", "VIP"])
    }

    func testVIPLikesPlayFromTheLibraryOrAreUnavailable() throws {
        let library = try [
            #"{"Id":"a1","Name":"晴天","Type":"Audio","Artists":["周杰伦"]}"#,
            #"{"Id":"a2","Name":"七里香","Type":"Audio","Artists":["周杰伦/费玉清"]}"#,
            #"{"Id":"a3","Name":"稻香","Type":"Audio","Artists":["别的歌手"]}"#,
            #"{"Id":"a4","Name":"Hello World","Type":"Audio","AlbumArtist":"Adele"}"#,
            #"{"Id":"a5","Name":"說好的幸福呢","Type":"Audio","Artists":["周杰倫"]}"#,
            #"{"Id":"a6","Name":"Hello","Type":"Audio","Artists":["Adele"]}"#
        ].map { try JSONDecoder().decode(AudioItem.self, from: Data($0.utf8)) }
        let likes = try [
            #"{"id":1,"name":"晴天","ar":[{"name":"周杰伦"}],"fee":1}"#,
            #"{"id":2,"name":"七里香 (Live)","ar":[{"name":"周杰伦"}],"fee":1}"#,
            #"{"id":3,"name":"稻香","ar":[{"name":"周杰伦"}],"fee":1}"#,
            #"{"id":4,"name":"免费歌","ar":[{"name":"某人"}],"fee":8}"#,
            #"{"id":5,"name":"ＨＥＬＬＯ ｗｏｒｌｄ!","ar":[{"name":"ADELE"}],"fee":1}"#,
            #"{"id":6,"name":"晴天","ar":[{"name":"周杰伦"}],"fee":1}"#,
            #"{"id":7,"name":"说好的幸福呢","ar":[{"name":"周杰伦"}],"fee":1}"#,
            #"{"id":8,"name":"Hello","ar":[{"name":"Lionel Richie"}],"fee":1}"#
        ].map { AudioItem(netease: try decodeSong($0), source: .likes) }

        let matcher = NeteaseLibraryMatcher(library: library)
        let list = matcher.resolve(likes)
        // The second 晴天 maps to the library song already listed. The library's Traditional 說好的幸福呢
        // matches the Simplified one; the same title by another artist doesn't.
        XCTAssertEqual(list.songs.map(\.id), ["a1", "a2", "netease:3", "netease:4", "a4", "a5", "netease:8"])
        XCTAssertEqual(list.unavailableIds, ["netease:3", "netease:8"])
        XCTAssertEqual(list.libraryIds, ["a1", "a2", "a4", "a5"])
        XCTAssertEqual(list.playableSongs.map(\.id), ["a1", "a2", "netease:4", "a4", "a5"])

        // A library song deleted from the server leaves its NetEase song unavailable.
        let afterDelete = matcher.resolve(Array(likes.prefix(1)), excluding: ["a1"])
        XCTAssertEqual(afterDelete.songs.map(\.id), ["netease:1"])
        XCTAssertEqual(afterDelete.unavailableIds, ["netease:1"])
        XCTAssertEqual(afterDelete.libraryIds, [])

        XCTAssertEqual(NeteaseSongList(songs: likes).playableSongs.count, likes.count)
    }

    func testLibraryMatchKeysFoldTitlesAndArtists() {
        XCTAssertEqual(NeteaseLibraryMatcher.key("說好的幸福呢"), NeteaseLibraryMatcher.key("说好的幸福呢"))
        XCTAssertEqual(NeteaseLibraryMatcher.key("ＨＥＬＬＯ ｗｏｒｌｄ!"), "helloworld")
        XCTAssertEqual(NeteaseLibraryMatcher.withoutBrackets("七里香 (Live)【伴奏】"), "七里香 ")
        XCTAssertEqual(NeteaseLibraryMatcher.withoutBrackets("Intro (unfinished"), "Intro (unfinished")
        XCTAssertEqual(NeteaseLibraryMatcher.artistKeys(["周杰倫/費玉清"]), ["周杰伦费玉清", "周杰伦", "费玉清"])
    }

    func testSongListDropsDuplicatesAndKeepsOrder() throws {
        let songs = try [3, 1, 3, 2].map { try decodeSong("{\"id\":\($0),\"name\":\"s\($0)\"}") }
        XCTAssertEqual(NeteaseStore.songList(songs, source: .radar).map(\.id), ["netease:3", "netease:1", "netease:2"])
    }

    func testPlaylistDetailSkipsBrokenTracks() throws {
        let json = #"{"code":200,"playlist":{"tracks":[{"id":5,"name":"ok"},{"name":"broken"}],"trackIds":[{"id":5},{"id":6}]},"privileges":[{"id":5,"st":0,"pl":128000}]}"#
        let detail = try JSONDecoder().decode(NeteasePlaylistDetail.self, from: Data(json.utf8))
        XCTAssertEqual(detail.tracks?.map(\.id), [5])
        XCTAssertEqual(detail.trackIds, [5, 6])
    }

    func testNeteaseItemSurvivesQueueSnapshotRoundTrip() throws {
        let song = try decodeSong(#"{"id":42,"name":"Song","ar":[{"name":"Artist"}],"al":{"name":"Album","picUrl":"https://p1.music.126.net/c.jpg"},"dt":180000,"fee":1}"#)
        let item = AudioItem(netease: song, source: .radar)
        let data = try JSONEncoder().encode([item])
        let restored = try JSONDecoder().decode([AudioItem].self, from: data)
        XCTAssertEqual(restored, [item])
        XCTAssertEqual(restored.first?.netease?.source, .radar)
        for source in NeteaseSource.allCases {
            XCTAssertEqual(try JSONDecoder().decode(NeteaseSource.self, from: JSONEncoder().encode(source)), source)
        }

        // Emby items don't carry the field.
        let emby = try JSONDecoder().decode(AudioItem.self, from: Data(#"{"Id":"abc","Name":"Emby","Type":"Audio"}"#.utf8))
        XCTAssertNil(emby.netease)

        let moved = item.withNeteaseSource(.likes)
        XCTAssertEqual(moved.id, item.id)
        XCTAssertEqual(moved.netease?.source, .likes)
        XCTAssertEqual(NeteaseSource.likes.trialMode, 43)
    }

    func testBeijingDayUsesChinaTime() {
        // 2025-11-29 16:30 UTC is already 2025-11-30 in Beijing.
        XCTAssertEqual(NeteaseStore.beijingDay(Date(timeIntervalSince1970: 1_764_433_800)), "2025-11-30")
    }

    func testDailyListChangesAtSixInBeijing() {
        let halfPastMidnight = Date(timeIntervalSince1970: 1_764_433_800) // 2025-11-30 00:30 Beijing
        let beforeSix = halfPastMidnight.addingTimeInterval(5.5 * 3600 - 1) // 05:59:59
        let six = halfPastMidnight.addingTimeInterval(5.5 * 3600) // 06:00:00

        XCTAssertEqual(NeteaseStore.refreshPeriod(for: .daily, at: halfPastMidnight), "2025-11-29")
        XCTAssertEqual(NeteaseStore.refreshPeriod(for: .daily, at: beforeSix), "2025-11-29")
        XCTAssertEqual(NeteaseStore.refreshPeriod(for: .daily, at: six), "2025-11-30")

        // 私人雷达's update time isn't published: it's checked after midnight and again at six.
        let lateEvening = halfPastMidnight.addingTimeInterval(-2 * 3600) // 2025-11-29 22:30
        XCTAssertEqual(NeteaseStore.refreshPeriod(for: .radar, at: lateEvening), "2025-11-29 06:00")
        XCTAssertEqual(NeteaseStore.refreshPeriod(for: .radar, at: halfPastMidnight), "2025-11-30 00:00")
        XCTAssertEqual(NeteaseStore.refreshPeriod(for: .radar, at: six), "2025-11-30 06:00")

        XCTAssertNil(NeteaseStore.refreshPeriod(for: .likes, at: six))
    }

    // MARK: Store

    @MainActor
    func testRefusedLikeUndoesOnlyItsOwnSong() async throws {
        let fixture = StoreFixture { request in
            switch request.path {
            case accountPath: return accountReply(request)
            case playlistsPath: return playlistsReply(request)
            case playlistDetailPath: return likesReply([songJSON(1), songJSON(2)])
            case likePath:
                // The first like is refused when the test says so, the second accepted, the rest refused.
                switch request.index {
                case 0: return .json(["code": 512, "message": "refused"], gate: "refuse")
                case 1: return .json(["code": 200])
                default: return .json(["code": 512, "message": "refused"])
                }
            default: return .json(["code": 404])
            }
        }
        defer { fixture.tearDown() }
        let store = fixture.store
        await store.refresh(.likes)
        XCTAssertEqual(likedIds(store), ["netease:1", "netease:2"])

        let refusedSong = try neteaseSong(3)
        let likedSong = try neteaseSong(4)
        let refused = Task { await store.toggleLike(refusedSong) }
        try await waitUntil { MockNeteaseProtocol.requests(to: likePath).count == 1 }
        XCTAssertEqual(likedIds(store), ["netease:3", "netease:1", "netease:2"])
        let accepted = await store.toggleLike(likedSong)
        XCTAssertNil(accepted)
        MockNeteaseProtocol.release("refuse")
        let refusal = await refused.value
        XCTAssertNotNil(refusal)

        // The like made meanwhile stays.
        XCTAssertEqual(likedIds(store), ["netease:4", "netease:1", "netease:2"])
        XCTAssertEqual(store.likedSongIds, ["4", "1", "2"])
        XCTAssertFalse(store.isLiked(refusedSong))
        XCTAssertTrue(store.isLiked(likedSong))

        // A refused unlike puts the song back where it was.
        let unliked = try XCTUnwrap(store.state(for: .likes).songs.first { $0.id == "netease:1" })
        let unlikeRefusal = await store.toggleLike(unliked)
        XCTAssertNotNil(unlikeRefusal)
        XCTAssertEqual(likedIds(store), ["netease:4", "netease:1", "netease:2"])
        XCTAssertTrue(store.isLiked(unliked))
    }

    @MainActor
    func testLikesMadeWhileTheListLoadsOutliveIt() async throws {
        let fixture = StoreFixture { request in
            switch request.path {
            case accountPath: return accountReply(request)
            case playlistsPath: return playlistsReply(request)
            case playlistDetailPath: return likesReply([songJSON(1), songJSON(2)], gate: "list")
            case likePath: return request.index == 0 ? .json(["code": 512], gate: "refuse") : .json(["code": 200])
            default: return .json(["code": 404])
            }
        }
        defer { fixture.tearDown() }
        let store = fixture.store
        let refusedSong = try neteaseSong(3)
        let likedSong = try neteaseSong(4)

        let loading = Task { await store.refresh(.likes) }
        try await waitUntil { MockNeteaseProtocol.requests(to: playlistDetailPath).count == 1 }
        let refused = Task { await store.toggleLike(refusedSong) }
        try await waitUntil { MockNeteaseProtocol.requests(to: likePath).count == 1 }
        let accepted = await store.toggleLike(likedSong)
        XCTAssertNil(accepted)
        // Before the liked IDs load, the hearts follow the likes made here.
        XCTAssertTrue(store.isLiked(refusedSong))
        XCTAssertTrue(store.isLiked(likedSong))

        // The list NetEase sends predates both likes.
        MockNeteaseProtocol.release("list")
        await loading.value
        XCTAssertEqual(likedIds(store), ["netease:4", "netease:3", "netease:1", "netease:2"])

        MockNeteaseProtocol.release("refuse")
        _ = await refused.value
        let state = store.state(for: .likes)
        XCTAssertTrue(state.hasLoaded)
        XCTAssertEqual(state.songs.map(\.id), ["netease:4", "netease:1", "netease:2"])
        XCTAssertEqual(store.likedSongIds, ["4", "1", "2"])
        XCTAssertFalse(store.isLiked(refusedSong))
        XCTAssertTrue(store.isLiked(likedSong))
    }

    @MainActor
    func testProfileOfThePreviousAccountIsDropped() async throws {
        let fixture = StoreFixture { request in
            switch request.path {
            case accountPath: return accountReply(request, gate: request.account == "a" ? "account-a" : nil)
            case loginCheckPath: return .json(["code": 803], headers: ["Set-Cookie": "MUSIC_U=b; Path=/"])
            case playlistsPath: return playlistsReply(request)
            case playlistDetailPath: return likesReply([songJSON(request.account == "b" ? 2 : 1)])
            default: return .json(["code": 404])
            }
        }
        defer { fixture.tearDown() }
        let store = fixture.store
        let old = Task { await store.refresh(.likes) }
        try await waitUntil { MockNeteaseProtocol.requests(to: accountPath).count == 1 }

        store.signOut()
        let status = try await store.checkLoginQRCode(loginCode)
        XCTAssertEqual(status, .signedIn)
        MockNeteaseProtocol.release("account-a")
        await old.value

        XCTAssertEqual(store.profile?.userId, 2)
        let saved = try XCTUnwrap(fixture.defaults.data(forKey: "NeteaseProfile"))
        XCTAssertEqual(try JSONDecoder().decode(NeteaseProfile.self, from: saved).userId, 2)
        XCTAssertTrue(store.state(for: .likes).songs.isEmpty)
    }

    @MainActor
    func testLikedPlaylistOfThePreviousAccountIsDropped() async throws {
        let fixture = StoreFixture { request in
            switch request.path {
            case accountPath: return accountReply(request)
            case loginCheckPath: return .json(["code": 803], headers: ["Set-Cookie": "MUSIC_U=b; Path=/"])
            case playlistsPath: return playlistsReply(request, gate: request.account == "a" ? "playlists-a" : nil)
            case playlistDetailPath: return likesReply([songJSON(request.account == "b" ? 2 : 1)])
            default: return .json(["code": 404])
            }
        }
        defer { fixture.tearDown() }
        let store = fixture.store
        let old = Task { await store.refresh(.likes) }
        try await waitUntil { MockNeteaseProtocol.requests(to: playlistsPath).count == 1 }

        store.signOut()
        _ = try await store.checkLoginQRCode(loginCode)
        MockNeteaseProtocol.release("playlists-a")
        await old.value
        XCTAssertTrue(store.state(for: .likes).songs.isEmpty)

        // The new account looks up its own 我喜欢的 playlist.
        await store.refresh(.likes)
        XCTAssertEqual(MockNeteaseProtocol.requests(to: playlistsPath).map(\.account), ["a", "b"])
        XCTAssertEqual(likedIds(store), ["netease:2"])
    }

    @MainActor
    func testVIPLikesPlayFromTheLibraryOnceMatched() async throws {
        let fixture = StoreFixture { request in
            switch request.path {
            case accountPath: return accountReply(request)
            case playlistsPath: return playlistsReply(request)
            case playlistDetailPath:
                return likesReply([songJSON(1, name: "說好的幸福呢", artist: "周杰倫", isVIP: true), songJSON(2)])
            default: return .json(["code": 404])
            }
        }
        defer { fixture.tearDown() }
        let store = fixture.store
        store.playsVIPLikesFromLibrary = true
        await store.refresh(.likes)
        // Until the library is matched, VIP songs can't be played.
        XCTAssertEqual(store.songList(for: .likes).unavailableIds, ["netease:1"])

        let library = [try librarySong(id: "a1", name: "说好的幸福呢", artist: "周杰伦")]
        store.updateLibrary(library, version: 1, deletedSongIds: [])
        try await waitUntil { store.songList(for: .likes).libraryIds == ["a1"] }
        XCTAssertEqual(store.songList(for: .likes).songs.map(\.id), ["a1", "netease:2"])
        XCTAssertEqual(store.songList(for: .likes).playableSongs.map(\.id), ["a1", "netease:2"])

        // A library song deleted from the server leaves its NetEase song unavailable right away.
        store.updateLibrary(library, version: 1, deletedSongIds: ["a1"])
        XCTAssertEqual(store.songList(for: .likes).unavailableIds, ["netease:1"])
        XCTAssertEqual(store.songList(for: .likes).playableSongs.map(\.id), ["netease:2"])

        // The matcher follows the library's version, not its items: a refresh that brought new
        // play counts only keeps the version and the matches.
        store.updateLibrary([], version: 1, deletedSongIds: [])
        XCTAssertEqual(store.songList(for: .likes).libraryIds, ["a1"])
        store.updateLibrary([], version: 2, deletedSongIds: [])
        XCTAssertEqual(store.songList(for: .likes).unavailableIds, ["netease:1"])

        // With the switch off, 我喜欢的 is shown as NetEase sent it.
        store.playsVIPLikesFromLibrary = false
        XCTAssertEqual(store.songList(for: .likes).songs.map(\.id), ["netease:1", "netease:2"])
        XCTAssertTrue(store.songList(for: .likes).unavailableIds.isEmpty)
    }

    /// An account reply without an account (risk control, a passing glitch) keeps the login and
    /// shows an error; only NetEase's own "not logged in" code signs out.
    @MainActor
    func testOnlyNotLoggedInCodesSignOut() async throws {
        let fixture = StoreFixture { request in
            switch request.path {
            case accountPath:
                return request.index == 0
                    ? .json(["code": 200, "account": NSNull(), "profile": NSNull()])
                    : .json(["code": 301])
            default: return .json(["code": 404])
            }
        }
        defer { fixture.tearDown() }
        let store = fixture.store

        await store.refresh(.likes)
        XCTAssertTrue(store.isSignedIn)
        XCTAssertEqual(store.state(for: .likes).errorMessage, NeteaseError.accountUnavailable.errorDescription)

        await store.loadProfile()
        XCTAssertFalse(store.isSignedIn)
    }

    func testCloudLoginContract() throws {
        let data = Data("[[200,301,true],[200,401,true],[401,null,true],[301,null,false],[200,200,false],[200,null,false],[403,403,false],[503,null,false]]".utf8)
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[Any]])
        for row in rows {
            let status = try XCTUnwrap(row[0] as? Int)
            let expected = try XCTUnwrap(row[2] as? Bool)
            XCTAssertEqual(NeteaseClient.loginExpired(status: status, code: row[1] as? Int), expected)
        }
    }

    @MainActor
    func testMissingPlaylistIsNotAnEmptyLibrary() async throws {
        let fixture = StoreFixture { request in
            switch request.path {
            case accountPath: return accountReply(request)
            case playlistsPath: return .json(["code": 200, "playlist": [] as [Int]])
            default: return .json(["code": 404])
            }
        }
        defer { fixture.tearDown() }
        let store = fixture.store
        await store.refresh(.likes)
        XCTAssertTrue(store.isSignedIn)
        XCTAssertFalse(store.state(for: .likes).hasLoaded)
        XCTAssertEqual(store.loginNotice, NeteaseError.missingLikes.errorDescription)
    }

    func testCacheCleanupPreservesProgressAndQueue() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = AccountContentPersistence(directory: directory)
        let keep = [AudiobookProgressStore.fileName, "queue.json"]
        for name in keep + [LibrarySnapshotStore.itemsFileName, InitialHomeContentSnapshotStore.fileName] {
            try Data([1]).write(to: directory.appendingPathComponent(name))
        }
        let before = try await files.cacheBytes(clear: false)
        XCTAssertEqual(before, 2)
        _ = try await files.cacheBytes(clear: true)
        let after = try await files.cacheBytes(clear: false)
        XCTAssertEqual(after, 0)
        for name in keep {
            XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(name)), Data([1]))
        }
    }

    // MARK: Helpers

    private func context(cookies: [String: String]) -> NeteaseClient.Context {
        NeteaseClient.Context(
            credentials: NeteaseCredentials(cookies: cookies),
            device: NeteaseDevice(deviceId: "DEVICE", nuid: "nuid", nnid: "nuid,1", wnmcid: "abcdef.1.01.0", nmtid: "00Otest")
        )
    }

    private func classify(_ json: String, songDurationMs: Int64 = 200_000) -> NeteasePlayback {
        let item = try? JSONDecoder().decode(NeteaseSongURL.self, from: Data(json.utf8))
        XCTAssertNotNil(item, "Could not decode \(json)")
        return NeteasePlayback.classify(item, songDurationMs: songDurationMs)
    }

    private func decodeSong(_ json: String) throws -> NeteaseSongDTO {
        try JSONDecoder().decode(NeteaseSongDTO.self, from: Data(json.utf8))
    }

    /// A NetEase song as 每日推荐 lists it.
    private func neteaseSong(_ id: Int) throws -> AudioItem {
        AudioItem(netease: try decodeSong("{\"id\":\(id),\"name\":\"s\(id)\"}"), source: .daily)
    }

    private func librarySong(id: String, name: String, artist: String) throws -> AudioItem {
        let json = try JSONSerialization.data(withJSONObject: ["Id": id, "Name": name, "Type": "Audio", "Artists": [artist]])
        return try JSONDecoder().decode(AudioItem.self, from: json)
    }

    private var loginCode: NeteaseStore.LoginQRCode {
        NeteaseStore.LoginQRCode(key: "key", url: URL(string: "https://music.163.com/login?codekey=key")!)
    }

    private func formFields(_ body: String) -> [String: String] {
        var fields: [String: String] = [:]
        for pair in body.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            fields[parts[0]] = parts[1].replacingOccurrences(of: "+", with: " ").removingPercentEncoding
        }
        return fields
    }
}

// MARK: - Store fixtures

private let accountPath = "/weapi/nuser/account/get"
private let playlistsPath = "/weapi/user/playlist"
private let playlistDetailPath = "/weapi/v6/playlist/detail"
private let likePath = "/weapi/song/like"
private let loginCheckPath = "/eapi/login/qrcode/client/login"

/// A store signed in as `MUSIC_U=a`, talking to `MockNeteaseProtocol`, with UserDefaults of its own.
@MainActor
private final class StoreFixture {
    let store: NeteaseStore
    let defaults: UserDefaults
    private let suiteName: String

    init(handler: @escaping @Sendable (MockNeteaseProtocol.Request) -> MockNeteaseProtocol.Reply) {
        MockNeteaseProtocol.reset(handler)
        let suiteName = "NeteaseTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        self.suiteName = suiteName
        self.defaults = defaults
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockNeteaseProtocol.self]
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        store = NeteaseStore(
            client: NeteaseClient(session: URLSession(configuration: configuration)),
            vault: MemoryCredentialVault(NeteaseCredentials(cookies: ["MUSIC_U": "a"])),
            defaults: defaults
        )
    }

    func tearDown() {
        store.signOut()
        MockNeteaseProtocol.reset(nil)
        defaults.removePersistentDomain(forName: suiteName)
    }
}

@MainActor
private func likedIds(_ store: NeteaseStore) -> [String] {
    store.state(for: .likes).songs.map(\.id)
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

/// User 1 for `MUSIC_U=a`, user 2 for `MUSIC_U=b`.
private func userId(for account: String?) -> Int {
    account == "b" ? 2 : 1
}

private func accountReply(_ request: MockNeteaseProtocol.Request, gate: String? = nil) -> MockNeteaseProtocol.Reply {
    let id = userId(for: request.account)
    return .json(["code": 200, "profile": ["userId": id, "nickname": "用户\(id)"]], gate: gate)
}

/// Each account's 我喜欢的 playlist: 10 for user 1, 20 for user 2.
private func playlistsReply(_ request: MockNeteaseProtocol.Request, gate: String? = nil) -> MockNeteaseProtocol.Reply {
    let id = userId(for: request.account)
    return .json(["code": 200, "playlist": [["id": id * 10, "specialType": 5, "userId": id]]], gate: gate)
}

private func likesReply(_ songs: [[String: Any]], gate: String? = nil) -> MockNeteaseProtocol.Reply {
    let trackIds = songs.compactMap { $0["id"] as? Int }.map { ["id": $0] }
    return .json(["code": 200, "playlist": ["tracks": songs, "trackIds": trackIds]], gate: gate)
}

private func songJSON(_ id: Int, name: String? = nil, artist: String = "歌手", isVIP: Bool = false) -> [String: Any] {
    ["id": id, "name": name ?? "s\(id)", "ar": [["name": artist]], "fee": isVIP ? 1 : 8]
}

private final class MemoryCredentialVault: NeteaseCredentialStorage {
    private let saved: OSAllocatedUnfairLock<NeteaseCredentials?>

    init(_ credentials: NeteaseCredentials?) {
        saved = OSAllocatedUnfairLock(initialState: credentials)
    }

    func load() throws -> NeteaseCredentials? { saved.withLock { $0 } }
    func save(_ credentials: NeteaseCredentials) throws { saved.withLock { $0 = credentials } }
    func delete() throws { saved.withLock { $0 = nil } }
}

/// Answers the NetEase client in tests. Request bodies are encrypted, so replies are picked by
/// path and by the account in the `MUSIC_U` cookie.
private final class MockNeteaseProtocol: URLProtocol, @unchecked Sendable {
    struct Request: Sendable {
        let path: String
        /// The `MUSIC_U` cookie, if any.
        let account: String?
        /// How many requests to the same path came before this one.
        let index: Int
    }

    struct Reply: Sendable {
        var body: Data
        var headers: [String: String] = [:]
        /// Held back until the test calls `release(_:)`.
        var gate: String?

        static func json(_ object: [String: Any], headers: [String: String] = [:], gate: String? = nil) -> Reply {
            Reply(body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), headers: headers, gate: gate)
        }
    }

    private struct State: Sendable {
        var handler: (@Sendable (Request) -> Reply)?
        var requests: [Request] = []
        var held: [String: [@Sendable () -> Void]] = [:]
        var released: Set<String> = []
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())
    private let stopped = OSAllocatedUnfairLock(initialState: false)

    static func reset(_ handler: (@Sendable (Request) -> Reply)?) {
        state.withLock { $0 = State(handler: handler) }
    }

    static func requests(to path: String) -> [Request] {
        state.withLock { $0.requests.filter { $0.path == path } }
    }

    static func release(_ gate: String) {
        let waiting = state.withLock { state in
            state.released.insert(gate)
            return state.held.removeValue(forKey: gate) ?? []
        }
        for respond in waiting {
            DispatchQueue.global().async { respond() }
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let path = request.url?.path ?? ""
        let account = Self.account(in: request.value(forHTTPHeaderField: "Cookie"))
        let (handler, received) = Self.state.withLock { state in
            let entry = Request(path: path, account: account, index: state.requests.filter { $0.path == path }.count)
            state.requests.append(entry)
            return (state.handler, entry)
        }
        guard let reply = handler?(received) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let respond: @Sendable () -> Void = { [self] in
            var headers = reply.headers
            headers["Content-Type"] = "application/json"
            guard !stopped.withLock({ $0 }), let url = request.url,
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers) else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply.body)
            client?.urlProtocolDidFinishLoading(self)
        }
        let isHeld = Self.state.withLock { state in
            guard let gate = reply.gate, !state.released.contains(gate) else { return false }
            state.held[gate, default: []].append(respond)
            return true
        }
        if !isHeld {
            DispatchQueue.global().async { respond() }
        }
    }

    override func stopLoading() {
        stopped.withLock { $0 = true }
    }

    private static func account(in cookie: String?) -> String? {
        guard let cookie else { return nil }
        for pair in cookie.components(separatedBy: "; ") where pair.hasPrefix("MUSIC_U=") {
            return String(pair.dropFirst("MUSIC_U=".count))
        }
        return nil
    }
}
