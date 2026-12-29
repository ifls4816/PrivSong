package com.privsong.app

import com.privsong.app.data.AppJson
import com.privsong.app.data.AudioItem
import com.privsong.app.data.FnosClient
import com.privsong.app.data.FnosCookie
import com.privsong.app.data.FnosProtocol
import com.privsong.app.data.FnosTrack
import com.privsong.app.data.PlaybackEvent
import com.privsong.app.data.ServerException
import com.privsong.app.data.ServerKind
import com.privsong.app.data.ServerLyrics
import com.privsong.app.data.ServerSession
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.HttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CopyOnWriteArrayList

class FnosTest {
    /** tests/fixtures/fnos-protocol.json, the same line in every app's tests; scripts/check-parity.ps1 compares them. */
    private val shared = AppJson.parseToJsonElement("""{"addresses":[["192.168.1.5","http://192.168.1.5:5666/"],["192.168.1.5:8000","http://192.168.1.5:8000/"],["10.0.0.2:5667","https://10.0.0.2:5667/"],["nas.local","http://nas.local:5666/"],["localhost:5666","http://localhost:5666/"],["172.32.0.1","https://172.32.0.1/"],["nas.example.com","https://nas.example.com/"],["nas.example.com:5666","http://nas.example.com:5666/"],[" http://nas.example.com:8080/music/ ","http://nas.example.com:8080/"],["https://nas.example.com:5667/music/login","https://nas.example.com:5667/"],["https://example.com/nas/music","https://example.com/nas/"],["https://example.com/nas","https://example.com/nas/"]],"badAddresses":["","http://","http://user:pw@nas.local/","https://nas.example.com/?a=1"],"password":["中文 Pass+1","29293f9d6671c9cd755d1b2d41623dd853786f0c5f727188eecbb2453c206d23"],"signatures":[{"method":"GET","path":"/music/api/v1/track/list","query":{"size":"200","page":"1","sort":"title,asc"},"body":"","nonce":"123456","timestamp":"1767225600000","sign":"20b4951e3c403285b7c2e8d4bf41029b"},{"method":"GET","path":"/music/api/v1/search/track","query":{"q":"周杰伦 C++ & 100%","page":"1","size":"50"},"body":"","nonce":"654321","timestamp":"1767225600123","sign":"09b6ef21eb9171e59416679dc3287e45"},{"method":"GET","path":"/music/api/v1/user/me","query":{},"body":"","nonce":"100000","timestamp":"1767225600456","sign":"47efff9ef4a2feceb0b8beba77fd43b9"},{"method":"POST","path":"/music/api/v1/favorite-track/create","query":{},"body":"{\"trackGUID\":\"0cc175b9c0f1b6a831c399e269772661\"}","nonce":"999999","timestamp":"1767225600789","sign":"4f2e13360132f405121edecfdf7798e0"},{"method":"POST","path":"/music/api/v1/user/logout","query":{},"body":"","nonce":"222222","timestamp":"1767225600999","sign":"9c2f88dc2e3f2190e19b3b3a07082d56"}]}""").jsonObject

    private fun JsonObject.text(key: String) = getValue(key).jsonPrimitive.content
    private fun pairs(key: String) = shared.getValue(key).jsonArray.map { pair -> pair.jsonArray.map { it.jsonPrimitive.content } }

    @Test fun addressesAreCompletedAsShared() {
        for ((typed, expected) in pairs("addresses")) {
            assertEquals(typed, expected, FnosProtocol.normalizedServerUrl(typed).toString())
        }
        for (typed in shared.getValue("badAddresses").jsonArray) {
            val result = runCatching { FnosProtocol.normalizedServerUrl(typed.jsonPrimitive.content) }
            assertTrue("$typed", result.exceptionOrNull() is ServerException.InvalidUrl)
        }
    }

    @Test fun passwordsAndRequestsAreSignedAsShared() {
        val (password, digest) = (shared.getValue("password") as JsonArray).map { it.jsonPrimitive.content }
        assertEquals(digest, FnosProtocol.passwordDigest(password))
        for (case in shared.getValue("signatures").jsonArray.map { it.jsonObject }) {
            val query = case.getValue("query").jsonObject.mapValues { it.value.jsonPrimitive.content }
            assertEquals(case.text("path"), case.text("sign"),
                FnosProtocol.signature(case.text("method"), case.text("path"), query, case.text("body"), case.text("nonce"), case.text("timestamp")))
        }
    }

    @Test fun signsTheQueryAsTypedRatherThanAsEncoded() {
        val url = HttpUrl.Builder().scheme("http").host("nas.local").addPathSegments("music/api/v1/search/track")
            .addQueryParameter("q", "周杰伦 C++ & 100%").addQueryParameter("size", "50").addQueryParameter("page", "1").build()
        val fields = FnosProtocol.authx(Request.Builder().url(url).build(), "").split('&').associate { it.substringBefore('=') to it.substringAfter('=') }
        val query = mapOf("q" to "周杰伦 C++ & 100%", "page" to "1", "size" to "50")
        assertEquals(FnosProtocol.signature("GET", "/music/api/v1/search/track", query, "", fields.getValue("nonce"), fields.getValue("timestamp")),
            fields["sign"])
    }

    @Test fun tracksBecomeLibraryItems() {
        val track = AppJson.decodeFromString(FnosTrack.serializer(), """{"guid":"t1","title":"海风","coverId":"track_t1","year":2019,"discNo":1,
            "trackNo":2,"duration":215000,"isCue":false,"createdAt":1767225600,"accessStatus":0,"isFavorite":true,"newField":{},
            "album":{"guid":"a1","name":"晨光","coverId":"album_a1"},"artists":[{"guid":"x","name":"林一"},{"name":"Ada Reed"}],
            "audioSpec":{"format":"flac","codec":"flac","bitrate":911000,"path":"/vol1/Music/海风.flac"}}""")
        val item = track.toItem()
        assertEquals("海风", item.name)
        assertEquals("林一, Ada Reed", item.artistLine)
        assertEquals("a1", item.albumGroupId)
        assertEquals(215_000L, item.durationMs)
        assertEquals("flac 911k", item.qualityTag)
        assertEquals("Seconds are recognised", 1_767_225_600_000L, item.dateCreatedMillis)
        assertTrue(item.isFavorite && item.isAudio && !item.isAudiobookAudio)
        assertEquals("cue names the sheet, not the sound", "flac",
            track.copy(audioSpec = track.audioSpec!!.copy(format = "cue"), isCue = true).toItem().audioFormat)
        assertTrue(!item.isMissing && track.copy(accessStatus = 3).toItem().isMissing)
    }

    // ---- Against a server ----

    private val server = MockWebServer()
    private val requests = CopyOnWriteArrayList<RecordedRequest>()
    private var current: ServerSession? = null
    private val http = OkHttpClient.Builder().addNetworkInterceptor(FnosCookie { current }).build()
    private val client = FnosClient(http, "0b8f6f2e-2f0c-4b52-9f51-0d7f3c1f9a10")

    @After fun stop() = server.shutdown()

    private fun serve(reply: (String, RecordedRequest) -> String?): ServerSession {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                requests += request
                val path = request.requestUrl!!.encodedPath.removePrefix("/music/api/v1/")
                val data = reply(path, request) ?: return MockResponse().setResponseCode(404)
                return MockResponse().setHeader("Content-Type", "application/json").setBody(if (data.startsWith("{\"code\"")) data else "{\"code\":0,\"msg\":\"\",\"data\":$data}")
            }
        }
        return ServerSession(server.url("/").toString(), "me", "demo", "to+ken/=", ServerKind.FNOS)
    }

    private fun tracks(ids: List<String>, total: Int = ids.size) =
        """{"total":$total,"list":[${ids.joinToString(",") { """{"guid":"$it","title":"$it"}""" }}]}"""

    @Test fun followsTheServersPageSize() = runBlocking {
        val all = (1..23).map { "t$it" }
        val session = serve { path, request ->
            val url = request.requestUrl!!
            if (path != "favorite-track/list") return@serve null
            // Gives ten at most, whatever is asked for.
            val size = minOf(url.queryParameter("size")!!.toInt(), 10)
            val page = url.queryParameter("page")!!.toInt()
            tracks(all.drop((page - 1) * size).take(size), all.size)
        }
        assertEquals(all, client.favoriteSongs(session).map { it.id })
        assertTrue(requests.all { it.getHeader("Cookie") == "music-token=to%2Bken%2F%3D" && it.getHeader("authx")!!.startsWith("nonce=") })
    }

    @Test fun aRedirectToAnotherHostDoesNotCarryTheToken() {
        val drive = MockWebServer()
        try {
            drive.enqueue(MockResponse().setBody("song"))
            val session = serve { _, _ -> null }
            server.dispatcher = object : Dispatcher() {
                override fun dispatch(request: RecordedRequest): MockResponse {
                    requests += request
                    return MockResponse().setResponseCode(302).setHeader("Location", drive.url("/song.mp3"))
                }
            }
            current = session
            http.newCall(Request.Builder().url(client.originalFileUrl(session, FnosTrack("t1").toItem())!!).build()).execute().use {
                assertEquals("song", it.body!!.string())
            }
            assertEquals("music-token=to%2Bken%2F%3D", requests.single().getHeader("Cookie"))
            assertNull(drive.takeRequest().getHeader("Cookie"))
        } finally {
            drive.shutdown()
        }
    }

    @Test fun lyricsWithNothingInThemArePassedOver() = runBlocking {
        val session = serve { _, _ -> """{"preferred":"a","list":[{"guid":"a","content":" "},{"guid":"b","content":"[00:01.00]海风","offset":200}]}""" }
        assertEquals(ServerLyrics("[00:01.00]海风", 200), client.lyrics(session, FnosTrack("t1").toItem()))
    }

    @Test fun repliesInsideA200AreFailuresToo() = runBlocking {
        var reply = """{"code":120001,"msg":"UNAUTHORIZED","data":null}"""
        val session = serve { _, _ -> reply }
        assertTrue(runCatching { client.favoriteSongs(session) }.exceptionOrNull() is ServerException.Unauthorized)
        assertTrue(runCatching { client.checkLogin(session) }.exceptionOrNull() is ServerException.Unauthorized)
        reply = """{"code":160001,"msg":"","data":null}"""
        assertEquals("已经有同名的歌单", runCatching { client.createPlaylist(session, "通勤") }.exceptionOrNull()?.message)
    }

    @Test fun aWrongPasswordIsNotAnExpiredSession() = runBlocking {
        serve { path, _ -> if (path == "sys/config") "{}" else """{"code":120001,"msg":"UNAUTHORIZED","data":null}""" }
        val failure = runCatching { client.authenticate(server.url("/").toString(), "demo", "wrong") }.exceptionOrNull()
        assertTrue(failure is ServerException.InvalidCredentials)
    }

    @Test fun playlistEditsSendOnlyWhatChanged() = runBlocking {
        val ids = mutableListOf("a", "b", "c")
        val session = serve { path, request ->
            val body = request.body.readUtf8().takeIf { it.isNotEmpty() }?.let { AppJson.parseToJsonElement(it).jsonObject }
            val changed = body?.get("trackGUIDs")?.jsonArray?.map { it.jsonPrimitive.content }.orEmpty()
            when (path) {
                "track/playlist-detail/list" -> tracks(ids)
                "playlist/remove-track" -> { ids -= changed.toSet(); "null" }
                "playlist/add-track" -> { ids += changed; "null" }
                else -> null
            }
        }
        client.replacePlaylistSongs(session, "p", listOf("a", "b", "c"), listOf("c", "a", "d"))
        assertEquals(listOf("a", "c", "d"), ids)
        assertTrue(runCatching { client.replacePlaylistSongs(session, "p", listOf("a"), emptyList()) }.isFailure)
        assertEquals("A list changed elsewhere is left alone", 3, ids.size)
    }

    @Test fun librariesNamedForAudiobooksAreKeptApart() = runBlocking {
        var folders = true
        val session = serve { path, _ ->
            when (path) {
                "shared-library/list" -> """{"list":[{"name":"音乐","path":"/v/Music"},{"name":"有声书","path":"/v/Books"}]}"""
                "track/list" -> """{"total":3,"list":[{"guid":"s","audioSpec":{"path":"/v/Music/s.mp3"}},{"guid":"b","audioSpec":{"path":"/v/Books/b.mp3"}},
                    {"guid":"gone","accessStatus":3,"audioSpec":{"path":"/v/Music/gone.mp3"}}]}"""
                "play-history/list" -> tracks(listOf("s"))
                "playlist/list" -> """{"list":[{"guid":"p","name":"通勤","trackCount":2}],"total":1}"""
                "sys/config" -> """{"capabilities":{"folderView":$folders}}"""
                else -> null
            }
        }
        val content = client.libraryContent(session)
        assertEquals(listOf("s"), content.songs.map { it.id })
        assertEquals(listOf("b"), content.audiobookEpisodes!!.map { it.id })
        assertTrue(content.songs.single().userData!!.lastPlayedMillis > 0)
        assertEquals(2, content.playlists!!.single().songCount)
        assertTrue(!content.isPartial && content.hasFolders == true)
        folders = false
        assertEquals(false, client.libraryContent(session).hasFolders)
    }

    @Test fun transcodesAreAskedForOnceAndLetGo() = runBlocking {
        val session = serve { path, _ -> if (path == "track/transcode") """{"status":"ready"}""" else "null" }
        val cue = FnosTrack("t1", isCue = true).toItem()
        val candidates = client.streamCandidates(session, cue, null, "play")
        assertTrue("The whole disc's file isn't the song", candidates.all { it.isHls })
        repeat(2) { client.prepareStream(session, candidates.first().url) }
        client.prepareStream(session, session.serverUrl + "music/api/v1/track/hls/t1/seg0.m4s")
        assertEquals("""{"guid":"t1","output":{"codec":"flac","bitrate":320,"channel":2}}""",
            requests.single { it.path!!.endsWith("/track/transcode") }.body.readUtf8())
        client.releaseStreams(session, keep = setOf("t1"))
        client.releaseStreams(session, keep = emptySet())
        val deadline = System.currentTimeMillis() + 5_000
        while (requests.none { it.path!!.endsWith("/transcode/quit") } && System.currentTimeMillis() < deadline) Thread.sleep(20)
        assertEquals(1, requests.count { it.path!!.endsWith("/transcode/quit") })
    }

    @Test fun aTranscodeIsWaitedForUntilItIsReady() = runBlocking {
        val replies = ArrayDeque(listOf("processing", "ready", "failed").map { "{\"status\":\"$it\"}" })
        val session = serve { _, _ -> replies.removeFirst() }
        fun prepare(id: String) = client.prepareStream(session, session.serverUrl + "music/api/v1/track/hls/$id/preset.m3u8#flac-320")
        prepare("t1")
        assertEquals("Asked again once it wasn't ready", 2, requests.size)
        assertTrue(runCatching { prepare("t2") }.exceptionOrNull()?.message.orEmpty().contains("无法转码"))
        assertEquals("A refusal is final", 3, requests.size)
    }

    @Test fun signingInFollowsNoRedirect() = runBlocking {
        val elsewhere = MockWebServer()
        try {
            elsewhere.enqueue(MockResponse().setBody("{}"))
            serve { _, _ -> null }
            server.dispatcher = object : Dispatcher() {
                override fun dispatch(request: RecordedRequest): MockResponse =
                    if (request.path!!.endsWith("/sys/config")) MockResponse().setBody("{\"code\":0,\"data\":{}}")
                    else MockResponse().setResponseCode(307).setHeader("Location", elsewhere.url("/login"))
            }
            val failure = runCatching { client.authenticate(server.url("/").toString(), "demo", "demo-pass") }.exceptionOrNull()
            assertEquals(307, (failure as ServerException.Server).status)
            assertEquals("The password stays here", 0, elsewhere.requestCount)
        } finally {
            elsewhere.shutdown()
        }
    }

    @Test fun signingOutEndsTheTranscodesAndThenTheLogin() = runBlocking {
        val session = serve { path, _ -> if (path == "track/transcode") "{\"status\":\"ready\"}" else "null" }
        client.prepareStream(session, session.serverUrl + "music/api/v1/track/hls/t1/preset.m3u8#flac-320")
        client.signOut(session)
        assertEquals(listOf("transcode", "quit", "logout"), requests.map { it.path!!.substringAfterLast('/') })
        assertEquals("music-token=to%2Bken%2F%3D", requests.last().getHeader("Cookie"))
        assertEquals(0L, requests.last().bodySize)
    }

    @Test fun aPlayIsReportedOnceItIsHeard() = runBlocking {
        val session = serve { _, _ -> "null" }
        val song = FnosTrack("t1").toItem()
        client.reportPlayback(session, PlaybackEvent.STARTED, song, "play", false, 0, isPaused = true)
        assertTrue("A queue restored paused isn't a play", requests.isEmpty())
        client.reportPlayback(session, PlaybackEvent.HEARD, song, "play", false, 0, isPaused = false)
        client.reportPlayback(session, PlaybackEvent.PROGRESS, song, "play", false, 1_000, isPaused = false)
        val event = AppJson.parseToJsonElement(requests.single().body.readUtf8()).jsonObject.getValue("events").jsonArray.single().jsonObject
        assertEquals("track_play", event.text("eventType"))
        assertEquals("t1", event.getValue("payload").jsonObject.text("trackGUID"))
    }

    @Test fun qualityChoosesTheOrderOfStreams() {
        val session = ServerSession("http://nas.local:5666/", "me", "demo", "t", ServerKind.FNOS)
        val song = FnosTrack("t1").toItem()
        fun order(bitrate: Int?, of: AudioItem = song) =
            client.streamCandidates(session, of, bitrate, "play").map { it.url.substringAfterLast('/') }
        assertEquals(listOf("stream?guid=t1", "preset.m3u8#flac-320", "preset.m3u8#opus-320"), order(null))
        assertEquals("One of unknown size may be over", "preset.m3u8#opus-128", order(128_000).first())
        assertEquals("One within the limit plays as it is", "stream?guid=t1", order(320_000, song.copy(bitrate = 320_000)).first())
        assertEquals("preset.m3u8#opus-256", order(256_000, song.copy(bitrate = 320_000)).first())
        assertEquals("Unless it can't", "preset.m3u8#opus-320", order(320_000, song.copy(bitrate = 128_000, container = "wma")).first())
    }
}
