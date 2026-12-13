package com.privsong.app.data

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.Serializable

private const val MINIMUM_RESUME_MS = 5_000L

@Serializable
internal data class EpisodeProgress(
    val positionMs: Long,
    val durationMs: Long,
    val updatedAt: Long,
    val finished: Boolean,
) {
    fun resumePosition(episode: EmbyAudioItem): Long {
        val duration = maxOf(durationMs, episode.durationMs)
        if (finished || positionMs <= MINIMUM_RESUME_MS) return 0
        if (duration > 0 && positionMs >= maxOf(duration - 30_000L, duration * 98 / 100)) return 0
        return positionMs
    }

    val label: String?
        get() = when {
            finished -> "已听完"
            positionMs > MINIMUM_RESUME_MS -> "上次 ${positionMs.clockText()}"
            else -> null
        }

    companion object {
        fun fromPlayback(positionMs: Long, durationMs: Long, ended: Boolean, now: Long): EpisodeProgress {
            val position = positionMs.coerceIn(0L, durationMs.takeIf { it > 0 } ?: Long.MAX_VALUE)
            val finished = ended || (durationMs > 0 && position >= maxOf(durationMs - 10_000L, durationMs * 98 / 100))
            return EpisodeProgress(if (finished && durationMs > 0) durationMs else position, durationMs, now, finished)
        }

        fun fromServer(episode: EmbyAudioItem): EpisodeProgress? {
            val data = episode.userData ?: return null
            val position = (data.playbackPositionTicks ?: 0) / 10_000L
            val finished = data.played == true
            if (!finished && position <= 1_000L) return null
            val duration = episode.durationMs
            return EpisodeProgress(if (finished && duration > 0) duration else position, duration, data.lastPlayedMillis, finished)
        }
    }
}

/** Book and episode resume choices share the same local and Emby progress. */
internal class AudiobookListeningState(
    private val book: Audiobook,
    local: Map<String, EpisodeProgress>,
    refreshed: Map<String, EmbyAudioItem> = emptyMap(),
    currentEpisodeId: String? = null,
) {
    private val progress = book.episodes.map { episode ->
        val saved = local[episode.id]
        val server = EpisodeProgress.fromServer(refreshed[episode.id] ?: episode)
        if (saved != null && (episode.id == currentEpisodeId || server == null || saved.updatedAt >= server.updatedAt)) saved else server
    }
    private val unfinished = progress.indices.filter { progress[it]?.finished == false }
        .maxByOrNull { progress[it]!!.updatedAt }
    private val lastFinished = progress.indexOfLast { it?.finished == true }

    val finished = unfinished == null && lastFinished >= 0 && lastFinished == book.episodes.lastIndex
    val listenedIndex: Int? = unfinished ?: if (lastFinished >= 0) minOf(lastFinished + 1, book.episodes.lastIndex) else null
    val resumeIndex: Int = if (finished) 0 else listenedIndex ?: 0
    val actionLabel: String = when {
        finished -> "从头播放"
        listenedIndex != null -> "继续收听"
        else -> "开始收听"
    }

    fun resumePosition(index: Int): Long = progress[index]?.resumePosition(book.episodes[index]) ?: 0
    fun label(index: Int): String? = progress[index]?.label
}

/** The player service and library screens use this on the main thread. Each write touches one episode. */
internal class AudiobookProgressStore(private val context: Context, accountId: String?) {
    private var preferences = accountId?.let(::preferencesFor)
    private val _progress = MutableStateFlow(load())
    val progress = _progress.asStateFlow()

    fun selectAccount(accountId: String?) {
        preferences = accountId?.let(::preferencesFor)
        _progress.value = load()
    }

    fun record(episodeId: String, entry: EpisodeProgress) {
        val prefs = preferences ?: return
        val previous = _progress.value[episodeId]
        if (previous?.copy(updatedAt = entry.updatedAt) == entry) return
        prefs.edit().putString(episodeId, AppJson.encodeToString(EpisodeProgress.serializer(), entry)).apply()
        _progress.value = _progress.value + (episodeId to entry)
    }

    private fun preferencesFor(accountId: String) =
        context.getSharedPreferences("audiobook-progress-$accountId", Context.MODE_PRIVATE)

    private fun load(): Map<String, EpisodeProgress> = preferences?.all.orEmpty().mapNotNull { (id, value) ->
        val raw = value as? String ?: return@mapNotNull null
        runCatching { id to AppJson.decodeFromString(EpisodeProgress.serializer(), raw) }.getOrNull()
    }.toMap()
}
