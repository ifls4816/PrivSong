package com.privsong.app

import com.privsong.app.data.AudioItem
import com.privsong.app.data.EmbyClient
import com.privsong.app.data.ServerSession
import com.privsong.app.data.EmbyUserData
import com.privsong.app.data.LibrarySnapshot
import com.privsong.app.data.LibraryState
import com.privsong.app.data.MusicPlaylist
import com.privsong.app.data.SearchMatch
import com.privsong.app.data.musicAlbums
import com.privsong.app.data.musicArtists
import com.privsong.app.data.orderedPlaylists
import com.privsong.app.data.recentlyPlayed
import com.privsong.app.data.searchLibrary
import com.privsong.app.data.toSnapshot
import com.privsong.app.data.withFavorites
import kotlinx.coroutines.runBlocking
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException

class LibraryManagementTest {
    @Test
    fun exactMatchBeatsPrefixAndSuggestionsDoNotDuplicateNames() {
        val exact = AudioItem(id = "2", name = "Love", album = "Live")
        val first = exact.copy(id = "1", name = "Love Again")
        val duplicate = first.copy(id = "3", name = "LOVE AGAIN")
        val songs = listOf(first, duplicate, exact)
        val library = LibraryState(LibrarySnapshot(songs = songs), songs.musicAlbums(), songs.musicArtists())
        val result = searchLibrary(library, " LOVE ")
        assertEquals(SearchMatch.Song(exact), result.best)
        assertEquals(exact, result.songs.first())
        assertEquals(listOf("Love Again"), result.suggestions)
    }

    @Test
    fun historyAndPlaylistOrderingIgnoreMissingIds() {
        val song = AudioItem(id = "old", name = "Old")
        val newer = song.copy(id = "new", userData = EmbyUserData(lastPlayedDate = "2026-12-09T09:00:00Z"))
        assertEquals(listOf(song, newer), listOf(newer, song).recentlyPlayed(listOf("missing", "old")))
        val first = MusicPlaylist("p1", "First")
        val second = MusicPlaylist("p2", "Second")
        assertEquals(listOf(second, first), orderedPlaylists(listOf(first, second), listOf("deleted", "p2")))
    }

    @Test
    fun partsOfTheLibraryThatFailKeepWhatWasThere() = runBlocking {
        var failing = true
        val http = OkHttpClient.Builder().addInterceptor { chain ->
            val url = chain.request().url
            val isPlaylists = url.queryParameter("IncludeItemTypes") == "Playlist"
            val isBooks = url.queryParameter("ParentId") == "books"
            val body = when {
                url.encodedPath.endsWith("/Views") -> "{\"Items\":[{\"Id\":\"music\",\"CollectionType\":\"music\"}," +
                    "{\"Id\":\"books\",\"CollectionType\":\"books\"}]}"
                isPlaylists || isBooks -> "{\"Items\":[]}"
                else -> "{\"Items\":[{\"Id\":\"song\",\"Name\":\"Song\",\"Type\":\"Audio\"}]}"
            }
            val status = if (failing && (isPlaylists || isBooks)) 500 else 200
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(status).message(status.toString())
                .body(body.toResponseBody("application/json".toMediaType())).build()
        }.build()
        val client = EmbyClient(http, "test")
        val session = ServerSession("http://localhost/", "test", "test", "test")
        val previous = LibrarySnapshot(
            audiobookEpisodes = listOf(AudioItem(id = "episode", type = "AudioBook")),
            playlists = listOf(MusicPlaylist("p1", "Mix")),
            savedAt = 1_000L,
        )

        val partial = client.libraryContent(session)
        assertTrue(partial.isPartial)
        assertNull(partial.playlists)
        assertNull(partial.audiobookEpisodes)
        val kept = partial.toSnapshot(previous, now = 2_000L)
        assertEquals(listOf("song"), kept.songs.map { it.id })
        assertEquals(previous.playlists, kept.playlists)
        assertEquals(previous.audiobookEpisodes, kept.audiobookEpisodes)
        assertEquals("Not a whole refresh", 1_000L, kept.savedAt)

        // A server that answers with none of them is believed.
        failing = false
        val whole = client.libraryContent(session)
        assertFalse(whole.isPartial)
        val emptied = whole.toSnapshot(previous, now = 2_000L)
        assertTrue(emptied.playlists.isEmpty())
        assertTrue(emptied.audiobookEpisodes.isEmpty())
        assertEquals(2_000L, emptied.savedAt)
    }

    @Test
    fun embyIsAskedForATranscodeOnlyWhereItTakesOne() {
        val session = ServerSession("http://localhost/", "test", "test", "test")
        fun streams(song: AudioItem, bitrate: Int?) = EmbyClient(OkHttpClient(), "test").streamCandidates(session, song, bitrate, "play")
            .map { if (it.isHls) "hls" + it.url.substringAfter("&AudioBitRate=").substringBefore('&') else it.url.substringBefore('?').substringAfterLast('/') }
        val mp3 = AudioItem(id = "song", container = "mp3", bitrate = 192_000)
        assertEquals(listOf("stream", "Download", "hls320000"), streams(mp3, null))
        assertEquals(listOf("stream", "Download", "hls192000"), streams(mp3, 192_000))
        assertEquals(listOf("hls128000", "stream", "Download"), streams(mp3, 128_000))
        assertEquals("One of unknown size may be over", "hls320000", streams(mp3.copy(bitrate = null), 320_000).first())
        assertEquals("One no device decodes", "hls320000", streams(mp3.copy(container = "wma"), null).first())
    }

    @Test
    fun heartsChangeInEveryListThatHoldsTheSong() {
        val song = AudioItem(id = "song", userData = EmbyUserData(playCount = 3))
        val episode = AudioItem(id = "episode", type = "AudioBook")
        val snapshot = LibrarySnapshot(songs = listOf(song, song.copy(id = "other")), audiobookEpisodes = listOf(episode),
            randomSongs = listOf(song), recentlyAdded = listOf(song))

        val liked = snapshot.withFavorites(mapOf("song" to true, "episode" to true))
        assertTrue((liked.randomSongs + liked.recentlyAdded + liked.audiobookEpisodes).all { it.isFavorite })
        assertEquals(listOf(true, false), liked.songs.map { it.isFavorite })
        assertEquals("Play data stays", 3, liked.songs.first().userData?.playCount)
        assertFalse(liked.withFavorites(mapOf("episode" to false)).audiobookEpisodes.single().isFavorite)
    }

    @Test
    fun failedReplacementRestoresDuplicateEntriesInOriginalOrder() = runBlocking {
        val ids = mutableListOf("a", "b", "a")
        val operations = mutableListOf<String>()
        var rejectNextAppend = true
        val http = OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request()
            val body: String
            var status = 200
            when (request.method) {
                "GET" -> {
                    body = "{\"Items\":[" + ids.mapIndexed { index, id ->
                        "{\"Id\":\"$id\",\"PlaylistItemId\":\"entry-$index\",\"Type\":\"Audio\"}"
                    }.joinToString(",") + "]}"
                }
                "DELETE" -> {
                    operations += "remove"
                    val positions = request.url.queryParameter("EntryIds").orEmpty().split(',')
                        .map { it.removePrefix("entry-").toInt() }.sortedDescending()
                    positions.forEach { ids.removeAt(it) }
                    body = ""
                }
                else -> {
                    operations += "append"
                    val additions = request.url.queryParameter("Ids").orEmpty().split(',')
                    if (rejectNextAppend) {
                        ids += additions.first()
                        rejectNextAppend = false
                        status = 500
                    } else ids += additions
                    body = ""
                }
            }
            Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(status).message(status.toString())
                .body(body.toResponseBody("application/json".toMediaType())).build()
        }.build()
        val session = ServerSession("http://localhost/", "test", "test", "test")
        val result = runCatching { EmbyClient(http, "test").replacePlaylistSongs(session, "playlist", listOf("a", "b", "a"), listOf("c", "b")) }
        assertTrue(result.exceptionOrNull() is IOException)
        assertEquals(listOf("a", "b", "a"), ids)
        assertEquals(listOf("remove", "append", "remove", "append"), operations)
    }
}
