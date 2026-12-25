package com.privsong.app.data

import android.content.Context
import coil.imageLoader
import android.util.Log
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.time.LocalDate

/** Everything the library screens draw, derived once per refresh rather than per frame. */
data class LibraryState(
    val snapshot: LibrarySnapshot = LibrarySnapshot(),
    val albums: List<MusicAlbum> = emptyList(),
    val artists: List<MusicArtist> = emptyList(),
    val audiobooks: List<Audiobook> = emptyList(),
    val isRefreshing: Boolean = false,
    val error: String? = null,
) {
    val songs: List<EmbyAudioItem> get() = snapshot.songs
    val isEmpty: Boolean get() = snapshot.songs.isEmpty() && snapshot.audiobookEpisodes.isEmpty()
}

/**
 * The signed-in account and its library: the Android counterpart of the iOS AppStore, trimmed to
 * what the first version shows. The library is cached on disk per account, so a cold start shows
 * the last library at once and refreshes behind it.
 */
class LibraryRepository(
    private val context: Context,
    private val sessionStore: SessionStore,
    val client: EmbyClient,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private val _session = MutableStateFlow(sessionStore.load())
    val session: StateFlow<EmbySession?> = _session.asStateFlow()
    internal val audiobookProgress = AudiobookProgressStore(context, _session.value?.accountId)
    internal val activity = AccountActivity(context, _session.value?.accountId)

    private val _library = MutableStateFlow(LibraryState(isRefreshing = _session.value != null))
    val library: StateFlow<LibraryState> = _library.asStateFlow()

    private val _sessionExpired = MutableStateFlow(false)
    val sessionExpired: StateFlow<Boolean> = _sessionExpired.asStateFlow()

    private val _quality = MutableStateFlow(sessionStore.quality)
    val quality: StateFlow<PlaybackQuality> = _quality.asStateFlow()

    private val _darkTheme = MutableStateFlow(sessionStore.darkTheme)
    val darkTheme: StateFlow<Boolean> = _darkTheme.asStateFlow()

    private var refreshJob: Job? = null
    private val playlistWrites = Mutex()
    private val snapshotWrites = Mutex()
    private var playlistRevision = 0L
    /** Hearts changed while a refresh is running, whose lists may have been fetched before them. */
    private val favoritesDuringRefresh = HashMap<String, Boolean>()

    /**
     * The latest version of every song seen anywhere (library, playlists, search): the player
     * resolves queued songs here, and hearts are read here (see [isFavorite]).
     */
    private val knownSongs = HashMap<String, EmbyAudioItem>()

    /** Moves on whenever known songs may have changed, so what shows their hearts reads them again. */
    private val _songsRevision = MutableStateFlow(0)
    val songsRevision: StateFlow<Int> = _songsRevision.asStateFlow()
    private var audiobookEpisodeIds = emptySet<String>()

    init {
        _session.value?.let { session ->
            scope.launch {
                if (loadSnapshot(session)) delay(750)
                if (_session.value == session) refresh()
            }
        }
    }

    suspend fun signIn(server: String, username: String, password: String) {
        val session = client.authenticate(server, username, password)
        sessionStore.save(session)
        _sessionExpired.value = false
        // Refreshing from the start: between sign-in and the first page the home screen otherwise
        // flashed "资料库里还没有歌曲".
        _library.value = LibraryState(isRefreshing = true)
        audiobookEpisodeIds = emptySet()
        audiobookProgress.selectAccount(session.accountId)
        activity.selectAccount(session.accountId)
        _session.value = session
        // On this repository's scope: the sign-in page that called goes away as the session is
        // set, and would take the load and the refresh after it along.
        scope.launch {
            loadSnapshot(session)
            if (_session.value == session) refresh()
        }
    }

    fun signOut() {
        refreshJob?.cancel()
        sessionStore.clearToken()
        _session.value = null
        audiobookEpisodeIds = emptySet()
        audiobookProgress.selectAccount(null)
        activity.selectAccount(null)
        _library.value = LibraryState()
        _sessionExpired.value = false
        // Another server can use the same IDs for other songs.
        synchronized(knownSongs) { knownSongs.clear() }
    }

    fun dismissSessionExpired() { _sessionExpired.value = false }

    fun setQuality(value: PlaybackQuality) { sessionStore.quality = value; _quality.value = value }

    fun setDarkTheme(value: Boolean) { sessionStore.darkTheme = value; _darkTheme.value = value }

    /** For the app coming back to the front: a library last refreshed hours ago is refreshed. */
    fun refreshIfStale() {
        // Also true from the start until the first refresh has ended.
        if (_library.value.isRefreshing) return
        if (System.currentTimeMillis() - _library.value.snapshot.savedAt >= STALE_AFTER_MS) refresh()
    }

    fun refresh() {
        val session = _session.value ?: return
        if (refreshJob?.isActive == true) return
        favoritesDuringRefresh.clear()
        refreshJob = scope.launch {
            val playlistRevisionAtStart = playlistRevision
            _library.update { it.copy(isRefreshing = true, error = null) }
            try {
                val content = client.libraryContent(session)
                val previous = _library.value.snapshot
                val snapshot = content.toSnapshot(previous, System.currentTimeMillis())
                var state: LibraryState
                do {
                    val favorites = HashMap(favoritesDuringRefresh)
                    state = withContext(Dispatchers.Default) {
                        buildState(snapshot.withFavorites(favorites)
                            .withDailyRecommendations(previous, LocalDate.now().toString(), session.accountId))
                    }
                } while (favorites != favoritesDuringRefresh)
                if (content.isPartial) state = state.copy(error = "部分内容没有同步，已保留上次的数据")
                if (_session.value == session) {
                    val current = if (playlistRevision == playlistRevisionAtStart) state else {
                        state.copy(snapshot = state.snapshot.copy(playlists = _library.value.snapshot.playlists))
                    }
                    publish(current)
                    saveSnapshot(session, current.snapshot)
                }
            } catch (e: EmbyException.Unauthorized) {
                if (_session.value == session) {
                    _sessionExpired.value = true
                    _library.update { it.copy(isRefreshing = false) }
                }
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                Log.w(TAG, "refresh failed", e)
                if (_session.value == session) {
                    _library.update { it.copy(isRefreshing = false, error = e.message ?: e.javaClass.simpleName) }
                }
            }
        }
    }

    internal suspend fun refreshDailyRecommendations() {
        val session = _session.value ?: return
        val snapshot = _library.value.snapshot
        val day = LocalDate.now().toString()
        if (snapshot.songs.isEmpty() || snapshot.recommendationDay == day) return
        val updated = withContext(Dispatchers.Default) {
            snapshot.withDailyRecommendations(snapshot, day, session.accountId)
        }
        if (_session.value != session || _library.value.snapshot !== snapshot) return
        _library.update { it.copy(snapshot = updated) }
        scope.launch { saveSnapshot(session, updated) }
    }

    suspend fun playlistSongs(playlistId: String): List<EmbyAudioItem> {
        val session = _session.value ?: return emptyList()
        return client.playlistSongs(session, playlistId).also { register(it) }
    }

    internal suspend fun editablePlaylistSongs(id: String): List<EmbyAudioItem> {
        val session = requireSession()
        return client.playlistEntries(session, id).also { entries ->
            if (entries.any { !it.isAudio }) throw IllegalStateException("此歌单含有非音频条目，无法在这里编辑曲目")
            checkAccount(session)
            register(entries)
        }
    }

    internal suspend fun createPlaylist(name: String): MusicPlaylist = playlistWrites.withLock {
        val session = requireSession()
        val playlist = client.createPlaylist(session, name)
        changePlaylists(session) { it + playlist }
        playlist
    }

    internal suspend fun renamePlaylist(id: String, name: String) = playlistWrites.withLock {
        val session = requireSession()
        client.renamePlaylist(session, id, name)
        changePlaylists(session) { playlists -> playlists.map { if (it.id == id) it.copy(name = name.trim()) else it } }
    }

    internal suspend fun deletePlaylist(id: String) = playlistWrites.withLock {
        val session = requireSession()
        client.deletePlaylist(session, id)
        changePlaylists(session) { playlists -> playlists.filterNot { it.id == id } }
        activity.setPlaylistOrder(activity.playlistOrder.value.filterNot { it == id })
    }

    internal suspend fun replacePlaylistSongs(id: String, expected: List<String>, songs: List<EmbyAudioItem>) = playlistWrites.withLock {
        val session = requireSession()
        client.replacePlaylistSongs(session, id, expected, songs.map { it.id })
        setPlaylistCount(session, id, songs.size)
    }

    internal suspend fun appendToPlaylist(id: String, song: EmbyAudioItem) = playlistWrites.withLock {
        val session = requireSession()
        val existing = client.playlistEntries(session, id).map { it.id }
        checkAccount(session)
        if (song.id in existing) return@withLock
        client.replacePlaylistSongs(session, id, existing, existing + song.id)
        setPlaylistCount(session, id, existing.size + 1)
    }

    internal suspend fun playlistFolderChildren(parentId: String?): List<EmbyAudioItem> {
        val session = requireSession()
        val items = if (parentId == null) {
            client.views(session).filter { it.isMusicLibrary }.map { EmbyAudioItem(id = it.id, name = it.name, isFolder = true) }
        } else {
            client.playlistFolderChildren(session, parentId)
        }
        checkAccount(session)
        return items
    }

    internal fun recordMusicPlayback(item: EmbyAudioItem, accountId: String) {
        if (_session.value?.accountId == accountId && item.netease == null && !isAudiobookEpisode(item)) activity.recordPlayback(item.id)
    }

    private fun requireSession(): EmbySession = _session.value ?: throw EmbyException.Unauthorized()

    private fun checkAccount(session: EmbySession) {
        if (_session.value != session) throw kotlinx.coroutines.CancellationException("Emby account changed")
    }

    private fun setPlaylistCount(session: EmbySession, id: String, count: Int) =
        changePlaylists(session) { playlists -> playlists.map { if (it.id == id) it.copy(songCount = count) else it } }

    private fun changePlaylists(session: EmbySession, change: (List<MusicPlaylist>) -> List<MusicPlaylist>) {
        checkAccount(session)
        playlistRevision++
        val snapshot = _library.value.snapshot.let { it.copy(playlists = change(it.playlists)) }
        _library.update { it.copy(snapshot = snapshot) }
        scope.launch { saveSnapshot(session, snapshot) }
    }

    suspend fun searchServer(term: String): List<EmbyAudioItem> {
        val session = _session.value ?: return emptyList()
        return client.searchSongs(session, term).also { register(it) }
    }

    internal fun isAudiobookEpisode(item: EmbyAudioItem): Boolean =
        item.isAudiobookAudio || item.id in audiobookEpisodeIds

    internal suspend fun refreshAudiobookEpisodes(book: Audiobook): Map<String, EmbyAudioItem> {
        val account = _session.value ?: return emptyMap()
        val episodes = client.audiobookEpisodes(account, book.episodes.map { it.id })
        return if (_session.value == account) episodes.associateBy { it.id } else emptyMap()
    }

    suspend fun favoriteSongs(): List<EmbyAudioItem> {
        val session = _session.value ?: return emptyList()
        return client.favoriteSongs(session).also { register(it) }
    }

    /** Flips the favorite on the server, then in every list that holds the song. */
    suspend fun setFavorite(item: EmbyAudioItem, favorite: Boolean) {
        val session = _session.value ?: return
        client.setFavorite(session, item.id, favorite)
        checkAccount(session)
        if (refreshJob?.isActive == true) favoritesDuringRefresh[item.id] = favorite
        // Known songs first: the player re-reads them when the library below is published. This is
        // also what keeps the heart of a song the library doesn't hold.
        register(listOf((song(item.id) ?: item).withFavorite(favorite)))
        // The server has the change by now, so the lists follow even when the row that asked has
        // gone. Albums and artists are grouped again off the main thread, as in refresh(); a library
        // published meanwhile (a refresh ending, another heart) is the one the change goes into.
        withContext(NonCancellable) {
            var state: LibraryState
            do {
                val snapshot = _library.value.snapshot
                state = withContext(Dispatchers.Default) {
                    buildState(snapshot.withFavorites(mapOf(item.id to favorite)))
                }
                checkAccount(session)
            } while (_library.value.snapshot !== snapshot)
            publish(state.copy(isRefreshing = _library.value.isRefreshing))
        }
    }

    /** Whether the song is a favorite now; a page may still hold the copy it loaded earlier. */
    fun isFavorite(song: EmbyAudioItem): Boolean = (song(song.id) ?: song).isFavorite

    fun imageUrl(item: EmbyAudioItem?, size: Int = 400): String? {
        item?.netease?.let { return it.artworkUrl(size) }
        val session = _session.value ?: return null
        return item?.let { client.imageUrl(session, it, size) }
    }

    fun playlistImageUrl(playlist: MusicPlaylist, size: Int = 400): String? {
        val session = _session.value ?: return null
        return playlist.imageTag?.let { client.imageUrl(session, playlist.id, it, size) }
    }

    fun register(songs: Collection<EmbyAudioItem>) {
        synchronized(knownSongs) { songs.forEach { knownSongs[it.id] = it } }
    }

    /**
     * Songs about to be queued. What a page or a saved queue holds of an Emby song can be older
     * than the version known here, so it only fills gaps. A NetEase song keeps the entry point it
     * is played from.
     */
    fun registerQueued(songs: Collection<EmbyAudioItem>) {
        synchronized(knownSongs) {
            songs.forEach { if (it.netease != null || it.id !in knownSongs) knownSongs[it.id] = it }
        }
    }

    fun song(id: String): EmbyAudioItem? = synchronized(knownSongs) { knownSongs[id] }

    private fun publish(state: LibraryState) {
        val snapshot = state.snapshot
        audiobookEpisodeIds = snapshot.audiobookEpisodes.mapTo(HashSet()) { it.id }
        register(snapshot.songs); register(snapshot.audiobookEpisodes)
        register(snapshot.randomSongs); register(snapshot.recentlyAdded)
        _library.value = state
        _songsRevision.update { it + 1 }
    }

    private fun buildState(snapshot: LibrarySnapshot, keepRefreshing: Boolean = false): LibraryState =
        LibraryState(
            snapshot = snapshot,
            albums = snapshot.songs.musicAlbums(),
            artists = snapshot.songs.musicArtists(),
            audiobooks = snapshot.audiobookEpisodes.audiobooks(),
            isRefreshing = keepRefreshing,
        )

    // Serialize with atomic snapshot replacements. The image cache is shared by all accounts.
    @OptIn(coil.annotation.ExperimentalCoilApi::class)
    suspend fun manageCache(account: EmbySession, clear: Boolean): Long =
        snapshotWrites.withLock {
            withContext(Dispatchers.IO) {
                check(account == _session.value)
                val covers = checkNotNull(context.imageLoader.diskCache)
                val size = manageSnapshot(context.filesDir, account.accountId, clear) { covers.clear() }
                covers.size + size
            }
        }

    private fun snapshotFile(session: EmbySession) = libraryFile(context.filesDir, session.accountId)

    private suspend fun loadSnapshot(session: EmbySession): Boolean {
        val initialSnapshot = _library.value.snapshot
        val snapshot = withContext(Dispatchers.IO) {
            runCatching {
                snapshotFile(session).takeIf { it.exists() }?.readText()?.let { AppJson.decodeFromString(LibrarySnapshot.serializer(), it) }
            }.getOrNull()
        } ?: return false
        val state = withContext(Dispatchers.Default) {
            val day = LocalDate.now().toString()
            val current = if (snapshot.recommendationDay == day) snapshot else {
                snapshot.withDailyRecommendations(snapshot, day, session.accountId)
            }
            buildState(current, keepRefreshing = true)
        }
        if (_session.value != session || _library.value.snapshot !== initialSnapshot || refreshJob?.isActive == true) return false
        publish(state)
        if (state.snapshot !== snapshot) scope.launch { saveSnapshot(session, state.snapshot) }
        return !state.isEmpty
    }

    private suspend fun saveSnapshot(session: EmbySession, snapshot: LibrarySnapshot) {
        snapshotWrites.withLock {
            withContext(Dispatchers.IO) {
                runCatching {
                    val file = snapshotFile(session)
                    val tmp = File(file.parentFile, file.name + ".tmp")
                    tmp.writeText(AppJson.encodeToString(LibrarySnapshot.serializer(), snapshot))
                    java.nio.file.Files.move(tmp.toPath(), file.toPath(),
                        java.nio.file.StandardCopyOption.ATOMIC_MOVE, java.nio.file.StandardCopyOption.REPLACE_EXISTING)
                }.onFailure { Log.w(TAG, "snapshot save failed", it) }
            }
        }
    }

    private companion object {
        const val TAG = "LibraryRepository"
        /** How old a library may be when the app comes back before it's refreshed, as on iOS. */
        const val STALE_AFTER_MS = 4 * 3_600_000L
    }
}
