package com.privsong.app

import com.privsong.app.data.AppJson
import com.privsong.app.data.EmbyAudioItem
import com.privsong.app.netease.NeteaseClient
import com.privsong.app.netease.NeteaseCredentials
import com.privsong.app.netease.NeteaseCrypto
import com.privsong.app.netease.NeteaseDevice
import com.privsong.app.netease.NeteaseLibraryMatcher
import com.privsong.app.netease.NeteasePlayback
import com.privsong.app.netease.NeteaseSong
import com.privsong.app.netease.NeteaseSongList
import com.privsong.app.netease.NeteaseSongUrl
import com.privsong.app.netease.NeteaseSource
import com.privsong.app.netease.NeteaseStore
import com.privsong.app.netease.withNeteaseSource
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import okio.Buffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The reference vectors are the iOS app's (PrivSongTests/NeteaseTests.swift), from NeteaseCloudMusicApi 4.34.1. */
class NeteaseTest {
    @Test fun cloudLoginContract() {
        val cases = Json.decodeFromString<List<List<kotlinx.serialization.json.JsonPrimitive?>>>("[[200,301,true],[200,401,true],[401,null,true],[301,null,false],[200,200,false],[200,null,false],[403,403,false],[503,null,false]]")
        for ((status, code, expected) in cases) {
            assertEquals(requireNotNull(expected).content.toBooleanStrict(), NeteaseClient.loginExpired(requireNotNull(status).content.toInt(), code?.content?.toInt()))
        }
    }

    private val weapiText = """{"ids":"[1974443814]","level":"standard","encodeType":"mp3","trialMode":35,"e_r":false,"csrf_token":"abc"}"""

    @Test fun weapiMatchesReferenceVector() {
        val p = NeteaseCrypto.weapi(weapiText, "0123456789abcdef")
        assertEquals(
            "SSrIwPnvFDrclHHL+teoDmlIVPBBetbQ4pE5wAEvRVSsi7euemc8/nqbANAynnpaNU1qfX2KjdVFduKrSnkk9cwmjJI3rivbNhp9glw9j2jJFuWiV/11VYsoCEWDI2Dcz3MZ6MC0yEYQw4JpOl8vYsJfNO+/8A4JRoh0wlPKmT0iLbZsJLHqYHwyzAApwzooH266acKzmdk8EQJsKG2oDQ==",
            p.params,
        )
        assertEquals(
            "35701388baf89fed412e11269b9c76625d095ecaf17f03fa018abe19ea2d38b949debf242ee39a71ca1f6cda71b1b86a45aa909ee27f7e78e267d34e732f0de948206c3340a788d0003372183e2f753c1f78b66ac23d134ac1fc9b993156520ea826b8aa89a962d4491b4b8d7e08738e1da9b07aa39bf4a7ef0b1c210728cd52",
            p.encSecKey,
        )
    }

    @Test fun weapiKeyMatchesPublishedConstant() {
        assertEquals(
            "2d48fd9fb8e58bc9c1f14a7bda1b8e49a3520a67a2300a1f73766caee29f2411c5350bceb15ed196ca963d6a6d0b61f3734f0a0f4a172ad853f16dd06018bc5ca8fb640eaa8decd1cd41f66e166cea7a3023bd63960e656ec97751cfc7ce08d943928e9db9b35400ff3d138bda1ab511a06fbee75585191cabe0e6e63f7350d6",
            NeteaseCrypto.weapi("{}", "a8LWv2uAtXjzSfkQ").encSecKey,
        )
    }

    @Test fun weapiEncodesTextAsUtf8() {
        assertEquals(
            "1jdENuvlwTq/zLehc+Lm/z8lgjJttJCr3xml9+Yuc/zN1903IWwOd8T66CGOSPvkhBapNVBUgOiNji4uWgOhBZthEU0eriyv9XmTSDaKxhhzHglVf52SI/SNUZVvlO1c",
            NeteaseCrypto.weapi("""{"keywords":"晴天","e_r":false,"csrf_token":""}""", "0123456789abcdef").params,
        )
    }

    @Test fun randomSecretKeys() {
        val key = NeteaseCrypto.randomSecretKey()
        assertEquals(16, key.length)
        assertTrue(key.all { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' })
        assertEquals(256, NeteaseCrypto.weapi("{}", key).encSecKey.length)
    }

    @Test fun eapiMatchesReferenceVector() {
        val text = """{"type":3,"e_r":false,"header":{"os":"pc","appver":"3.1.17.204416"}}"""
        val path = "/api/login/qrcode/unikey"
        assertEquals("555ba61847912bf56e2872c4a5a56ace", NeteaseCrypto.md5Hex("nobody${path}use${text}md5forencrypt"))
        assertEquals(
            "1CA81A97B7BAEB099F29A9B99A25CD6E58E7BA5B35F25231033065C776830C0ACD212933C9432002B586ED0F458155F6B6F5729A107EC7833927084215B21EAFE57C859A1118A73A46DD97F4AAF9887DA706B04D708346EAB34D2187BD3E8C9DCAD1BCB696E0A276F908384F43CDF64642B961248E58411A76DAC9B6A370BACD380DD314993B6601E592110401C38A7D751DE8A0B2EC272FF09D43547A3E9BF6",
            NeteaseCrypto.eapi(path, text),
        )
    }

    private fun context(cookies: Map<String, String>) = NeteaseClient.Context(
        NeteaseCredentials(cookies),
        NeteaseDevice("DEVICE", "nuid", "nuid,1", "abcdef.1.01.0", "00Otest"),
    )

    private fun bodyOf(request: okhttp3.Request) = Buffer().also { request.body!!.writeTo(it) }.readUtf8()

    @Test fun weapiRequestShape() {
        val request = NeteaseClient.makeRequest(
            "/api/song/enhance/player/url/v1",
            buildJsonObject { put("ids", "[1]"); put("trialMode", 35) },
            NeteaseClient.Crypto.WEAPI,
            context(mapOf("MUSIC_U" to "secret+value", "__csrf" to "csrf123")),
        )
        assertEquals("https://music.163.com/weapi/song/enhance/player/url/v1", request.url.toString())
        assertEquals("POST", request.method)
        assertEquals("https://music.163.com", request.header("Referer"))
        assertTrue(request.body!!.contentType().toString().startsWith("application/x-www-form-urlencoded"))
        val body = bodyOf(request)
        val fields = body.split("&").associate { it.substringBefore("=") to java.net.URLDecoder.decode(it.substringAfter("="), "UTF-8") }
        assertEquals(setOf("params", "encSecKey"), fields.keys)
        assertEquals(256, fields["encSecKey"]!!.length)
        assertFalse(body.contains("+"))
        assertFalse(body.contains("/"))
        val cookie = request.header("Cookie")!!
        assertTrue(cookie.contains("MUSIC_U=secret%2Bvalue"))
        assertTrue(cookie.contains("os=pc"))
        assertTrue(cookie.contains("__remember_me=true"))
        assertTrue(cookie.contains("deviceId=DEVICE"))
    }

    @Test fun eapiRequestShape() {
        val now = 1_764_460_800_000L
        val ctx = context(mapOf("MUSIC_U" to "token", "__csrf" to "csrf123"))
        val request = NeteaseClient.makeRequest("/api/login/qrcode/unikey", buildJsonObject { put("type", 3) }, NeteaseClient.Crypto.EAPI, ctx, now)
        assertEquals("https://interfacepc.music.163.com/eapi/login/qrcode/unikey", request.url.toString())
        val body = bodyOf(request)
        assertTrue(body.startsWith("params="))
        val params = body.removePrefix("params=")
        assertTrue(params.isNotEmpty() && params.all { it in '0'..'9' || it in 'A'..'F' })
        val header = NeteaseClient.eapiHeader(ctx, now)
        assertEquals("1764460800", header["buildver"])
        assertEquals("token", header["MUSIC_U"])
        assertEquals("csrf123", header["__csrf"])
        assertEquals("pc", header["os"])
        assertTrue(header["requestId"]!!.startsWith("1764460800000_"))
    }

    @Test fun formAndCookieEncodingMatchJavaScript() {
        assertEquals("a%2Bb%2Fc%3Dd+e", NeteaseClient.formEncode("a+b/c=d e"))
        assertEquals("a%20b%2Cc%3B!*'()~", NeteaseClient.uriComponentEncode("a b,c;!*'()~"))
    }

    private fun classify(json: String, songMs: Long = 200_000) =
        NeteasePlayback.classify(NeteaseSongUrl.parse(Json.parseToJsonElement(json)), songMs)

    @Test fun playbackClassification() {
        assertEquals(NeteasePlayback.Kind.FULL, classify("""{"id":1,"url":"https://m701.music.126.net/a.mp3","code":200,"time":200000}""").kind)
        assertEquals(NeteasePlayback.Kind.FULL,
            classify("""{"id":1,"url":"http://m801.music.126.net/a.mp3","code":200,"time":200000,"freeTrialPrivilege":{"userConsumable":true}}""").kind)
        assertEquals(NeteasePlayback.Kind.TRIAL,
            classify("""{"id":1,"url":"https://m701.music.126.net/a.mp3","code":200,"time":30000,"freeTrialInfo":{"start":40,"end":70}}""").kind)
        val shortened = classify("""{"id":1,"url":"https://m701.music.126.net/a.mp3","code":200,"time":190000}""")
        assertEquals(NeteasePlayback.Kind.TRIAL, shortened.kind)
        assertEquals(190_000L, shortened.durationMs)
        listOf(
            """{"id":1,"url":null,"code":404}""",
            """{"id":1,"url":"https://m701.music.126.net/a.mp3","code":404}""",
            """{"id":1,"url":"https://evil.example.com/a.mp3","code":200}""",
            """{"id":1,"url":"https://m701.music.126.net:8443/a.mp3","code":200}""",
            """{"id":1,"url":"ftp://m701.music.126.net/a.mp3","code":200}""",
        ).forEach { assertEquals(it, NeteasePlayback.Kind.UNAVAILABLE, classify(it).kind) }
        assertEquals(NeteasePlayback.Kind.UNAVAILABLE, NeteasePlayback.classify(null, 1).kind)
    }

    private fun song(json: String) = NeteaseSong.parse(Json.parseToJsonElement(json))

    @Test fun songDecodingHandlesCurrentAndLegacyFormats() {
        val item = song("""{"id":1974443814,"name":" 晴天 ","ar":[{"name":"周杰伦"},{"name":null}],"al":{"name":"叶惠美","picUrl":"https://p1.music.126.net/x.jpg"},"dt":269000,"fee":1}""")!!
            .toItem(NeteaseSource.DAILY)
        assertEquals("netease:1974443814", item.id)
        assertEquals("晴天", item.name)
        assertEquals(listOf("周杰伦"), item.artists)
        assertEquals("叶惠美", item.album)
        assertEquals(269_000L, item.durationMs)
        assertEquals(listOf("VIP"), item.infoTags)
        assertEquals(NeteaseSource.DAILY, item.netease?.source)
        assertEquals("https://p1.music.126.net/x.jpg?param=160y160", item.netease?.artworkUrl(160))

        val legacy = song("""{"id":"33894312","name":"情非得已","artists":[{"name":"庾澄庆"}],"album":{"name":"","picUrl":"http://p2.music.126.net/y.jpg"},"duration":267000,"privilege":{"fee":8}}""")!!
            .toItem(NeteaseSource.RADAR)
        assertEquals("netease:33894312", legacy.id)
        assertEquals("庾澄庆", legacy.artistLine)
        assertNull(legacy.album)
        assertEquals(267_000L, legacy.durationMs)
        assertEquals(emptyList<String>(), legacy.infoTags)
        assertNull(song("""{"name":"no id"}"""))
    }

    @Test fun songTagShowsStreamBitrateBeforeVip() {
        val vip = song("""{"id":1,"name":"s","fee":1,"l":{"br":128000},"m":{"br":192000},"h":{"br":320000}}""")!!
        assertEquals(listOf("mp3 320k", "VIP"), vip.toItem(NeteaseSource.DAILY).infoTags)
        assertEquals(listOf("mp3 192k"), song("""{"id":2,"name":"s","fee":8,"l":{"br":128000},"m":{"br":"192000"},"h":null}""")!!.toItem(NeteaseSource.LIKES).infoTags)
        assertEquals(listOf("mp3 96k"), song("""{"id":3,"name":"s","l":{"br":96000}}""")!!.toItem(NeteaseSource.LIKES).infoTags)
        assertEquals(listOf("VIP"), song("""{"id":4,"name":"s","fee":1}""")!!.toItem(NeteaseSource.LIKES).infoTags)
        assertEquals(listOf("mp3 320k", "VIP"), vip.toItem(NeteaseSource.DAILY).withNeteaseSource(NeteaseSource.LIKES).infoTags)
    }

    private fun emby(json: String) = AppJson.decodeFromString(EmbyAudioItem.serializer(), json)

    @Test fun vipLikesPlayFromTheLibraryOrAreUnavailable() {
        val library = listOf(
            """{"Id":"a1","Name":"晴天","Type":"Audio","Artists":["周杰伦"]}""",
            """{"Id":"a2","Name":"七里香","Type":"Audio","Artists":["周杰伦/费玉清"]}""",
            """{"Id":"a3","Name":"稻香","Type":"Audio","Artists":["别的歌手"]}""",
            """{"Id":"a4","Name":"Hello World","Type":"Audio","AlbumArtist":"Adele"}""",
            """{"Id":"a6","Name":"Hello","Type":"Audio","Artists":["Adele"]}""",
        ).map(::emby)
        val likes = listOf(
            """{"id":1,"name":"晴天","ar":[{"name":"周杰伦"}],"fee":1}""",
            """{"id":2,"name":"七里香 (Live)","ar":[{"name":"周杰伦"}],"fee":1}""",
            """{"id":3,"name":"稻香","ar":[{"name":"周杰伦"}],"fee":1}""",
            """{"id":4,"name":"免费歌","ar":[{"name":"某人"}],"fee":8}""",
            """{"id":5,"name":"ＨＥＬＬＯ ｗｏｒｌｄ!","ar":[{"name":"ADELE"}],"fee":1}""",
            """{"id":6,"name":"晴天","ar":[{"name":"周杰伦"}],"fee":1}""",
            """{"id":8,"name":"Hello","ar":[{"name":"Lionel Richie"}],"fee":1}""",
        ).map { song(it)!!.toItem(NeteaseSource.LIKES) }
        val matcher = NeteaseLibraryMatcher(library)
        val list = matcher.resolve(likes)
        assertEquals(listOf("a1", "a2", "netease:3", "netease:4", "a4", "netease:8"), list.songs.map { it.id })
        assertEquals(setOf("netease:3", "netease:8"), list.unavailableIds)
        assertEquals(setOf("a1", "a2", "a4"), list.libraryIds)
        assertEquals(listOf("a1", "a2", "netease:4", "a4"), list.playableSongs.map { it.id })

        val afterDelete = matcher.resolve(likes.take(1), excluded = setOf("a1"))
        assertEquals(listOf("netease:1"), afterDelete.songs.map { it.id })
        assertEquals(setOf("netease:1"), afterDelete.unavailableIds)
        assertEquals(likes.size, NeteaseSongList(likes).playableSongs.size)
    }

    @Test fun libraryMatchKeys() {
        assertEquals("helloworld", NeteaseLibraryMatcher.key("ＨＥＬＬＯ ｗｏｒｌｄ!"))
        assertEquals("七里香 ", NeteaseLibraryMatcher.withoutBrackets("七里香 (Live)【伴奏】"))
        assertEquals("Intro (unfinished", NeteaseLibraryMatcher.withoutBrackets("Intro (unfinished"))
        assertEquals(setOf("周杰伦费玉清", "周杰伦", "费玉清"), NeteaseLibraryMatcher.artistKeys(listOf("周杰伦/费玉清")))
    }

    @Test fun songListDropsDuplicatesAndKeepsOrder() {
        val songs = listOf(3, 1, 3, 2).map { song("""{"id":$it,"name":"s$it"}""")!! }
        assertEquals(listOf("netease:3", "netease:1", "netease:2"), NeteaseStore.songList(songs, NeteaseSource.RADAR).map { it.id })
    }

    @Test fun neteaseItemSurvivesQueueRoundTrip() {
        val item = song("""{"id":42,"name":"Song","ar":[{"name":"Artist"}],"al":{"name":"Album","picUrl":"https://p1.music.126.net/c.jpg"},"dt":180000,"fee":1}""")!!
            .toItem(NeteaseSource.RADAR)
        val serializer = ListSerializer(EmbyAudioItem.serializer())
        val restored = AppJson.decodeFromString(serializer, AppJson.encodeToString(serializer, listOf(item)))
        assertEquals(listOf(item), restored)
        assertEquals(NeteaseSource.RADAR, restored.first().netease?.source)
        assertNull(emby("""{"Id":"abc","Name":"Emby","Type":"Audio"}""").netease)
        assertEquals(43, NeteaseSource.LIKES.trialMode)
    }

    @Test fun beijingDayAndRefreshPeriods() {
        // 2025-11-29 16:30 UTC is already 2025-11-30 00:30 in Beijing.
        val halfPastMidnight = 1_764_433_800_000L
        assertEquals("2025-11-30", NeteaseStore.beijingDay(halfPastMidnight))
        val beforeSix = halfPastMidnight + (5.5 * 3600_000).toLong() - 1_000
        val six = halfPastMidnight + (5.5 * 3600_000).toLong()
        assertEquals("2025-11-29", NeteaseStore.refreshPeriod(NeteaseSource.DAILY, halfPastMidnight))
        assertEquals("2025-11-29", NeteaseStore.refreshPeriod(NeteaseSource.DAILY, beforeSix))
        assertEquals("2025-11-30", NeteaseStore.refreshPeriod(NeteaseSource.DAILY, six))
        assertEquals("2025-11-29 06:00", NeteaseStore.refreshPeriod(NeteaseSource.RADAR, halfPastMidnight - 2 * 3600_000))
        assertEquals("2025-11-30 00:00", NeteaseStore.refreshPeriod(NeteaseSource.RADAR, halfPastMidnight))
        assertEquals("2025-11-30 06:00", NeteaseStore.refreshPeriod(NeteaseSource.RADAR, six))
        assertNull(NeteaseStore.refreshPeriod(NeteaseSource.LIKES, six))
    }
}
