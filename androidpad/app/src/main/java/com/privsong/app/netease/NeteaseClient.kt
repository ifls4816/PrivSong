package com.privsong.app.netease

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import okhttp3.Cookie
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import java.net.URLEncoder
import kotlin.random.Random

/**
 * NetEase Cloud Music's web and desktop APIs, as NeteaseCloudMusicApi 4.34.1 calls them. Cookies
 * are written by hand on every request; the OkHttp client must not have a cookie jar.
 */
class NeteaseClient(private val http: OkHttpClient) {
    data class Context(val credentials: NeteaseCredentials, val device: NeteaseDevice)

    enum class Crypto { WEAPI, EAPI }

    class Reply(val body: JsonObject, val code: Int?, val cookies: Map<String, String>)

    data class QrCheck(val code: Int, val nickname: String?, val cookies: Map<String, String>)

    // ---- Endpoints ----

    suspend fun loginQrKey(context: Context): String {
        val reply = send("/api/login/qrcode/unikey", buildJsonObject { put("type", 3) }, Crypto.EAPI, context)
        return reply.body.field("unikey").str()?.takeIf { it.isNotEmpty() } ?: throw NeteaseException.InvalidResponse()
    }

    suspend fun checkLoginQr(key: String, context: Context): QrCheck {
        val reply = sendRaw("/api/login/qrcode/client/login", buildJsonObject { put("key", key); put("type", 3) }, Crypto.EAPI, context)
        return QrCheck(reply.code ?: 0, reply.body.field("nickname").str(), reply.cookies)
    }

    /** A reply without an account throws AccountUnavailable: only 301/401 end the login. */
    suspend fun account(context: Context): NeteaseProfile {
        val body = send("/api/nuser/account/get", JsonObject(emptyMap()), Crypto.WEAPI, context).body
        val profile = body.field("profile").obj()
        val userId = profile.field("userId").long() ?: body.field("account").obj().field("id").long()
        if (userId == null || userId <= 0) throw NeteaseException.AccountUnavailable()
        return NeteaseProfile(userId, profile.field("nickname").str() ?: "云音乐用户", profile.field("avatarUrl").str())
    }

    suspend fun dailySongs(context: Context): List<NeteaseSong> {
        val body = send("/api/v3/discovery/recommend/songs", buildJsonObject { put("ispush", false) }, Crypto.EAPI, context).body
        return NeteaseSong.parseList(body.field("data").obj().field("dailySongs"))
            ?: NeteaseSong.parseList(body.field("recommend"))
            ?: throw NeteaseException.InvalidResponse()
    }

    class PlaylistDetail(val tracks: List<NeteaseSong>, val trackIds: List<Long>?)

    suspend fun playlistDetail(id: Long, trackCount: Int = 100, trialMode: Int? = null, context: Context): PlaylistDetail {
        val params = buildJsonObject {
            put("id", id); put("n", trackCount); put("s", 0); put("newStyle", true)
            if (trialMode != null) put("trialMode", trialMode)
        }
        val playlist = send("/api/v6/playlist/detail", params, Crypto.WEAPI, context).body.field("playlist").obj()
        val tracks = NeteaseSong.parseList(playlist.field("tracks")) ?: throw NeteaseException.InvalidResponse()
        val ids = playlist.field("trackIds").arr()?.mapNotNull { it.obj().field("id").long() }
        return PlaylistDetail(tracks, ids)
    }

    class UserPlaylist(val id: Long, val specialType: Int?, val ownerId: Long?)

    suspend fun userPlaylists(userId: Long, context: Context): List<UserPlaylist> {
        val params = buildJsonObject { put("uid", userId); put("limit", 50); put("offset", 0); put("includeVideo", true) }
        val list = send("/api/user/playlist", params, Crypto.WEAPI, context).body.field("playlist").arr()
            ?: throw NeteaseException.InvalidResponse()
        return list.mapNotNull { e ->
            val o = e.obj() ?: return@mapNotNull null
            val id = o.field("id").long() ?: return@mapNotNull null
            UserPlaylist(id, o.field("specialType").int(), o.field("userId").long() ?: o.field("creator").obj().field("userId").long())
        }
    }

    suspend fun likedSongIds(userId: Long, context: Context): Set<String> {
        val ids = send("/api/song/like/get", buildJsonObject { put("uid", userId) }, Crypto.WEAPI, context).body.field("ids").arr()
            ?: throw NeteaseException.InvalidResponse()
        return ids.mapNotNull { (it as? JsonPrimitive)?.content?.takeIf { s -> s.isNotEmpty() && s != "null" } }.toSet()
    }

    suspend fun setLiked(liked: Boolean, songId: String, userId: Long, context: Context) {
        send("/api/song/like", buildJsonObject { put("userId", userId); put("trackId", songId); put("like", liked) }, Crypto.WEAPI, context)
    }

    suspend fun songDetails(ids: List<Long>, context: Context): List<NeteaseSong> {
        if (ids.isEmpty()) return emptyList()
        val list = ids.joinToString(",", "[", "]") { "{\"id\":$it}" }
        val body = send("/api/v3/song/detail", buildJsonObject { put("c", list) }, Crypto.WEAPI, context).body
        return NeteaseSong.parseList(body.field("data")) ?: NeteaseSong.parseList(body.field("songs"))
            ?: throw NeteaseException.InvalidResponse()
    }

    /** Song details for many IDs, `batchSize` at a time with `concurrency` batches in flight, in ID order. */
    suspend fun songDetailsBatched(ids: List<Long>, context: Context, batchSize: Int = 500, concurrency: Int = 4): List<NeteaseSong> =
        coroutineScope {
            val gate = Semaphore(concurrency)
            val byId = ids.chunked(batchSize)
                .map { batch -> async { gate.withPermit { songDetails(batch, context) } } }
                .flatMap { it.await() }
                .associateBy { it.id }
            ids.mapNotNull { byId[it] }
        }

    /** The MP3 stream at `level`; NetEase answers with a lower quality when that one isn't available. */
    suspend fun songUrl(songId: String, trialMode: Int, level: NeteaseStreamLevel = NeteaseStreamLevel.PREFERRED, context: Context): NeteaseSongUrl? {
        val params = buildJsonObject {
            put("ids", "[$songId]"); put("level", level.apiName); put("encodeType", "mp3"); put("trialMode", trialMode)
        }
        val data = send("/api/song/enhance/player/url/v1", params, Crypto.WEAPI, context).body.field("data").arr()
            ?: throw NeteaseException.InvalidResponse()
        return data.mapNotNull { NeteaseSongUrl.parse(it) }.firstOrNull { it.id.toString() == songId }
    }

    suspend fun lyrics(songId: String, context: Context): String? {
        val params = buildJsonObject {
            put("id", songId); put("tv", -1); put("lv", -1); put("rv", -1); put("kv", -1); put("_nmclfl", 1)
        }
        return send("/api/song/lyric", params, Crypto.EAPI, context).body.field("lrc").obj().field("lyric").str()
    }

    // ---- Transport ----

    private suspend fun send(path: String, params: JsonObject, crypto: Crypto, context: Context): Reply {
        val reply = sendRaw(path, params, crypto, context)
        val code = reply.code
        if (code != null && code != 200 && code !in PROGRESS_CODES) {
            val message = reply.body.field("message").str() ?: reply.body.field("msg").str()
            throw NeteaseException.Server(code, message)
        }
        return reply
    }

    private suspend fun sendRaw(path: String, params: JsonObject, crypto: Crypto, context: Context): Reply =
        withContext(Dispatchers.IO) {
            val request = makeRequest(path, params, crypto, context)
            http.newCall(request).execute().use { response ->
                val text = response.body?.string().orEmpty()
                val body = runCatching { Json.parseToJsonElement(text) as? JsonObject }.getOrNull()
                val code = body.field("code").int()
                if (loginExpired(response.code, code)) throw NeteaseException.NotSignedIn()
                if (!response.isSuccessful && code == null) throw NeteaseException.Server(response.code, null)
                if (body == null) throw NeteaseException.InvalidResponse()
                Reply(body, code, cookies(response))
            }
        }

    companion object {
        internal fun loginExpired(status: Int, code: Int?) = status == 401 || code == 301 || code == 401

        const val WEB_ORIGIN = "https://music.163.com"
        const val EAPI_ORIGIN = "https://interfacepc.music.163.com"
        /** The official 私人雷达 playlist; NetEase fills it per account. */
        const val RADAR_PLAYLIST_ID = 3_136_952_023L

        private const val WEAPI_USER_AGENT =
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36 Edg/124.0.0.0"
        private const val EAPI_USER_AGENT = "NeteaseMusic 9.0.90/5038 (iPhone; iOS 16.2; zh_CN)"
        private const val CLIENT_OS = "pc"
        private const val CLIENT_APP_VERSION = "3.1.17.204416"
        private const val CLIENT_OS_VERSION = "Microsoft-Windows-10-Professional-build-19045-64bit"
        private const val CLIENT_CHANNEL = "netease"
        private val PROGRESS_CODES = setOf(800, 801, 802, 803)
        private val FORM = "application/x-www-form-urlencoded".toMediaType()

        fun makeRequest(path: String, params: JsonObject, crypto: Crypto, context: Context, nowMs: Long = System.currentTimeMillis()): Request {
            if (!path.startsWith("/api/")) throw NeteaseException.Encryption()
            val endpoint = path.removePrefix("/api/")
            val data = LinkedHashMap<String, JsonElement>(params)
            data["e_r"] = JsonPrimitive(false)
            val builder = Request.Builder()
            val body: String
            when (crypto) {
                Crypto.WEAPI -> {
                    data["csrf_token"] = JsonPrimitive(context.credentials.csrfToken)
                    val payload = NeteaseCrypto.weapi(JsonObject(data).toString())
                    body = "params=${formEncode(payload.params)}&encSecKey=${formEncode(payload.encSecKey)}"
                    builder.url("$WEB_ORIGIN/weapi/$endpoint")
                        .header("Referer", WEB_ORIGIN)
                        .header("User-Agent", WEAPI_USER_AGENT)
                        .header("Cookie", cookieHeader(weapiCookies(context)))
                }
                Crypto.EAPI -> {
                    val header = eapiHeader(context, nowMs)
                    data["header"] = JsonObject(header.mapValues { JsonPrimitive(it.value) })
                    body = "params=${NeteaseCrypto.eapi(path, JsonObject(data).toString())}"
                    builder.url("$EAPI_ORIGIN/eapi/$endpoint")
                        .header("User-Agent", EAPI_USER_AGENT)
                        .header("Cookie", cookieHeader(header))
                }
            }
            return builder.post(body.toRequestBody(FORM)).build()
        }

        /** The cookies the SDK adds to weapi requests on top of the login cookies. */
        fun weapiCookies(context: Context): Map<String, String> {
            val d = context.device
            val c = LinkedHashMap(context.credentials.cookies)
            c["__remember_me"] = "true"
            c["ntes_kaola_ad"] = "1"
            c.putIfAbsent("_ntes_nuid", d.nuid)
            c.putIfAbsent("_ntes_nnid", d.nnid)
            c.putIfAbsent("WNMCID", d.wnmcid)
            c.putIfAbsent("WEVNSM", "1.0.0")
            c.putIfAbsent("osver", CLIENT_OS_VERSION)
            c.putIfAbsent("deviceId", d.deviceId)
            c.putIfAbsent("os", CLIENT_OS)
            c.putIfAbsent("channel", CLIENT_CHANNEL)
            c.putIfAbsent("appver", CLIENT_APP_VERSION)
            c.putIfAbsent("NMTID", d.nmtid)
            return c
        }

        /** eapi sends a fixed set of client fields, both as cookies and inside the encrypted body. */
        fun eapiHeader(context: Context, nowMs: Long): Map<String, String> {
            val c = weapiCookies(context)
            val h = linkedMapOf(
                "osver" to (c["osver"] ?: CLIENT_OS_VERSION),
                "deviceId" to (c["deviceId"] ?: context.device.deviceId),
                "os" to (c["os"] ?: CLIENT_OS),
                "appver" to (c["appver"] ?: CLIENT_APP_VERSION),
                "versioncode" to "140",
                "mobilename" to "",
                "buildver" to (nowMs / 1000).toString(),
                "resolution" to "1920x1080",
                "__csrf" to context.credentials.csrfToken,
                "channel" to (c["channel"] ?: CLIENT_CHANNEL),
                "requestId" to "${nowMs}_${Random.nextInt(0, 1000).toString().padStart(4, '0')}",
            )
            context.credentials.musicU?.let { h["MUSIC_U"] = it }
            c["NMTID"]?.let { h["NMTID"] = it }
            return h
        }

        fun cookieHeader(cookies: Map<String, String>): String =
            cookies.entries.sortedBy { it.key }.joinToString("; ") { "${uriComponentEncode(it.key)}=${uriComponentEncode(it.value)}" }

        /** JavaScript's `encodeURIComponent`. */
        fun uriComponentEncode(value: String): String =
            URLEncoder.encode(value, "UTF-8")
                .replace("+", "%20").replace("%21", "!").replace("%27", "'")
                .replace("%28", "(").replace("%29", ")").replace("%7E", "~")

        /** `application/x-www-form-urlencoded`, as `URLSearchParams` writes it. */
        fun formEncode(value: String): String = URLEncoder.encode(value, "UTF-8") // same set as URLSearchParams

        fun cookies(response: Response): Map<String, String> =
            Cookie.parseAll(response.request.url, response.headers).associate { it.name to it.value }
    }
}
