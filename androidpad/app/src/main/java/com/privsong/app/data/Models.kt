package com.privsong.app.data

import com.privsong.app.netease.NeteaseTrack
import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.JsonTransformingSerializer
import java.text.Collator
import java.time.Instant
import java.time.ZoneId
import java.util.Locale
import kotlin.random.Random

/** One JSON configuration for Emby replies and this app's own snapshots. */
val AppJson = Json {
    ignoreUnknownKeys = true
    coerceInputValues = true
    explicitNulls = false
    encodeDefaults = false
}

/** Chinese collation sorts Han characters by pinyin, the order the iOS app's pinyin index gives. */
private val titleCollator = ThreadLocal.withInitial { Collator.getInstance(Locale.CHINA).apply { strength = Collator.PRIMARY } }
val TitleComparator: Comparator<String> = Comparator { a, b -> titleCollator.get()!!.compare(a, b) }

/** Emby sends seven fractional digits; java.time takes up to nine, but needs a zone. */
private fun String?.embyDateMillis(): Long = this?.let { raw ->
    val iso = if (raw.endsWith("Z") || raw.contains('+') || raw.lastIndexOf('-') > 9) raw else raw + "Z"
    runCatching { Instant.parse(iso).toEpochMilli() }.getOrNull()
} ?: 0L

data class ServerSession(
    val serverUrl: String,
    val userId: String,
    val username: String,
    val accessToken: String,
    val kind: ServerKind = ServerKind.EMBY,
) {
    /** Library snapshots, queues and history are kept per server and user. */
    val accountId: String get() = (serverUrl.trimEnd('/') + "#" + userId).hashCode().toUInt().toString(16)
}

@Serializable
data class EmbyAuthResponse(
    @SerialName("User") val user: EmbyUser,
    @SerialName("AccessToken") val accessToken: String,
)

@Serializable
data class EmbyUser(
    @SerialName("Id") val id: String,
    @SerialName("Name") val name: String = "",
)

@Serializable
data class EmbyItemsResponse(
    @SerialName("Items") val items: List<AudioItem> = emptyList(),
    @SerialName("TotalRecordCount") val totalRecordCount: Int? = null,
)

@Serializable
data class EmbyViewsResponse(
    @SerialName("Items") val items: List<EmbyLibraryView> = emptyList(),
)

@Serializable
data class EmbyLibraryView(
    @SerialName("Id") val id: String,
    @SerialName("Name") val name: String = "",
    @SerialName("CollectionType") val collectionType: String? = null,
) {
    private enum class Kind { MUSIC, BOOKS, NON_AUDIO, GENERIC }

    private val kind: Kind
        get() {
            val type = collectionType?.trim()?.lowercase().orEmpty()
            return when (type) {
                "" -> Kind.GENERIC
                "music" -> Kind.MUSIC
                "books", "audiobooks" -> Kind.BOOKS
                "musicvideos", "movies", "tvshows", "homevideos", "photos", "livetv", "playlists",
                "boxsets", "trailers", "games" -> Kind.NON_AUDIO
                else -> Kind.GENERIC
            }
        }

    val hasGenericCollectionType: Boolean get() = kind == Kind.GENERIC

    val isMusicLibrary: Boolean
        get() = when (kind) {
            Kind.MUSIC -> true
            Kind.BOOKS, Kind.NON_AUDIO -> false
            Kind.GENERIC -> name.contains("music", ignoreCase = true) || name.contains("音乐")
        }

    val isAudiobookLibrary: Boolean
        get() = when (kind) {
            Kind.BOOKS -> true
            Kind.NON_AUDIO -> false
            Kind.MUSIC, Kind.GENERIC -> listOf("audiobook", "audio book", "有声书", "听书")
                .any { name.contains(it, ignoreCase = true) }
        }
}

/** `Artists` is normally a list, but some servers and plugins send a single string. */
object LenientStringListSerializer : JsonTransformingSerializer<List<String>>(ListSerializer(String.serializer())) {
    override fun transformDeserialize(element: JsonElement): JsonElement =
        if (element is JsonPrimitive) {
            if (element.isString && element.content.isNotEmpty()) JsonArray(listOf(element)) else JsonArray(emptyList())
        } else element
}

@Serializable
data class EmbyMediaStream(
    @SerialName("Type") val type: String? = null,
    @SerialName("Codec") val codec: String? = null,
    @SerialName("BitRate") val bitRate: Int? = null,
)

@Serializable
data class EmbyMediaSource(
    @SerialName("Id") val id: String? = null,
    @SerialName("Container") val container: String? = null,
    @SerialName("Bitrate") val bitrate: Int? = null,
    @SerialName("MediaStreams") val mediaStreams: List<EmbyMediaStream>? = null,
) {
    val audioStream: EmbyMediaStream?
        get() = mediaStreams?.firstOrNull { it.type.equals("Audio", ignoreCase = true) || it.codec != null }
}

@Serializable
data class EmbyUserData(
    @SerialName("PlayCount") val playCount: Int? = null,
    @SerialName("LastPlayedDate") val lastPlayedDate: String? = null,
    @SerialName("PlaybackPositionTicks") val playbackPositionTicks: Long? = null,
    @SerialName("Played") val played: Boolean? = null,
    @SerialName("IsFavorite") val isFavorite: Boolean? = null,
) {
    val lastPlayedMillis: Long get() = lastPlayedDate.embyDateMillis()
}

@Serializable
data class AudioItem(
    @SerialName("Id") val id: String,
    @SerialName("Name") val name: String = "",
    @SerialName("Album") val album: String? = null,
    @SerialName("AlbumId") val albumId: String? = null,
    @SerialName("AlbumPrimaryImageTag") val albumPrimaryImageTag: String? = null,
    @Serializable(with = LenientStringListSerializer::class)
    @SerialName("Artists") val artists: List<String>? = null,
    @SerialName("AlbumArtist") val albumArtist: String? = null,
    @SerialName("ParentId") val parentId: String? = null,
    @SerialName("PrimaryImageItemId") val primaryImageItemId: String? = null,
    @SerialName("Type") val type: String? = null,
    @SerialName("MediaType") val mediaType: String? = null,
    @SerialName("Container") val container: String? = null,
    @SerialName("Bitrate") val bitrate: Int? = null,
    @SerialName("MediaSources") val mediaSources: List<EmbyMediaSource>? = null,
    @SerialName("IsFolder") val isFolder: Boolean? = null,
    @SerialName("RunTimeTicks") val runTimeTicks: Long? = null,
    @SerialName("IndexNumber") val indexNumber: Int? = null,
    @SerialName("ParentIndexNumber") val parentIndexNumber: Int? = null,
    @SerialName("SortName") val sortName: String? = null,
    @SerialName("ProductionYear") val productionYear: Int? = null,
    @SerialName("ImageTags") val imageTags: Map<String, String>? = null,
    @SerialName("DateCreated") val dateCreated: String? = null,
    @SerialName("UserData") val userData: EmbyUserData? = null,
    @SerialName("ChildCount") val childCount: Int? = null,
    @SerialName("PlaylistItemId") val playlistItemId: String? = null,
    /** Set on NetEase songs only (ids prefixed "netease:"). Kept under a name Emby never sends. */
    @SerialName("PrivSongNetease") val netease: NeteaseTrack? = null,
    /** A track of a whole-disc file: the file itself would play the whole disc. */
    @SerialName("PrivSongCue") val isCue: Boolean = false,
    /** The server still lists it, in a playlist, but has lost its file or keeps it from this account. */
    @SerialName("PrivSongMissing") val isMissing: Boolean = false,
) {
    val isNetease: Boolean get() = netease != null

    val artistLine: String
        get() = artists?.filter { it.isNotBlank() }?.takeIf { it.isNotEmpty() }?.joinToString(", ")
            ?: albumArtist?.takeIf { it.isNotBlank() } ?: "未知艺人"

    val subtitle: String
        get() = listOfNotNull(artistLine, album?.takeIf { it.isNotBlank() }).joinToString(" - ")

    val durationMs: Long get() = (runTimeTicks ?: 0L) / 10_000L

    val isAudio: Boolean
        get() = type.equals("Audio", true) || type.equals("AudioBook", true) || mediaType.equals("Audio", true)

    val isAudiobookAudio: Boolean get() = type.equals("AudioBook", true)

    val isFavorite: Boolean get() = userData?.isFavorite == true

    val albumTitle: String get() = album?.takeIf { it.isNotBlank() } ?: "未知专辑"

    /** Emby's AlbumId, else title plus album artist so same-named albums by different artists stay apart. */
    val albumGroupId: String
        get() = albumId?.takeIf { it.isNotBlank() } ?: (albumTitle + "\u001F" + (albumArtist ?: ""))

    val dateCreatedMillis: Long
        get() = dateCreated.embyDateMillis()

    /** The file's format, lowercased ("flac", "mp3"), from the item or its first media source. */
    val audioFormat: String?
        get() = listOf(container, mediaSources?.firstOrNull()?.container, mediaSources?.firstOrNull()?.audioStream?.codec)
            .firstOrNull { !it.isNullOrBlank() }
            ?.split(",")?.first()?.trim()?.lowercase()

    val sourceBitrate: Int?
        get() = listOf(bitrate, mediaSources?.firstOrNull()?.bitrate, mediaSources?.firstOrNull()?.audioStream?.bitRate)
            .firstOrNull { it != null && it > 0 }

    /** 「flac 1411k」, 「mp3 320k」, shown under a song row's time. */
    val qualityTag: String?
        get() {
            netease?.let { n -> return n.bitrate?.let { "mp3 ${it / 1000}k" } }
            val kbps = sourceBitrate?.let { "${maxOf((it / 1000.0).toInt(), 1)}k" }
            return listOfNotNull(audioFormat, kbps).takeIf { it.isNotEmpty() }?.joinToString(" ")
        }

    /** The tags shown next to a song: its quality, then 「VIP」 for NetEase VIP songs. */
    val infoTags: List<String>
        get() = listOfNotNull(qualityTag, "VIP".takeIf { netease?.isVip == true })

    fun matchesSearch(term: String): Boolean =
        name.contains(term, true) || album?.contains(term, true) == true || artistLine.contains(term, true)

    val audiobookGroupId: String
        get() = listOf(albumId, album, parentId, primaryImageItemId).firstOrNull { !it.isNullOrBlank() } ?: id
    val audiobookTitle: String get() = listOf(album, name).firstOrNull { !it.isNullOrBlank() } ?: "未知有声书"
    val audiobookAuthor: String
        get() = listOf(albumArtist, artists?.joinToString(", ")).firstOrNull { !it.isNullOrBlank() } ?: "未知作者"

    companion object {
        /** Disc, then track, then name: the order tracks appear on the album. */
        val TrackOrder: Comparator<AudioItem> = compareBy<AudioItem>(
            { it.parentIndexNumber ?: Int.MAX_VALUE },
            { it.indexNumber ?: Int.MAX_VALUE },
        ).thenComparator { a, b -> TitleComparator.compare(a.sortName ?: a.name, b.sortName ?: b.name) }
    }
}

data class MusicAlbum(val id: String, val title: String, val artist: String, val songs: List<AudioItem>) {
    val representativeSong: AudioItem? get() = songs.firstOrNull()
    val yearText: String get() = songs.mapNotNull { it.productionYear }.minOrNull()?.toString() ?: ""
}

data class MusicArtist(val id: String, val name: String, val songs: List<AudioItem>) {
    val representativeSong: AudioItem? get() = songs.firstOrNull()
}

data class Audiobook(val id: String, val title: String, val author: String, val episodes: List<AudioItem>) {
    val representativeEpisode: AudioItem? get() = episodes.firstOrNull()
}

@Serializable
data class MusicPlaylist(
    val id: String,
    val name: String,
    val songCount: Int? = null,
    val imageTag: String? = null,
)

fun List<AudioItem>.musicAlbums(): List<MusicAlbum> =
    groupBy { it.albumGroupId }.map { (groupId, songs) ->
        val sorted = songs.sortedWith(AudioItem.TrackOrder)
        val first = sorted.first()
        MusicAlbum(
            id = groupId,
            title = first.albumTitle,
            artist = first.albumArtist?.takeIf { it.isNotBlank() } ?: first.artistLine,
            songs = sorted,
        )
    }.sortedWith(compareBy(TitleComparator) { it: MusicAlbum -> it.title }.thenBy(TitleComparator) { it.artist })

fun List<AudioItem>.musicArtists(): List<MusicArtist> {
    val grouped = LinkedHashMap<String, MutableList<AudioItem>>()
    for (song in this) {
        val names = song.artists?.filter { it.isNotBlank() }?.takeIf { it.isNotEmpty() }
            ?: listOf(song.albumArtist?.takeIf { it.isNotBlank() } ?: "未知艺人")
        for (name in names) grouped.getOrPut(name) { mutableListOf() }.add(song)
    }
    return grouped.map { (name, songs) -> MusicArtist(name, name, songs) }.sortedWith(compareBy(TitleComparator) { it.name })
}

fun List<AudioItem>.audiobooks(): List<Audiobook> =
    groupBy { it.audiobookGroupId }.map { (groupId, episodes) ->
        val sorted = episodes.sortedWith(AudioItem.TrackOrder)
        val first = sorted.first()
        Audiobook(groupId, first.audiobookTitle, first.audiobookAuthor, sorted)
    }.sortedWith(compareBy(TitleComparator) { it.title })

fun Long.clockText(): String {
    if (this <= 0) return "0:00"
    val total = (this + 500) / 1000
    return "${total / 60}:${(total % 60).toString().padStart(2, '0')}"
}

/** Streaming quality, as in the iOS app's settings. null bitrate = the original file, no transcode. */
enum class PlaybackQuality(val title: String, val bitrate: Int?) {
    LOSSLESS("无损（不转码）", null),
    VERY_HIGH("极高 (320 kbps)", 320_000),
    HIGH("较高 (256 kbps)", 256_000),
    STANDARD("标准 (192 kbps)", 192_000),
    LOW("较低 (128 kbps)", 128_000),
}

/** Snapshot of everything the library screens show, kept on disk so a cold start shows it at once. */
@Serializable
data class LibrarySnapshot(
    val songs: List<AudioItem> = emptyList(),
    val audiobookEpisodes: List<AudioItem> = emptyList(),
    val playlists: List<MusicPlaylist> = emptyList(),
    val randomSongs: List<AudioItem> = emptyList(),
    val recentlyAdded: List<AudioItem> = emptyList(),
    /** The server can be browsed by folder. */
    val hasFolders: Boolean = true,
    val savedAt: Long = 0L,
    val recommendationDay: String? = null,
)

internal fun AudioItem.withFavorite(favorite: Boolean): AudioItem =
    copy(userData = (userData ?: EmbyUserData()).copy(isFavorite = favorite))

/** The snapshot with hearts set or taken off, by song ID, in every list that holds the song. */
internal fun LibrarySnapshot.withFavorites(changes: Map<String, Boolean>): LibrarySnapshot {
    if (changes.isEmpty()) return this
    fun List<AudioItem>.changed() = map { item -> changes[item.id]?.let(item::withFavorite) ?: item }
    return copy(
        songs = songs.changed(),
        audiobookEpisodes = audiobookEpisodes.changed(),
        randomSongs = randomSongs.changed(),
        recentlyAdded = recentlyAdded.changed(),
    )
}

/** The library as just fetched. Parts that couldn't be fetched stay as they were in [previous]. */
internal fun LibraryContent.toSnapshot(previous: LibrarySnapshot, now: Long): LibrarySnapshot = LibrarySnapshot(
    songs = songs,
    audiobookEpisodes = audiobookEpisodes ?: previous.audiobookEpisodes,
    playlists = playlists ?: previous.playlists,
    recentlyAdded = recentlyAdded ?: previous.recentlyAdded,
    hasFolders = hasFolders ?: previous.hasFolders,
    // Not a whole refresh: coming back to the app tries again rather than waiting for hours.
    savedAt = if (isPartial) previous.savedAt else now,
)

internal fun LibrarySnapshot.withDailyRecommendations(
    previous: LibrarySnapshot,
    day: String,
    accountId: String,
    zone: ZoneId = ZoneId.systemDefault(),
): LibrarySnapshot {
    if (songs.isEmpty()) return copy(randomSongs = emptyList(), recommendationDay = null)
    // The old snapshot only recorded its save time. Keep today's existing picks on upgrade.
    val previousDay = previous.recommendationDay ?: previous.savedAt.takeIf { it > 0L }
        ?.let { Instant.ofEpochMilli(it).atZone(zone).toLocalDate().toString() }
    val sameDay = previousDay == day && previous.randomSongs.isNotEmpty()
    val selected = if (sameDay && songs === previous.songs) {
        previous.randomSongs
    } else if (sameDay) {
        val byId = songs.associateBy { it.id }
        previous.randomSongs.mapNotNull { byId[it.id] }
    } else {
        emptyList()
    }
    val picks = selected.ifEmpty { songs.shuffled(Random(31 * accountId.hashCode() + day.hashCode())).take(50) }
    return copy(randomSongs = picks, recommendationDay = day)
}

@Suppress("unused")
private val keepSerializer: KSerializer<LibrarySnapshot> = LibrarySnapshot.serializer()
