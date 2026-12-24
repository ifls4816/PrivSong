package com.privsong.app.netease

import com.privsong.app.data.EmbyAudioItem
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/** Where a NetEase song was listed. The stream is requested under that entry point's scene. */
@Serializable
enum class NeteaseSource(val trialMode: Int, val title: String) {
    @SerialName("daily") DAILY(35, "每日推荐"),
    @SerialName("radar") RADAR(37, "私人雷达"),
    @SerialName("likes") LIKES(43, "我喜欢的"),
}

/** The NetEase part of a queue item; Emby songs don't carry it. */
@Serializable
data class NeteaseTrack(
    val songId: String,
    val source: NeteaseSource,
    val coverUrl: String? = null,
    val isVip: Boolean = false,
    /** Bitrate the stream is requested at (`NeteaseStreamLevel.PREFERRED`), in bits per second. */
    val bitrate: Int? = null,
) {
    fun artworkUrl(size: Int): String? {
        val url = coverUrl?.toHttpUrlOrNull() ?: return null
        return url.newBuilder().removeAllQueryParameters("param").addQueryParameter("param", "${size}y$size").build().toString()
    }
}

const val NETEASE_ID_PREFIX = "netease:"

/** The MP3 qualities songs are requested at. */
enum class NeteaseStreamLevel(val apiName: String, val maxBitrate: Int) {
    STANDARD("standard", 128_000),
    EXHIGH("exhigh", 320_000);

    companion object {
        /** 极高: the best NetEase streams without VIP. */
        val PREFERRED = EXHIGH
    }
}

// ---- Lenient JSON helpers: NetEase sends some numbers as strings, and nulls anywhere ----

internal fun JsonElement?.obj(): JsonObject? = this as? JsonObject
internal fun JsonElement?.arr(): JsonArray? = this as? JsonArray
internal fun JsonObject?.field(key: String): JsonElement? = this?.get(key)?.takeUnless { it is JsonNull }

internal fun JsonElement?.str(): String? = (this as? JsonPrimitive)?.takeIf { it.isString }?.content

internal fun JsonElement?.long(): Long? {
    val p = this as? JsonPrimitive ?: return null
    if (p is JsonNull) return null
    return p.content.toLongOrNull() ?: p.content.toDoubleOrNull()?.takeIf { it.isFinite() }?.toLong()
}

internal fun JsonElement?.int(): Int? = long()?.let { it.coerceIn(Int.MIN_VALUE.toLong(), Int.MAX_VALUE.toLong()).toInt() }

/** A song as NetEase lists it, in either the current (`ar`/`al`/`dt`) or the older field names. */
data class NeteaseSong(
    val id: Long,
    val name: String?,
    val artistNames: List<String>,
    val albumName: String?,
    val picUrl: String?,
    val durationMs: Long,
    val isVip: Boolean,
    /** The best quality the song is kept at, capped at the preferred level's bitrate. */
    val streamBitrate: Int?,
) {
    fun toItem(source: NeteaseSource): EmbyAudioItem = EmbyAudioItem(
        id = NETEASE_ID_PREFIX + id,
        name = name?.trim()?.takeIf { it.isNotEmpty() } ?: "未知歌曲",
        album = albumName?.trim()?.takeIf { it.isNotEmpty() },
        artists = artistNames,
        albumArtist = artistNames.firstOrNull(),
        type = "Audio",
        mediaType = "Audio",
        isFolder = false,
        runTimeTicks = if (durationMs > 0) durationMs * 10_000 else null,
        netease = NeteaseTrack(id.toString(), source, picUrl, isVip, streamBitrate),
    )

    companion object {
        /** Null for an entry without a usable ID. */
        fun parse(element: JsonElement?): NeteaseSong? {
            val o = element.obj() ?: return null
            val id = o.field("id").long()?.takeIf { it > 0 } ?: return null
            val artists = (o.field("ar") ?: o.field("artists")).arr().orEmpty()
                .mapNotNull { it.obj().field("name").str()?.trim()?.takeIf(String::isNotEmpty) }
            val album = (o.field("al") ?: o.field("album")).obj()
            val fee = o.field("fee").int() ?: o.field("privilege").obj().field("fee").int()
            val cap = NeteaseStreamLevel.PREFERRED.maxBitrate
            val bitrate = listOf("l", "m", "h")
                .mapNotNull { o.field(it).obj().field("br").int() }
                .filter { it > 0 }
                .maxOfOrNull { minOf(it, cap) }
            return NeteaseSong(
                id = id,
                name = o.field("name").str(),
                artistNames = artists,
                albumName = album.field("name").str(),
                picUrl = album.field("picUrl").str(),
                durationMs = o.field("dt").long() ?: o.field("duration").long() ?: 0,
                isVip = fee == 1,
                streamBitrate = bitrate,
            )
        }

        fun parseList(element: JsonElement?): List<NeteaseSong>? = element.arr()?.mapNotNull { parse(it) }
    }
}

/** One entry of `song/enhance/player/url/v1`. */
data class NeteaseSongUrl(val id: Long, val url: String?, val code: Int?, val timeMs: Long?, val hasFreeTrialInfo: Boolean) {
    companion object {
        fun parse(element: JsonElement?): NeteaseSongUrl? {
            val o = element.obj() ?: return null
            return NeteaseSongUrl(
                id = o.field("id").long() ?: 0,
                url = o.field("url").str(),
                code = o.field("code").int(),
                timeMs = o.field("time").long(),
                // Any object here, even an empty one, marks a preview clip.
                hasFreeTrialInfo = o.field("freeTrialInfo") is JsonObject,
            )
        }
    }
}

/** What NetEase allows for one stream request. */
data class NeteasePlayback(val kind: Kind, val url: String?, val durationMs: Long?) {
    enum class Kind { FULL, TRIAL, UNAVAILABLE }

    companion object {
        val UNAVAILABLE = NeteasePlayback(Kind.UNAVAILABLE, null, null)

        fun classify(item: NeteaseSongUrl?, songDurationMs: Long): NeteasePlayback {
            if (item == null || (item.code ?: 200) != 200) return UNAVAILABLE
            val raw = item.url ?: return UNAVAILABLE
            val uri = runCatching { java.net.URI(raw) }.getOrNull() ?: return UNAVAILABLE
            val scheme = uri.scheme?.lowercase()
            if (scheme != "http" && scheme != "https") return UNAVAILABLE
            if (uri.port != -1 || uri.userInfo != null) return UNAVAILABLE
            val host = uri.host?.lowercase() ?: return UNAVAILABLE
            if (!isNeteaseMediaHost(host)) return UNAVAILABLE
            val streamMs = item.timeMs ?: 0
            // A stream more than 5 s shorter than the song is a clip even without freeTrialInfo.
            val shortened = streamMs > 0 && songDurationMs > 0 && songDurationMs - streamMs > 5_000
            val kind = if (item.hasFreeTrialInfo || shortened) Kind.TRIAL else Kind.FULL
            return NeteasePlayback(kind, raw, streamMs.takeIf { it > 0 })
        }

        fun isNeteaseMediaHost(host: String): Boolean =
            listOf("126.net", "127.net", "music.163.com").any { host == it || host.endsWith(".$it") }
    }
}

sealed class NeteaseException(message: String) : Exception(message) {
    class Encryption : NeteaseException("无法生成云音乐请求。")
    /** NetEase said the login is no longer valid (code 301 or 401). The only error that signs out. */
    class NotSignedIn : NeteaseException("云音乐登录已失效，请重新扫码登录。")
    /** The account request came back without an account; risk control answers like that too. */
    class MissingLikes : NeteaseException("未找到「我喜欢的」歌单，请重试或重新扫码登录。")
    class AccountUnavailable : NeteaseException("暂时无法读取云音乐账号信息，请稍后重试。")
    class InvalidResponse : NeteaseException("云音乐返回了无法识别的数据。")
    class Server(val code: Int, detail: String?) :
        NeteaseException(if (detail.isNullOrEmpty()) "云音乐返回错误 $code。" else "云音乐返回错误 $code：$detail")
}

/** Login cookies (`MUSIC_U`, `__csrf`, ...). Kept encrypted with a Keystore key. */
@Serializable
data class NeteaseCredentials(val cookies: Map<String, String> = emptyMap()) {
    val musicU: String? get() = cookies["MUSIC_U"]?.takeIf { it.isNotEmpty() }
    val csrfToken: String get() = cookies["__csrf"] ?: ""
}

/** Per-install identity cookies the official clients send. Generated once and kept. */
@Serializable
data class NeteaseDevice(val deviceId: String, val nuid: String, val nnid: String, val wnmcid: String, val nmtid: String) {
    companion object {
        fun generate(nowMs: Long = System.currentTimeMillis()): NeteaseDevice {
            val random = java.security.SecureRandom()
            fun hex(count: Int, upper: Boolean) = with(NeteaseCrypto) { ByteArray(count).also(random::nextBytes).toHex(upper) }
            val nuid = hex(32, false)
            val prefix = buildString { repeat(6) { append('a' + random.nextInt(26)) } }
            return NeteaseDevice(
                deviceId = hex(26, true),
                nuid = nuid,
                nnid = "$nuid,$nowMs",
                wnmcid = "$prefix.$nowMs.01.0",
                nmtid = "00O" + hex(19, false),
            )
        }
    }
}

@Serializable
data class NeteaseProfile(val userId: Long, val nickname: String, val avatarUrl: String? = null)
