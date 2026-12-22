package com.privsong.app

import com.privsong.app.data.EmbyAudioItem
import com.privsong.app.data.EmbyClient
import com.privsong.app.data.EmbySession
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
        val exact = EmbyAudioItem(id = "2", name = "Love", album = "Live")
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
        val song = EmbyAudioItem(id = "old", name = "Old")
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
        val session = EmbySession("http://localhost/", "test", "test", "test")
        val previous = LibrarySnapshot(
            audiobookEpisodes = listOf(EmbyAudioItem(id = "episode", type = "AudioBook")),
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
    fun heartsChangeInEveryListThatHoldsTheSong() {
        val song = EmbyAudioItem(id = "song", userData = EmbyUserData(playCount = 3))
        val episode = EmbyAudioItem(id = "episode", type = "AudioBook")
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
        val session = EmbySession("http://localhost/", "test", "test", "test")
        val result = runCatching { EmbyClient(http, "test").replacePlaylistSongs(session, "playlist", listOf("a", "b", "a"), listOf("c", "b")) }
        assertTrue(result.exceptionOrNull() is IOException)
        assertEquals(listOf("a", "b", "a"), ids)
        assertEquals(listOf("remove", "append", "remove", "append"), operations)
    }
}
