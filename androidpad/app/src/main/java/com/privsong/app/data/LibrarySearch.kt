package com.privsong.app.data

import java.util.Locale

internal sealed interface SearchMatch {
    data class Song(val value: EmbyAudioItem) : SearchMatch
    data class Album(val value: MusicAlbum) : SearchMatch
    data class Artist(val value: MusicArtist) : SearchMatch
}

internal data class LibrarySearchResults(
    val songs: List<EmbyAudioItem> = emptyList(),
    val albums: List<MusicAlbum> = emptyList(),
    val artists: List<MusicArtist> = emptyList(),
    val suggestions: List<String> = emptyList(),
    val best: SearchMatch? = null,
)

internal fun searchLibrary(library: LibraryState, raw: String): LibrarySearchResults {
    val term = raw.trim().lowercase(Locale.ROOT)
    if (term.isEmpty()) return LibrarySearchResults()
    val tokens = term.split(Regex("\\s+"))
    fun rank(title: String, secondary: String): Int? {
        val name = title.lowercase(Locale.ROOT)
        return when {
            name == term -> 0
            name.startsWith(term) -> 1
            name.contains(term) -> 2
            else -> {
                val fields = "$name ${secondary.lowercase(Locale.ROOT)}"
                if (tokens.all(fields::contains)) 3 else null
            }
        }
    }
    fun <T> ranked(items: List<T>, title: (T) -> String, secondary: (T) -> String): List<Pair<T, Int>> =
        items.mapNotNull { item -> rank(title(item), secondary(item))?.let { item to it } }.sortedBy { it.second }

    val songs = ranked(library.songs, { it.name }, { "${it.album.orEmpty()} ${it.artistLine}" })
    val albums = ranked(library.albums, { it.title }, { it.artist })
    val artists = ranked(library.artists, { it.name }, { "" })
    val matches = listOfNotNull(
        songs.firstOrNull()?.let { SearchMatch.Song(it.first) to it.second },
        artists.firstOrNull()?.let { SearchMatch.Artist(it.first) to it.second },
        albums.firstOrNull()?.let { SearchMatch.Album(it.first) to it.second },
    )
    val suggestions = sequenceOf(
        artists.asSequence().filter { it.second == 1 }.map { it.first.name },
        albums.asSequence().filter { it.second == 1 }.map { it.first.title },
        songs.asSequence().filter { it.second == 1 }.map { it.first.name },
    ).flatten().distinctBy { it.lowercase(Locale.ROOT) }.take(4).toList()
    return LibrarySearchResults(
        songs = songs.take(200).map { it.first },
        albums = albums.take(30).map { it.first },
        artists = artists.take(30).map { it.first },
        suggestions = suggestions,
        best = matches.minByOrNull { it.second }?.takeIf { it.second <= 1 }?.first,
    )
}
