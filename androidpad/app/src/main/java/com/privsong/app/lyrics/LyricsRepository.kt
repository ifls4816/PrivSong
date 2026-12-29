package com.privsong.app.lyrics

import android.util.Log
import android.util.LruCache
import com.privsong.app.data.AudioItem
import com.privsong.app.data.LibraryRepository
import com.privsong.app.netease.NeteaseStore
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.IOException

data class LyricsState(
    val songId: String? = null,
    val lines: List<LyricLine> = emptyList(),
    val isLoading: Boolean = false,
    /** The last load failed (rather than finding no lyrics); opening the panel again retries. */
    val failed: Boolean = false,
) {
    val isTimed: Boolean get() = lines.firstOrNull()?.timeMs != null
}

/**
 * Lyrics for the song now playing, read on demand when the lyrics panel opens: NetEase serves
 * LRC text of its own; a library song's come from its server when it keeps any, else from the
 * file's tags.
 */
class LyricsRepository(
    private val repo: LibraryRepository,
    private val netease: NeteaseStore,
    private val http: OkHttpClient,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val cache = LruCache<String, List<LyricLine>>(24)
    private var job: Job? = null

    private val _state = MutableStateFlow(LyricsState())
    val state: StateFlow<LyricsState> = _state.asStateFlow()

    fun loadIfNeeded(song: AudioItem) {
        val current = _state.value
        if (current.songId == song.id && (current.isLoading || !current.failed)) return
        job?.cancel()
        cache.get(song.id)?.let { _state.value = LyricsState(song.id, it); return }
        _state.value = LyricsState(song.id, isLoading = true)
        job = scope.launch {
            val lines = try {
                read(song)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Log.w(TAG, "lyrics for ${song.id} failed: ${e.message}")
                null
            }
            if (_state.value.songId != song.id) return@launch
            if (lines != null) cache.put(song.id, lines)
            _state.value = LyricsState(song.id, lines.orEmpty(), isLoading = false, failed = lines == null)
        }
    }

    /** Empty when the song has none; null when they couldn't be read. */
    private suspend fun read(song: AudioItem): List<LyricLine>? {
        if (song.netease != null) {
            // NetEase answers null both on failure and for a song without lyrics: asked again next time.
            return netease.lyrics(song)?.let { LrcParser.parse(it) }
        }
        val session = repo.session.value ?: return null
        val served = try {
            repo.serverLyrics(session, song)
        } catch (e: IOException) {
            // The file may still have them. That of a whole disc has none for one of its songs.
            if (song.isCue) throw e
            Log.w(TAG, "server lyrics for ${song.id} failed: ${e.message}")
            null
        }
        if (served != null) {
            val lines = LrcParser.parse(served.text)
            if (lines.isNotEmpty()) return lines.map { line -> line.copy(timeMs = line.timeMs?.let { maxOf(it - served.offsetMs, 0) }) }
        }
        if (song.isCue) return emptyList()
        val url = repo.originalFileUrl(session, song) ?: return null
        return withContext(Dispatchers.IO) {
            EmbeddedLyrics.read(HttpByteSource(http, url))?.let { LrcParser.parse(it) } ?: emptyList()
        }
    }

    private companion object { const val TAG = "LyricsRepository" }
}

/**
 * Reads a remote file with HTTP range requests, 64 KB blocks at a time so walking a tag's small
 * headers doesn't cost a request each.
 */
class HttpByteSource(private val http: OkHttpClient, private val url: String) : ByteSource {
    private val blocks = HashMap<Long, ByteArray>()

    override fun read(offset: Long, length: Int): ByteArray {
        if (length <= 0) return ByteArray(0)
        if (length > BLOCK) return fetch(offset, length)
        val out = java.io.ByteArrayOutputStream(length)
        var pos = offset
        val end = offset + length
        while (pos < end) {
            val blockStart = pos / BLOCK * BLOCK
            val block = blocks.getOrPut(blockStart) { fetch(blockStart, BLOCK) }
            val from = (pos - blockStart).toInt()
            if (from >= block.size) break
            val take = minOf(block.size - from, (end - pos).toInt())
            out.write(block, from, take)
            pos += take
            if (block.size < BLOCK) break
        }
        return out.toByteArray()
    }

    private fun fetch(offset: Long, length: Int): ByteArray {
        val request = Request.Builder().url(url).header("Range", "bytes=$offset-${offset + length - 1}").build()
        http.newCall(request).execute().use { response ->
            if (response.code == 416) return ByteArray(0)
            if (!response.isSuccessful) throw IOException("HTTP ${response.code}")
            val stream = response.body?.byteStream() ?: return ByteArray(0)
            // A server that ignores Range sends the whole file: skip to the offset and read only what's needed.
            if (response.code == 200 && offset > 0) {
                var skipped = 0L
                while (skipped < offset) {
                    val n = stream.skip(offset - skipped)
                    if (n <= 0) { if (stream.read() < 0) return ByteArray(0) else skipped++ } else skipped += n
                }
            }
            val buffer = ByteArray(length)
            var read = 0
            while (read < length) {
                val n = stream.read(buffer, read, length - read)
                if (n < 0) break
                read += n
            }
            return if (read == length) buffer else buffer.copyOf(read)
        }
    }

    private companion object { const val BLOCK = 64 * 1024 }
}
