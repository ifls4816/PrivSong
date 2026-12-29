package com.privsong.app.playback

import android.app.PendingIntent
import android.content.Intent
import android.util.Log
import android.util.AtomicFile
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DataSourceBitmapLoader
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.ResolvingDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.session.CacheBitmapLoader
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import com.privsong.app.MainActivity
import com.privsong.app.PrivSongApp
import com.privsong.app.data.AppJson
import com.privsong.app.data.AudioItem
import com.privsong.app.data.ServerSession
import com.privsong.app.data.EpisodeProgress
import com.privsong.app.data.PlaybackEvent
import com.privsong.app.data.PlaybackQuality
import com.privsong.app.data.StreamCandidate
import com.privsong.app.data.newPlaySessionId
import com.privsong.app.netease.NeteasePlayback
import android.net.Uri
import kotlinx.coroutines.runBlocking
import java.io.IOException
import java.net.SocketException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import java.io.File

/** The most songs in a row to give up on before stopping, as in the Windows client. */
private const val MAX_SKIPS_IN_A_ROW = 10

/**
 * Whether to go on to the next song after one that none of its streams played, [skippedInARow]
 * counting that one. Not once the whole queue or ten songs in a row have failed: then the songs
 * aren't at fault (a login the server no longer accepts fails every one of them), and with repeat
 * on the queue would otherwise go round for ever.
 */
internal fun skipsPastFailure(skippedInARow: Int, queueSize: Int): Boolean =
    skippedInARow < minOf(queueSize, MAX_SKIPS_IN_A_ROW)

/**
 * Whether a change of item begins another play. A song coming round again does; one that goes on from
 * its next stream, after the last failed, is a new item in the queue but still the play [heard] before.
 */
internal fun beginsNewPlay(reason: Int, heard: String?, playSessionId: String?): Boolean =
    reason != Player.MEDIA_ITEM_TRANSITION_REASON_PLAYLIST_CHANGED || heard != playSessionId

/**
 * Plays the queue in the background with a media notification, the counterpart of the iOS
 * PlayerController + NowPlayingCoordinator + RemoteCommandCoordinator.
 *
 * - Each song resolves to a list of stream URLs (MusicSource.streamCandidates); a URL that fails
 *   moves on to the next one, like the iOS app's failover.
 * - Start, progress and stop are reported to the server so play counts and "continue listening" work.
 * - The queue and position are saved per account and restored, paused, on the next start.
 * - NetEase songs are queued as netease:// URIs and get their stream URL from NetEase only when
 *   ExoPlayer opens them (the URLs expire); they aren't reported to the server.
 */
@OptIn(UnstableApi::class)
class PlaybackService : MediaSessionService() {
    private val app get() = application as PrivSongApp
    private val repo get() = app.repository
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private lateinit var player: ExoPlayer
    private var mediaSession: MediaSession? = null

    private class Resolved(
        val candidates: List<StreamCandidate>, val quality: PlaybackQuality, val playSessionId: String, val accountId: String,
    ) {
        var index = 0
        val url: String get() = candidates[index].url
        val isTranscode: Boolean get() = candidates[index].isHls
    }

    private val resolved = HashMap<String, Resolved>()

    // Report state for the song now playing.
    private var reportedItem: AudioItem? = null
    private var reportedSessionId: String? = null
    private var reportedTranscode = false
    /** The play the server has been told is heard. */
    private var heardPlay: String? = null
    private var lastPositionMs = 0L
    private var tickerJob: Job? = null
    private var queueSaveJob: Job? = null
    private var historyItemId: String? = null

    private data class PlayingEpisode(val id: String, val accountId: String, var durationMs: Long)
    private var playingEpisode: PlayingEpisode? = null

    override fun onCreate() {
        super.onCreate()
        val httpFactory = OkHttpDataSource.Factory(app.http)
        val resolving = ResolvingDataSource.Factory(httpFactory) { spec -> resolveSource(spec) }
        val mediaSourceFactory = DefaultMediaSourceFactory(this)
            .setDataSourceFactory(DefaultDataSource.Factory(this, resolving))
        player = ExoPlayer.Builder(this)
            .setMediaSourceFactory(mediaSourceFactory)
            .setAudioAttributes(
                AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MUSIC).build(),
                /* handleAudioFocus = */ true,
            )
            .setHandleAudioBecomingNoisy(true)
            .setWakeMode(C.WAKE_MODE_NETWORK)
            // 上一首 goes to the song before however far into this one, here and in the notification.
            .setMaxSeekToPreviousPositionMs(Long.MAX_VALUE)
            .build()
        player.addListener(playerListener)

        val openApp = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        mediaSession = MediaSession.Builder(this, player)
            .setCallback(sessionCallback)
            .setSessionActivity(openApp)
            // The notification's cover, through the client that signs requests to the server.
            .setBitmapLoader(CacheBitmapLoader(DataSourceBitmapLoader(DataSourceBitmapLoader.DEFAULT_EXECUTOR_SERVICE.get(), httpFactory)))
            .build()

        restoreQueue()
        startTicker()
        scope.launch { app.player.sleepTimer.at.collect { player.pauseAtEndOfMediaItems = it is SleepAt.SongEnd } }
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? = mediaSession

    override fun onTaskRemoved(rootIntent: Intent?) {
        saveAudiobookPosition()
        saveQueue()
        if (!player.playWhenReady || player.mediaItemCount == 0) stopSelf()
    }

    override fun onDestroy() {
        saveAudiobookPosition()
        saveQueue()
        reportStopped()
        repo.releaseStreams(keep = emptySet())
        tickerJob?.cancel()
        mediaSession?.run {
            player.release()
            release()
        }
        mediaSession = null
        scope.cancel()
        super.onDestroy()
    }

    // ---- Resolving songs to stream URLs ----

    private val sessionCallback = object : MediaSession.Callback {
        override fun onAddMediaItems(
            mediaSession: MediaSession,
            controller: MediaSession.ControllerInfo,
            mediaItems: MutableList<MediaItem>,
        ): ListenableFuture<MutableList<MediaItem>> {
            val quality = repo.currentQuality
            return Futures.immediateFuture(mediaItems.mapNotNull { resolve(it, quality) }.toMutableList())
        }
    }

    /**
     * A queued item carries only the song id and its metadata; here it gets its stream URL. The quality is
     * the caller's to look up, once for all the songs it queues: that asks the system about the network.
     */
    private fun resolve(item: MediaItem, quality: PlaybackQuality): MediaItem? {
        val song = repo.song(item.mediaId) ?: return null
        if (song.netease != null) {
            return item.buildUpon().setUri(NETEASE_SCHEME + "://play/" + Uri.encode(song.id)).setMimeType(MimeTypes.AUDIO_MPEG).build()
        }
        val session = repo.session.value ?: return null
        val playSessionId = newPlaySessionId()
        val candidates = repo.streamCandidates(session, song, quality, playSessionId)
        if (candidates.isEmpty()) return null
        val r = Resolved(candidates, quality, playSessionId, session.accountId)
        resolved[song.id] = r
        return item.withStream(r)
    }

    private fun MediaItem.withStream(r: Resolved): MediaItem = buildUpon()
        .setUri(r.url)
        // The transcode URL has no .m3u8 extension; tell ExoPlayer it's HLS.
        .setMimeType(if (r.isTranscode) MimeTypes.APPLICATION_M3U8 else null)
        .build()

    /**
     * Streams are resolved when songs are queued. The next song is resolved again if the quality
     * setting, or the network it goes by, has changed since.
     */
    private fun refreshNextQuality() {
        val index = player.nextMediaItemIndex
        if (index == C.INDEX_UNSET || index == player.currentMediaItemIndex) return
        val item = player.getMediaItemAt(index)
        val r = resolved[item.mediaId] ?: return
        val quality = repo.currentQuality
        if (r.quality != quality) resolve(item, quality)?.let { player.replaceMediaItem(index, it) }
    }

    // ---- NetEase streams ----

    private class NeteaseStream(val url: String, val expiresAt: Long)

    /** Resolved NetEase URLs by song id, reused for seeks and retries until they're about to expire. */
    private val neteaseStreams = ConcurrentHashMap<String, NeteaseStream>()
    /** Songs NetEase has no stream for: their error skips straight to the next song. */
    private val neteaseUnavailable = ConcurrentHashMap.newKeySet<String>()
    private val neteaseRetried = HashSet<String>()
    /** Songs given up on one after another, with nothing playing in between. */
    private var skippedInARow = 0

    /** Runs on ExoPlayer's loading thread, so it may block on the network. */
    private fun resolveSource(spec: DataSpec): DataSpec {
        if (spec.uri.scheme == NETEASE_SCHEME) return resolveNetease(spec)
        repo.prepareStream(spec.uri.toString())
        return spec
    }

    private fun resolveNetease(spec: DataSpec): DataSpec {
        val songId = spec.uri.lastPathSegment ?: throw IOException("bad NetEase uri")
        neteaseStreams[songId]?.takeIf { it.expiresAt > System.currentTimeMillis() }?.let { return spec.withUri(Uri.parse(it.url)) }
        val song = repo.song(songId) ?: throw IOException("unknown song $songId")
        val playback = runBlocking { app.netease.playback(song) }
        val url = playback.url
        if (playback.kind == NeteasePlayback.Kind.UNAVAILABLE || url == null) {
            neteaseUnavailable += songId
            throw IOException("NetEase has no stream for $songId")
        }
        neteaseUnavailable -= songId
        neteaseStreams[songId] = NeteaseStream(url, System.currentTimeMillis() + NETEASE_URL_TTL_MS)
        return spec.withUri(Uri.parse(url))
    }

    // ---- Player events ----

    private val playerListener = object : Player.Listener {
        override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
            neteaseRetried.clear()
            historyItemId = null
            if (beginsNewPlay(reason, heardPlay, mediaItem?.mediaId?.let { resolved[it]?.playSessionId })) heardPlay = null
            reportStopped()
            reportStarted(mediaItem)
            releaseStreams()
            refreshNextQuality()
            if (playingEpisode?.id != mediaItem?.mediaId) playingEpisode = null
            if (player.isPlaying) {
                trackAudiobookPlayback()
                recordMusicPlayback()
                // Running on from the last song, nothing else says that this one is heard.
                reportProgress()
            }
            saveQueue()
        }

        override fun onIsPlayingChanged(isPlaying: Boolean) {
            reportProgress()
            if (isPlaying) {
                skippedInARow = 0
                trackAudiobookPlayback()
                recordMusicPlayback()
            } else {
                saveAudiobookPosition()
                saveQueue()
            }
        }

        override fun onEvents(player: Player, events: Player.Events) {
            if (events.contains(Player.EVENT_TIMELINE_CHANGED)) releaseStreams()
            if ((events.contains(Player.EVENT_TIMELINE_CHANGED) && player.currentTimeline.windowCount > 0)
                || events.contains(Player.EVENT_SHUFFLE_MODE_ENABLED_CHANGED)
                || events.contains(Player.EVENT_REPEAT_MODE_CHANGED)
            ) {
                queueSaveJob?.cancel()
                queueSaveJob = scope.launch {
                    delay(350)
                    saveQueue()
                }
            }
        }

        override fun onPositionDiscontinuity(oldPosition: Player.PositionInfo, newPosition: Player.PositionInfo, reason: Int) {
            val oldId = oldPosition.mediaItem?.mediaId
            val switched = oldId != newPosition.mediaItem?.mediaId || oldPosition.mediaItemIndex != newPosition.mediaItemIndex
            if (switched || reason == Player.DISCONTINUITY_REASON_AUTO_TRANSITION) {
                if (reportedItem?.id == oldId && oldPosition.positionMs >= 0) lastPositionMs = oldPosition.positionMs
                playingEpisode?.takeIf { it.id == oldId }?.let { episode ->
                    recordAudiobookPosition(episode, oldPosition.positionMs, reason == Player.DISCONTINUITY_REASON_AUTO_TRANSITION)
                }
                playingEpisode = null
            } else if (reason == Player.DISCONTINUITY_REASON_SEEK && oldPosition.positionMs != newPosition.positionMs) {
                trackAudiobookPlayback()
                if (playingEpisode?.id == oldId) {
                    saveAudiobookPosition()
                    reportProgress()
                }
            }
        }

        override fun onPlaybackStateChanged(playbackState: Int) {
            if (playbackState == Player.STATE_ENDED) {
                saveAudiobookPosition(ended = true)
                app.player.sleepTimer.cancel()
            }
        }

        override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
            if (reason == Player.PLAY_WHEN_READY_CHANGE_REASON_END_OF_MEDIA_ITEM) app.player.sleepTimer.cancel()
        }

        /** Tries what's left to try. Whether it then plays stays as it was: a paused queue stays paused. */
        override fun onPlayerError(error: PlaybackException) {
            Log.w(TAG, "playback error ${error.errorCodeName}", error)
            val item = player.currentMediaItem ?: return
            val r = resolved[item.mediaId]
            val position = player.currentPosition
            val isNetease = item.localConfiguration?.uri?.scheme == NETEASE_SCHEME
            if (isNetease && item.mediaId !in neteaseUnavailable && neteaseRetried.add(item.mediaId)) {
                // The URL may have expired: ask NetEase again once, where it stopped.
                neteaseStreams.remove(item.mediaId)
                player.seekTo(player.currentMediaItemIndex, position)
                player.prepare()
            } else if (r != null && r.index + 1 < r.candidates.size) {
                // Fail over to the next stream for the same song, where it stopped.
                r.index++
                player.replaceMediaItem(player.currentMediaItemIndex, item.withStream(r))
                player.seekTo(player.currentMediaItemIndex, position)
                player.prepare()
            } else if (isConnectionFailure(error)) {
                // The server can't be reached, and the next song wouldn't fare better: stay on this
                // one, where it stopped, until play is tapped. That starts over with its best stream.
                neteaseRetried.remove(item.mediaId)
                if (r != null && r.index > 0) {
                    r.index = 0
                    player.replaceMediaItem(player.currentMediaItemIndex, item.withStream(r))
                    player.seekTo(player.currentMediaItemIndex, position)
                }
                player.pause()
            } else {
                // On past a song that doesn't play, unless song after song has failed. Then it
                // stays on this one, as at the end of a queue, and play tries it again.
                skippedInARow++
                if (player.hasNextMediaItem() && skipsPastFailure(skippedInARow, player.mediaItemCount)) {
                    player.seekToNextMediaItem()
                    player.prepare()
                } else {
                    skippedInARow = 0
                }
            }
        }
    }

    /** The song playing and the one ExoPlayer may be loading ahead keep what the server prepared. */
    private fun releaseStreams() {
        val inUse = listOf(player.currentMediaItemIndex, player.nextMediaItemIndex).filter { it in 0 until player.mediaItemCount }
        repo.releaseStreams(inUse.mapTo(HashSet()) { player.getMediaItemAt(it).mediaId })
    }

    /** No connection to the server, as opposed to a server that answered with an error. */
    private fun isConnectionFailure(error: PlaybackException): Boolean =
        error.errorCode == PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED ||
            error.errorCode == PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT ||
            // A NetEase stream's address is asked for outside ExoPlayer's own HTTP code.
            generateSequence<Throwable>(error.cause) { it.cause }
                .any { it is UnknownHostException || it is SocketException || it is SocketTimeoutException }

    private fun startTicker() {
        tickerJob = scope.launch {
            var ticks = 0
            while (isActive) {
                delay(1_000)
                if (player.currentMediaItem != null) lastPositionMs = player.currentPosition
                if (app.player.sleepTimer.isDue) {
                    app.player.sleepTimer.cancel()
                    player.pause()
                }
                ticks++
                if (player.isPlaying && ticks % 10 == 0) reportProgress()
                if (ticks % 30 == 0 && player.isPlaying) {
                    trackAudiobookPlayback()
                    saveAudiobookPosition()
                    saveQueue()
                }
            }
        }
    }

    // ---- Audiobook checkpoints ----

    private fun recordMusicPlayback() {
        val id = player.currentMediaItem?.mediaId ?: return
        if (id == historyItemId) return
        val item = repo.song(id) ?: return
        val accountId = resolved[id]?.accountId ?: return
        historyItemId = id
        repo.recordMusicPlayback(item, accountId)
    }

    private fun trackAudiobookPlayback() {
        val id = player.currentMediaItem?.mediaId ?: return
        if (playingEpisode?.id == id) return
        val item = repo.song(id) ?: return
        if (!repo.isAudiobookEpisode(item)) return
        val accountId = resolved[id]?.accountId ?: return
        playingEpisode = PlayingEpisode(id, accountId, maxOf(item.durationMs, player.duration))
        saveAudiobookPosition()
    }

    private fun saveAudiobookPosition(ended: Boolean = player.playbackState == Player.STATE_ENDED) {
        val episode = playingEpisode?.takeIf { it.id == player.currentMediaItem?.mediaId } ?: return
        episode.durationMs = maxOf(episode.durationMs, player.duration)
        recordAudiobookPosition(episode, player.currentPosition, ended)
    }

    private fun recordAudiobookPosition(episode: PlayingEpisode, positionMs: Long, ended: Boolean) {
        if (positionMs < 0 || repo.session.value?.accountId != episode.accountId) return
        repo.audiobookProgress.record(
            episode.id,
            EpisodeProgress.fromPlayback(positionMs, episode.durationMs, ended, System.currentTimeMillis()),
        )
    }

    // ---- Play reporting ----

    private fun reportStarted(mediaItem: MediaItem?) {
        val song = mediaItem?.mediaId?.let { repo.song(it) } ?: return
        val r = resolved[song.id] ?: return
        reportedItem = song
        reportedSessionId = r.playSessionId
        reportedTranscode = r.isTranscode
        lastPositionMs = player.currentPosition.coerceAtLeast(0)
        send(PlaybackEvent.STARTED, song, r.playSessionId, r.isTranscode, lastPositionMs, !player.playWhenReady)
    }

    private fun reportProgress() {
        val song = reportedItem ?: return
        val id = reportedSessionId ?: return
        if (player.isPlaying && heardPlay != id) {
            heardPlay = id
            send(PlaybackEvent.HEARD, song, id, reportedTranscode, player.currentPosition, false)
        }
        send(PlaybackEvent.PROGRESS, song, id, reportedTranscode, player.currentPosition, !player.isPlaying)
    }

    private fun reportStopped() {
        val song = reportedItem ?: return
        val id = reportedSessionId ?: return
        send(PlaybackEvent.STOPPED, song, id, reportedTranscode, lastPositionMs, true)
        reportedItem = null
        reportedSessionId = null
    }

    private fun send(event: PlaybackEvent, song: AudioItem, playSessionId: String, transcode: Boolean, positionMs: Long, paused: Boolean) {
        // App-wide scope: a stopped report sent while the service is going away still goes out.
        reportScope.launch {
            runCatching {
                repo.reportPlayback(event, song, playSessionId, transcode, positionMs, paused)
            }.onFailure { Log.d(TAG, "report $event failed: ${it.message}") }
        }
    }

    // ---- Queue persistence ----

    @Serializable
    private data class SavedQueue(
        val songs: List<AudioItem>,
        val index: Int,
        val positionMs: Long,
        val shuffle: Boolean = false,
        val repeatMode: Int = Player.REPEAT_MODE_OFF,
    )

    private fun queueFile(session: ServerSession) = File(filesDir, "queue-${session.accountId}.json")

    private fun saveQueue() {
        val session = repo.session.value ?: return
        if (player.mediaItemCount == 0) return
        val songs = (0 until player.mediaItemCount).mapNotNull { repo.song(player.getMediaItemAt(it).mediaId) }
        if (songs.size != player.mediaItemCount) return
        val saved = SavedQueue(songs, player.currentMediaItemIndex, player.currentPosition.coerceAtLeast(0),
            player.shuffleModeEnabled, player.repeatMode)
        reportScope.launch {
            queueWrites.withLock {
                withContext(Dispatchers.IO) {
                    runCatching {
                        val encoded = AppJson.encodeToString(SavedQueue.serializer(), saved)
                        val file = AtomicFile(queueFile(session))
                        val output = file.startWrite()
                        try {
                            output.write(encoded.toByteArray())
                            file.finishWrite(output)
                        } catch (failure: Exception) {
                            file.failWrite(output)
                            throw failure
                        }
                    }.onFailure { Log.w(TAG, "queue save failed", it) }
                }
            }
        }
    }

    private fun restoreQueue() {
        val session = repo.session.value ?: return
        scope.launch {
            val saved = withContext(Dispatchers.IO) {
                runCatching {
                    AtomicFile(queueFile(session)).openRead().bufferedReader().use { reader ->
                        AppJson.decodeFromString(SavedQueue.serializer(), reader.readText())
                    }
                }.getOrNull()
            } ?: return@launch
            if (player.mediaItemCount > 0 || saved.songs.isEmpty() || repo.session.value != session) return@launch
            repo.registerQueued(saved.songs)
            val quality = repo.currentQuality
            val items = saved.songs.mapNotNull { resolve(PlayerConnection.mediaItemFor(it, repo), quality) }
            if (items.isEmpty()) return@launch
            player.setMediaItems(items, saved.index.coerceIn(0, items.lastIndex), saved.positionMs)
            player.shuffleModeEnabled = saved.shuffle
            player.repeatMode = saved.repeatMode
            player.playWhenReady = false
            player.prepare()
        }
    }

    companion object {
        private const val TAG = "PlaybackService"
        private const val NETEASE_SCHEME = "netease"
        /** NetEase stream URLs last about 20 minutes. */
        private const val NETEASE_URL_TTL_MS = 10 * 60_000L
        private val reportScope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
        private val queueWrites = Mutex()

        @Suppress("unused")
        private val savedQueueListSerializer = ListSerializer(AudioItem.serializer())
    }
}
