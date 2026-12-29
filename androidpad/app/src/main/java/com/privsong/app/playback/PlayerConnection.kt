package com.privsong.app.playback

import android.content.ComponentName
import android.content.Context
import android.net.Uri
import androidx.core.content.ContextCompat
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.privsong.app.data.AudioItem
import com.privsong.app.data.LibraryRepository
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch

data class PlayerUiState(
    val current: AudioItem? = null,
    val isPlaying: Boolean = false,
    val isBuffering: Boolean = false,
    /** Playing, or about to once there's enough to play. */
    val wantsToPlay: Boolean = false,
    val durationMs: Long = 0,
    val queue: List<AudioItem> = emptyList(),
    val currentIndex: Int = -1,
    val shuffle: Boolean = false,
    val repeatMode: Int = Player.REPEAT_MODE_OFF,
)

/**
 * The UI's handle on PlaybackService: a MediaController plus state flows the Compose screens read.
 * Songs are registered with the repository before they're queued, so the service can turn each
 * song id into stream URLs.
 */
class PlayerConnection(private val context: Context, private val repo: LibraryRepository) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var controller: MediaController? = null
    private var connecting = false
    val sleepTimer = SleepTimer()

    private val _state = MutableStateFlow(PlayerUiState())
    val state: StateFlow<PlayerUiState> = _state.asStateFlow()

    private val _positionMs = MutableStateFlow(0L)
    val positionMs: StateFlow<Long> = _positionMs.asStateFlow()

    init {
        // A favorite flipped or a library refresh changes the songs the queue shows; re-read them.
        scope.launch { repo.library.drop(1).collect { sync() } }
    }

    fun connect() {
        if (controller != null || connecting) return
        connecting = true
        val token = SessionToken(context, ComponentName(context, PlaybackService::class.java))
        val future = MediaController.Builder(context, token).buildAsync()
        future.addListener({
            connecting = false
            val c = runCatching { future.get() }.getOrNull() ?: return@addListener
            controller = c
            c.addListener(listener)
            sync()
        }, ContextCompat.getMainExecutor(context))
        scope.launch {
            while (true) {
                controller?.let { if (it.currentMediaItem != null) _positionMs.value = it.currentPosition.coerceAtLeast(0) }
                delay(if (_state.value.isPlaying) 500 else 1_000)
            }
        }
    }

    private val listener = object : Player.Listener {
        override fun onEvents(player: Player, events: Player.Events) = sync()
    }

    private fun sync() {
        val c = controller ?: return
        val queue = (0 until c.mediaItemCount).map { i ->
            val item = c.getMediaItemAt(i)
            repo.song(item.mediaId) ?: placeholder(item)
        }
        _state.value = PlayerUiState(
            current = c.currentMediaItem?.let { repo.song(it.mediaId) ?: placeholder(it) },
            isPlaying = c.isPlaying,
            isBuffering = c.playbackState == Player.STATE_BUFFERING,
            wantsToPlay = c.wantsToPlay,
            durationMs = c.duration.takeIf { it > 0 } ?: (c.currentMediaItem?.let { repo.song(it.mediaId)?.durationMs } ?: 0L),
            queue = queue,
            currentIndex = c.currentMediaItemIndex,
            shuffle = c.shuffleModeEnabled,
            repeatMode = c.repeatMode,
        )
        _positionMs.value = c.currentPosition.coerceAtLeast(0)
    }

    fun play(songs: List<AudioItem>, startIndex: Int = 0, shuffle: Boolean = false, startPositionMs: Long = 0L) {
        val c = controller ?: run { connect(); return }
        if (songs.isEmpty()) return
        repo.registerQueued(songs)
        val start = if (shuffle) songs.indices.random() else startIndex.coerceIn(0, songs.lastIndex)
        c.shuffleModeEnabled = shuffle
        c.setMediaItems(songs.map { mediaItemFor(it, repo) }, start, if (shuffle) 0L else startPositionMs.coerceAtLeast(0L))
        c.prepare()
        c.play()
    }

    internal fun playAudiobookChapter(episodes: List<AudioItem>, index: Int, positionMs: Long, restart: Boolean = false) {
        val current = controller
        if (!restart && current?.isPlaying == true && current.currentMediaItem?.mediaId == episodes[index].id) return
        play(episodes, index, startPositionMs = positionMs)
    }

    fun playNext(song: AudioItem) = insert(song, next = true)
    fun addToQueue(song: AudioItem) = insert(song, next = false)

    private fun insert(song: AudioItem, next: Boolean) {
        val c = controller ?: return
        repo.registerQueued(listOf(song))
        if (c.mediaItemCount == 0) { play(listOf(song)); return }
        val index = if (next) c.currentMediaItemIndex + 1 else c.mediaItemCount
        c.addMediaItem(index, mediaItemFor(song, repo))
    }

    fun togglePlay() {
        val c = controller ?: return
        if (c.wantsToPlay) c.pause() else {
            if (c.playbackState == Player.STATE_IDLE) c.prepare()
            if (c.playbackState == Player.STATE_ENDED) c.seekTo(0, 0)
            c.play()
        }
    }

    private val Player.wantsToPlay: Boolean
        get() = playWhenReady && (playbackState == Player.STATE_READY || playbackState == Player.STATE_BUFFERING)

    fun next() { controller?.seekToNext() }
    fun previous() { controller?.seekToPrevious() }
    /** Where the song is right now, between the updates of [positionMs]. */
    val exactPositionMs: Long? get() = controller?.currentPosition

    fun seekTo(ms: Long) { controller?.seekTo(ms); _positionMs.value = ms }
    fun playAt(index: Int) { controller?.run { seekTo(index, 0); play() } }
    fun removeAt(index: Int) { controller?.removeMediaItem(index) }
    fun moveUpcoming(from: Int, to: Int) {
        controller?.run {
            val range = currentMediaItemIndex + 1 until mediaItemCount
            if (from in range && to in range && from != to) moveMediaItem(from, to)
        }
    }

    fun clearUpcoming() {
        controller?.run {
            if (currentMediaItem == null) return
            shuffleModeEnabled = false
            repeatMode = Player.REPEAT_MODE_OFF
            removeMediaItems(currentMediaItemIndex + 1, mediaItemCount)
        }
    }

    fun toggleShuffle() { controller?.run { shuffleModeEnabled = !shuffleModeEnabled } }
    fun cycleRepeat() {
        controller?.run {
            repeatMode = when (repeatMode) {
                Player.REPEAT_MODE_OFF -> Player.REPEAT_MODE_ALL
                Player.REPEAT_MODE_ALL -> Player.REPEAT_MODE_ONE
                else -> Player.REPEAT_MODE_OFF
            }
        }
    }

    fun stopAndClear() {
        controller?.run { stop(); clearMediaItems() }
        sleepTimer.cancel()
    }

    private fun placeholder(item: MediaItem) = AudioItem(
        id = item.mediaId,
        name = item.mediaMetadata.title?.toString() ?: "",
        artists = item.mediaMetadata.artist?.toString()?.let { listOf(it) },
        album = item.mediaMetadata.albumTitle?.toString(),
    )

    companion object {
        fun mediaItemFor(song: AudioItem, repo: LibraryRepository): MediaItem = MediaItem.Builder()
            .setMediaId(song.id)
            .setMediaMetadata(
                MediaMetadata.Builder()
                    .setTitle(song.name)
                    .setArtist(song.artistLine)
                    .setAlbumTitle(song.album)
                    .setArtworkUri(repo.imageUrl(song, 512)?.let(Uri::parse))
                    .setIsPlayable(true)
                    .setIsBrowsable(false)
                    .build()
            )
            .build()
    }
}
