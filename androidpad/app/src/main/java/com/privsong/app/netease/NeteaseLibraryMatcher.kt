package com.privsong.app.netease

import android.os.Build
import com.privsong.app.data.EmbyAudioItem
import java.text.Normalizer

/**
 * A NetEase list ready to show: [songs] in order, [unavailableIds] marking rows that can't be
 * played and [libraryIds] the songs swapped in from the Emby library.
 */
data class NeteaseSongList(
    val songs: List<EmbyAudioItem>,
    val unavailableIds: Set<String> = emptySet(),
    val libraryIds: Set<String> = emptySet(),
) {
    /** What plays when the list is played: everything but the unavailable songs. */
    val playableSongs: List<EmbyAudioItem> =
        if (unavailableIds.isEmpty()) songs else songs.filter { it.id !in unavailableIds }

    companion object {
        /**
         * VIP songs are swapped for their library song, or kept and marked unavailable when
         * [librarySong] has none. A library song two NetEase songs match is listed once, and
         * [excluded] songs (deleted from the server) count as missing.
         */
        fun resolving(songs: List<EmbyAudioItem>, excluded: Set<String>, librarySong: (EmbyAudioItem) -> EmbyAudioItem?): NeteaseSongList {
            val list = ArrayList<EmbyAudioItem>(songs.size)
            val unavailable = HashSet<String>()
            val fromLibrary = HashSet<String>()
            val listed = HashSet<String>()
            for (song in songs) {
                if (song.netease?.isVip != true) {
                    if (listed.add(song.id)) list += song
                    continue
                }
                val match = librarySong(song)?.takeIf { it.id !in excluded }
                if (match != null) {
                    if (listed.add(match.id)) { list += match; fromLibrary += match.id }
                } else if (listed.add(song.id)) {
                    list += song; unavailable += song.id
                }
            }
            return NeteaseSongList(list, unavailable, fromLibrary)
        }
    }
}

/**
 * Finds NetEase songs in the Emby library: the same title (ignoring case, width, spaces,
 * punctuation and, on Android 10+, Traditional versus Simplified Chinese; then also without
 * bracketed parts such as 「(Live)」) and at least one shared artist.
 */
class NeteaseLibraryMatcher(library: List<EmbyAudioItem>) {
    class SongKeys(song: EmbyAudioItem) {
        val title = key(song.name)
        val baseTitle = withoutBrackets(song.name).let { if (it == song.name) title else key(it) }
        val artists = artistKeys(song.artists.orEmpty() + listOfNotNull(song.albumArtist))
    }

    private class Candidate(val song: EmbyAudioItem, val artists: Set<String>)

    private val byTitle = HashMap<String, MutableList<Candidate>>()
    private val byBaseTitle = HashMap<String, MutableList<Candidate>>()

    init {
        for (song in library) {
            if (song.netease != null || song.isAudiobookAudio) continue
            val keys = SongKeys(song)
            if (keys.title.isEmpty()) continue
            val candidate = Candidate(song, keys.artists)
            byTitle.getOrPut(keys.title) { ArrayList() } += candidate
            if (keys.baseTitle.isNotEmpty()) byBaseTitle.getOrPut(keys.baseTitle) { ArrayList() } += candidate
        }
    }

    fun librarySong(keys: SongKeys): EmbyAudioItem? = match(byTitle[keys.title], keys) ?: match(byBaseTitle[keys.baseTitle], keys)

    fun resolve(songs: List<EmbyAudioItem>, excluded: Set<String> = emptySet()): NeteaseSongList =
        NeteaseSongList.resolving(songs, excluded) { librarySong(SongKeys(it)) }

    companion object {
        private fun match(candidates: List<Candidate>?, keys: SongKeys): EmbyAudioItem? {
            candidates ?: return null
            candidates.firstOrNull { sharesArtist(it.artists, keys.artists) }?.let { return it.song }
            // Without artists to compare, only a title the library has once is trusted.
            return if (keys.artists.isEmpty() && candidates.size == 1) candidates[0].song else null
        }

        private fun sharesArtist(library: Set<String>, artists: Set<String>): Boolean = library.any { a ->
            artists.any { b -> a == b || (minOf(a.length, b.length) >= 2 && (a.contains(b) || b.contains(a))) }
        }

        private val artistSeparators = Regex("[/&,，、;；]")
        private val openingBrackets = setOf('(', '[', '（', '【')
        private val closingBrackets = setOf(')', ']', '）', '】')

        /** Emby often keeps several artists in one string: 「周杰伦/费玉清」, 「A & B」. */
        fun artistKeys(names: List<String>): Set<String> {
            val keys = LinkedHashSet<String>()
            for (name in names.toSet()) {
                val parts = name.split(artistSeparators)
                for (part in if (parts.size > 1) listOf(name) + parts else parts) {
                    key(part).takeIf { it.isNotEmpty() }?.let(keys::add)
                }
            }
            return keys
        }

        /** Lower-cased, half-width letters and digits only, with Traditional Chinese made Simplified where possible. */
        fun key(text: String): String {
            var folded = Normalizer.normalize(text, Normalizer.Form.NFKD)
                .replace(Regex("\\p{M}+"), "")
                .lowercase()
            if (folded.any { it.code > 127 }) folded = simplify(folded)
            return folded.filter { it.isLetterOrDigit() }
        }

        /** android.icu's Transliterator is Android 10+; older systems match Traditional titles only exactly. */
        private val transliterator: ((String) -> String)? by lazy {
            runCatching {
                if (Build.VERSION.SDK_INT >= 29) {
                    val t = android.icu.text.Transliterator.getInstance("Hant-Hans")
                    ({ s: String -> t.transliterate(s) })
                } else null
            }.getOrNull()
        }

        private fun simplify(text: String): String = transliterator?.invoke(text) ?: text

        /** The title with each bracketed part, such as 「(Live)」 or 「【伴奏】」, taken out. */
        fun withoutBrackets(title: String): String {
            if (title.none { it in openingBrackets }) return title
            val result = StringBuilder()
            var rest = title
            while (true) {
                val open = rest.indexOfFirst { it in openingBrackets }
                if (open < 0) break
                val close = rest.substring(open + 1).indexOfFirst { it in closingBrackets }
                if (close < 0) break
                result.append(rest, 0, open)
                rest = rest.substring(open + 1 + close + 1)
            }
            return result.append(rest).toString()
        }
    }
}
