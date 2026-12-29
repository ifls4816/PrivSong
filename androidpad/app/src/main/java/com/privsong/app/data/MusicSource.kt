package com.privsong.app.data

import android.util.Log
import kotlinx.coroutines.CancellationException
import java.io.IOException
import java.util.UUID

/** The kinds of server an account can be on. The names are stored with the session. */
enum class ServerKind(val title: String, val addressHint: String) {
    FNOS("飞牛音乐", "http://192.168.1.5:5666"),
    EMBY("Emby", "https://music.example.com"),
}

/** What a kind of server can do; the screens hide the rest. */
data class SourceFeatures(
    /** Tracks in a playlist can be put in an order of one's own. */
    val ordersPlaylists: Boolean,
    /** The server keeps how far an audiobook has been heard, for other devices to go on from. */
    val keepsPositions: Boolean,
    val playlistNameLimit: Int,
)

sealed class ServerException(message: String) : IOException(message) {
    class InvalidUrl : ServerException("服务器地址无效")
    class InvalidCredentials : ServerException("用户名或密码错误")
    class Unauthorized : ServerException("登录已过期")
    class Server(val status: Int) : ServerException("服务器返回错误 $status")
    /** The server understood the request and turned it down. */
    class Rejected(message: String) : ServerException(message)
    class NoPlayableLibrary(names: List<String>) :
        ServerException("没有找到音乐或有声书资料库" + if (names.isEmpty()) "" else "（${names.joinToString()}）")
}

/**
 * What the first screens need, fetched together after sign-in and on every refresh. A part that
 * couldn't be fetched is null, which is not the same as the server having none of it.
 */
data class LibraryContent(
    val songs: List<AudioItem>,
    val audiobookEpisodes: List<AudioItem>?,
    val playlists: List<MusicPlaylist>?,
    val recentlyAdded: List<AudioItem>?,
    val hasFolders: Boolean? = true,
) {
    val isPartial: Boolean
        get() = audiobookEpisodes == null || playlists == null || recentlyAdded == null || hasFolders == null
}

/** Null when [part] of the library couldn't be fetched: the songs still show without it. */
internal suspend fun <T> orNull(part: String, fetch: suspend () -> T): T? = try {
    fetch()
} catch (e: CancellationException) {
    throw e
} catch (e: Exception) {
    Log.w("MusicSource", "$part not fetched", e)
    null
}

/** One address a song can be played from. */
data class StreamCandidate(val url: String, val isHls: Boolean)

/** Lyrics the server keeps, as LRC or plain text. A positive offset makes them appear earlier. */
data class ServerLyrics(val text: String, val offsetMs: Long = 0)

/**
 * HEARD comes once for each play, when the song really begins to sound. Emby works that out from the
 * others; fnOS wants to hear of nothing else.
 */
enum class PlaybackEvent { STARTED, HEARD, PROGRESS, STOPPED }

/**
 * A music server. Every call takes the session it is for, so one that finishes after the account
 * changed can't act on the new one. Songs keep the Emby item's shape whichever server they are from:
 * that is what saved libraries and queues hold.
 */
interface MusicSource {
    val kind: ServerKind
    val features: SourceFeatures

    suspend fun authenticate(server: String, username: String, password: String): ServerSession
    /** Ends what the server still does for the session, then the login itself, where that takes asking. */
    suspend fun signOut(session: ServerSession) {}
    /** Asks for something that takes only a login: [ServerException.Unauthorized] when it is no longer good. */
    suspend fun checkLogin(session: ServerSession)

    suspend fun libraryContent(session: ServerSession): LibraryContent
    suspend fun searchSongs(session: ServerSession, term: String, limit: Int = 50): List<AudioItem>
    suspend fun favoriteSongs(session: ServerSession): List<AudioItem>
    suspend fun setFavorite(session: ServerSession, itemId: String, favorite: Boolean)
    /** The episodes again, with the positions the server has for them. */
    suspend fun audiobookEpisodes(session: ServerSession, ids: List<String>): List<AudioItem>

    /** Everything in a playlist, in its order. */
    suspend fun playlistEntries(session: ServerSession, playlistId: String): List<AudioItem>
    suspend fun createPlaylist(session: ServerSession, name: String): MusicPlaylist
    suspend fun renamePlaylist(session: ServerSession, id: String, name: String)
    suspend fun deletePlaylist(session: ServerSession, id: String)
    /** Fails without changing anything when the playlist no longer holds [expected]. */
    suspend fun replacePlaylistSongs(session: ServerSession, id: String, expected: List<String>, replacement: List<String>)

    /** The folders the music libraries start at. */
    suspend fun musicFolders(session: ServerSession): List<AudioItem>
    suspend fun folderChildren(session: ServerSession, parentId: String): List<AudioItem>

    /** Null when the server keeps no lyrics for the song; its file may still carry some. */
    suspend fun lyrics(session: ServerSession, item: AudioItem): ServerLyrics?
    /** The original file, for reading its tags. */
    fun originalFileUrl(session: ServerSession, item: AudioItem): String?

    /** Where to play [item] from, best first. A null [bitrate] asks for the original quality. */
    fun streamCandidates(session: ServerSession, item: AudioItem, bitrate: Int?, playSessionId: String): List<StreamCandidate>
    /**
     * Called on the player's loading thread before each request it makes, so it may block: a server
     * that has to be asked for a transcode first is asked here.
     */
    fun prepareStream(session: ServerSession, url: String) {}
    /** Lets go of what the server prepared for every song but [keep]. */
    fun releaseStreams(session: ServerSession, keep: Set<String>) {}
    suspend fun reportPlayback(
        session: ServerSession, event: PlaybackEvent, item: AudioItem, playSessionId: String, transcoding: Boolean,
        positionMs: Long, isPaused: Boolean,
    )

    fun imageUrl(session: ServerSession, item: AudioItem, size: Int = 400): String?
    fun imageUrl(session: ServerSession, playlist: MusicPlaylist, size: Int = 400): String?
}

fun newPlaySessionId(): String = UUID.randomUUID().toString().replace("-", "")

/** Whether a stream limited to [bitrate], null for none, takes a transcode: a song that is within the limit doesn't. */
internal fun isOverLimit(item: AudioItem, bitrate: Int?): Boolean =
    bitrate != null && item.sourceBitrate.let { it == null || it > bitrate }

/**
 * Formats Android 8.1's decoders don't take (the Tmall Genie CC has FLAC, AAC, MP3, Opus and
 * Vorbis, but no ALAC): those go straight to the server's transcode instead of failing first.
 */
internal fun needsTranscode(item: AudioItem): Boolean {
    val codec = (item.mediaSources?.firstOrNull()?.audioStream?.codec ?: item.audioFormat)?.lowercase() ?: return false
    return codec in setOf("alac", "ape", "dsf", "dff", "dsd", "wma", "wmav2", "tta", "wv", "mpc")
}
