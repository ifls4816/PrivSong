package com.privsong.app.playback

import android.content.ComponentName
import android.content.Context
import android.net.Uri
import androidx.core.content.ContextCompat
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.common.Timeline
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

    /**
     * The queue's song ids in the order from before shuffling; null while it isn't shuffled. Kept here for
     * PlaybackService, which puts the queue in order when shuffling is turned on or off, and saves this with it.
     */
    internal var unshuffled: List<String>? = null

    private val _state = MutableStateFlow(PlayerUiState())
    val state: StateFlow<PlayerUiState> = _state.asStateFlow()

    private val _positionMs = MutableStateFlow(0L)
    val positionMs: StateFlow<Long> = _positionMs.asStateFlow()

    /** The queue's songs as they were last read; null once either may have changed. A long queue takes a while to read. */
    private var queue: List<AudioItem>? = null

    init {
        // A favorite flipped or a library refresh changes the songs the queue shows; re-read them.
        scope.launch { repo.library.drop(1).collect { queue = null; sync() } }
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
        // Whatever the reason: of several changes in a row a controller is told only the last one's.
        override fun onTimelineChanged(timeline: Timeline, reason: Int) { queue = null }

        override fun onEvents(player: Player, events: Player.Events) = sync()
    }

    private fun sync() {
        val c = controller ?: return
        val queue = this.queue ?: (0 until c.mediaItemCount).map { i ->
            val item = c.getMediaItemAt(i)
            repo.song(item.mediaId) ?: placeholder(item)
        }
        this.queue = queue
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

    /** Replaces the queue with [songs], without those whose file the server has lost, and plays. */
    fun play(songs: List<AudioItem>, startIndex: Int = 0, shuffle: Boolean = false, startPositionMs: Long = 0L) {
        val c = controller ?: run { connect(); return }
        val playable = songs.filterNot { it.isMissing }
        if (playable.isEmpty()) return
        repo.registerQueued(playable)
        val order = if (shuffle) shuffledOrder(playable.size).map(playable::get) else playable
        val start = if (shuffle) 0 else songs.take(startIndex).count { !it.isMissing }.coerceAtMost(playable.lastIndex)
        // Before the mode below, so that the service finds the queue in order already.
        unshuffled = if (shuffle) playable.map { it.id } else null
        c.setMediaItems(order.map { mediaItemFor(it, repo) }, start, if (shuffle) 0L else startPositionMs.coerceAtLeast(0L))
        c.shuffleModeEnabled = shuffle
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
        if (song.isMissing || c.currentMediaItem?.mediaId == song.id) return
        repo.registerQueued(listOf(song))
        if (c.mediaItemCount == 0) { play(listOf(song)); return }
        // A song that's in the queue already moves there instead of being listed twice.
        for (i in c.mediaItemCount - 1 downTo 0) if (c.getMediaItemAt(i).mediaId == song.id) c.removeMediaItem(i)
        c.addMediaItem(if (next) c.currentMediaItemIndex + 1 else c.mediaItemCount, mediaItemFor(song, repo))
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
            // What has played stays in the order it played in.
            unshuffled = null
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
