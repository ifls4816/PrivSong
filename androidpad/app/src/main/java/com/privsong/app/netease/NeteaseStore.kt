package com.privsong.app.netease

import android.content.Context
import android.util.Log
import com.privsong.app.data.AppJson
import com.privsong.app.data.EmbyAudioItem
import com.privsong.app.data.SecretBox
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.IOException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter

/**
 * The NetEase Cloud Music account and its recommendation lists, the Android counterpart of the
 * iOS NeteaseStore. Separate from the Emby account: it has its own QR login and stays signed in
 * when the Emby connection changes. State lives on the main thread.
 */
class NeteaseStore(context: Context, private val client: NeteaseClient) {
    data class SourceState(
        val songs: List<EmbyAudioItem> = emptyList(),
        val isLoading: Boolean = false,
        val hasLoaded: Boolean = false,
        val error: String? = null,
        /** The update period the list was loaded in (see [refreshPeriod]). */
        val loadedPeriod: String? = null,
    )

    sealed interface LoginStatus {
        data object WaitingForScan : LoginStatus
        data class WaitingForConfirmation(val nickname: String?) : LoginStatus
        data object Expired : LoginStatus
        data object SignedIn : LoginStatus
    }

    data class LoginQrCode(val key: String, val url: String)

    private val prefs = context.getSharedPreferences("netease", Context.MODE_PRIVATE)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private var credentials: NeteaseCredentials? = loadCredentials()
    private val device: NeteaseDevice = loadDevice()
    private var likedPlaylistId: Long? = null
    /** Changes on sign-in and sign-out so results for the previous account are dropped. */
    private var generation = 0
    private var profileTask: Deferred<NeteaseProfile>? = null
    private var likedIdsJob: Job? = null

    private val _loginNotice = MutableStateFlow<String?>(null)
    val loginNotice = _loginNotice.asStateFlow()
    fun dismissLoginNotice() { _loginNotice.value = null }

    private val _isSignedIn = MutableStateFlow(credentials?.musicU != null)
    val isSignedIn: StateFlow<Boolean> = _isSignedIn.asStateFlow()

    private val _profile = MutableStateFlow(if (_isSignedIn.value) loadCachedProfile() else null)
    val profile: StateFlow<NeteaseProfile?> = _profile.asStateFlow()

    private val _sources = MutableStateFlow<Map<NeteaseSource, SourceState>>(emptyMap())
    val sources: StateFlow<Map<NeteaseSource, SourceState>> = _sources.asStateFlow()

    /** Song IDs in the account's 我喜欢的音乐, with the likes made here applied. Null until loaded. */
    private val _likedIds = MutableStateFlow<Set<String>?>(null)
    val likedIds: StateFlow<Set<String>?> = _likedIds.asStateFlow()

    /** Likes and unlikes made here this session, by song ID: they win over lists fetched earlier. */
    private val _likeChanges = MutableStateFlow<Map<String, Boolean>>(emptyMap())
    val likeChanges: StateFlow<Map<String, Boolean>> = _likeChanges.asStateFlow()
    private val likedSongsMadeHere = HashMap<String, EmbyAudioItem>()
    private val pendingLikes = HashSet<String>()

    /** Songs whose stream NetEase only gave as a preview clip. */
    private val _trialIds = MutableStateFlow<Set<String>>(emptySet())
    val trialIds: StateFlow<Set<String>> = _trialIds.asStateFlow()

    /** 「VIP 歌曲用 Emby 音源」. */
    private val _playsVipLikesFromEmby = MutableStateFlow(prefs.getBoolean(KEY_VIP_FROM_EMBY, false))
    val playsVipLikesFromEmby: StateFlow<Boolean> = _playsVipLikesFromEmby.asStateFlow()

    /** 我喜欢的 as it shows: with VIP songs swapped for library songs when the switch is on. */
    private val _likesList = MutableStateFlow(NeteaseSongList(emptyList()))
    val likesList: StateFlow<NeteaseSongList> = _likesList.asStateFlow()

    private var librarySongs: List<EmbyAudioItem> = emptyList()
    private var matcher: NeteaseLibraryMatcher? = null
    private var matcherJob: Job? = null

    fun state(source: NeteaseSource): SourceState = _sources.value[source] ?: SourceState()

    // ---- Login ----

    suspend fun createLoginQrCode(): LoginQrCode {
        val key = client.loginQrKey(anonymousContext)
        return LoginQrCode(key, "https://music.163.com/login?codekey=$key")
    }

    suspend fun checkLoginQrCode(code: LoginQrCode): LoginStatus {
        val result = client.checkLoginQr(code.key, anonymousContext)
        return when (result.code) {
            800 -> LoginStatus.Expired
            801 -> LoginStatus.WaitingForScan
            802 -> LoginStatus.WaitingForConfirmation(result.nickname)
            803 -> {
                if (result.cookies["MUSIC_U"].isNullOrEmpty()) throw NeteaseException.InvalidResponse()
                completeSignIn(result.cookies)
                loadProfile()
                LoginStatus.SignedIn
            }
            else -> throw NeteaseException.Server(result.code, null)
        }
    }

    private fun completeSignIn(cookies: Map<String, String>) {
        val saved = NeteaseCredentials(cookies.filterValues { it.isNotEmpty() })
        prefs.edit().putString(KEY_CREDENTIALS, SecretBox.seal(AppJson.encodeToString(NeteaseCredentials.serializer(), saved))).apply()
        resetAccountState()
        credentials = saved
        _isSignedIn.value = true
    }

    fun signOut() {
        prefs.edit().remove(KEY_CREDENTIALS).apply()
        credentials = null
        _isSignedIn.value = false
        resetAccountState()
    }

    private fun resetAccountState() {
        dismissLoginNotice()
        generation++
        likedIdsJob?.cancel(); likedIdsJob = null
        profileTask?.cancel(); profileTask = null
        _profile.value = null
        prefs.edit().remove(KEY_PROFILE).apply()
        _sources.value = emptyMap()
        _likedIds.value = null
        likedPlaylistId = null
        _likeChanges.value = emptyMap()
        likedSongsMadeHere.clear()
        pendingLikes.clear()
        _trialIds.value = emptySet()
        resolveLikesList()
    }

    fun loadProfile() {
        val context = context ?: return
        val gen = generation
        scope.launch {
            try {
                fetchProfile(context)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (gen == generation) handle(e)
            }
        }
    }

    /** Everything that asks while a request is out shares it; a profile for an earlier account is dropped. */
    private suspend fun fetchProfile(context: NeteaseClient.Context): NeteaseProfile {
        val gen = generation
        val task = profileTask ?: scope.async { client.account(context) }.also { profileTask = it }
        try {
            val profile = task.await()
            if (gen != generation) throw CancellationException("account changed")
            if (_profile.value != profile) {
                _profile.value = profile
                prefs.edit().putString(KEY_PROFILE, AppJson.encodeToString(NeteaseProfile.serializer(), profile)).apply()
            }
            return profile
        } finally {
            if (gen == generation && profileTask === task) profileTask = null
        }
    }

    // ---- Lists ----

    fun loadIfNeeded(source: NeteaseSource) {
        val s = state(source)
        if (s.isLoading) return
        if (s.hasLoaded && s.loadedPeriod == refreshPeriod(source)) return
        refresh(source)
    }

    fun loadAllIfNeeded() {
        if (!_isSignedIn.value) return
        NeteaseSource.entries.forEach(::loadIfNeeded)
    }

    fun refreshAll() {
        if (!_isSignedIn.value) return
        NeteaseSource.entries.forEach(::refresh)
    }

    fun refresh(source: NeteaseSource) {
        val context = context ?: run { updateSource(source) { it.copy(error = "请先登录云音乐。") }; return }
        if (state(source).isLoading) return
        val gen = generation
        // Taken before the request, so a list fetched just before an update isn't kept past it.
        val period = refreshPeriod(source)
        updateSource(source) { it.copy(isLoading = true, error = null) }
        scope.launch {
            try {
                val loaded = loadSongs(source, context)
                var songs = withContext(Dispatchers.Default) { songList(loaded, source) }
                if (gen != generation) return@launch
                if (source == NeteaseSource.LIKES) {
                    dismissLoginNotice()
                    songs = applyLikeChanges(songs)
                    _likedIds.value = songs.mapNotNull { it.netease?.songId }.toSet()
                }
                updateSource(source) { SourceState(songs, isLoading = false, hasLoaded = true, loadedPeriod = period) }
                if (source != NeteaseSource.LIKES) loadLikedIdsIfNeeded()
            } catch (e: Exception) {
                if (gen != generation) return@launch
                val cancelled = e is CancellationException
                updateSource(source) { it.copy(isLoading = false, error = if (cancelled) null else message(e)) }
                if (cancelled) throw e
                handle(e)
                if (source == NeteaseSource.LIKES) loadLikedIdsIfNeeded()
            }
        }
    }

    private fun updateSource(source: NeteaseSource, change: (SourceState) -> SourceState) {
        _sources.update { it + (source to change(it[source] ?: SourceState())) }
        if (source == NeteaseSource.LIKES) resolveLikesList()
    }

    private suspend fun loadSongs(source: NeteaseSource, context: NeteaseClient.Context): List<NeteaseSong> = when (source) {
        NeteaseSource.DAILY -> client.dailySongs(context)
        NeteaseSource.RADAR -> client.playlistDetail(NeteaseClient.RADAR_PLAYLIST_ID, trialMode = source.trialMode, context = context).tracks
        NeteaseSource.LIKES -> likedSongs(context)
    }

    /** The whole 我喜欢的音乐 playlist: the detail carries only the first tracks in full, the rest are looked up by ID. */
    private suspend fun likedSongs(context: NeteaseClient.Context): List<NeteaseSong> {
        fetchProfile(context)
        val playlistId = fetchLikedPlaylistId(context) ?: throw NeteaseException.MissingLikes()
        val detail = client.playlistDetail(playlistId, trackCount = LIKED_DETAIL_TRACKS, context = context)
        val ids = detail.trackIds ?: detail.tracks.map { it.id }
        val songs = LinkedHashMap<Long, NeteaseSong>()
        detail.tracks.forEach { songs.putIfAbsent(it.id, it) }
        val missing = ids.filter { it !in songs }
        client.songDetailsBatched(missing, context).forEach { songs[it.id] = it }
        return ids.mapNotNull { songs[it] }
    }

    private suspend fun fetchUserId(context: NeteaseClient.Context): Long = _profile.value?.userId ?: fetchProfile(context).userId

    private suspend fun fetchLikedPlaylistId(context: NeteaseClient.Context): Long? {
        likedPlaylistId?.let { return it }
        val gen = generation
        val userId = fetchUserId(context)
        val playlists = client.userPlaylists(userId, context)
        if (gen != generation) throw CancellationException("account changed")
        return playlists.firstOrNull { it.specialType == 5 && it.ownerId == userId }?.id.also { likedPlaylistId = it }
    }

    // ---- Likes ----

    fun isLiked(song: EmbyAudioItem): Boolean {
        val id = song.netease?.songId ?: return false
        return _likeChanges.value[id] ?: _likedIds.value?.contains(id) ?: false
    }

    /** The liked IDs the hearts on 每日推荐 and 私人雷达 need; loading 我喜欢的 brings them too. */
    private fun loadLikedIdsIfNeeded() {
        if (_likedIds.value != null || state(NeteaseSource.LIKES).isLoading || likedIdsJob != null) return
        val context = context ?: return
        val gen = generation
        likedIdsJob = scope.launch {
            try {
                val ids = client.likedSongIds(fetchUserId(context), context)
                if (gen != generation) return@launch
                _likedIds.value = applyLikeChanges(ids)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (gen == generation) handle(e)
            } finally {
                if (gen == generation) likedIdsJob = null
            }
        }
    }

    /** Likes or unlikes the song on NetEase. Returns an error message when NetEase refused. */
    suspend fun toggleLike(song: EmbyAudioItem): String? {
        val track = song.netease ?: return null
        val context = context ?: return "请先登录云音乐。"
        val songId = track.songId
        if (!pendingLikes.add(songId)) return null
        val gen = generation
        val liked = !isLiked(song)
        val previousChange = _likeChanges.value[songId]
        val previousIds = _likedIds.value
        val previousLikes = state(NeteaseSource.LIKES).songs
        val listed = song.withNeteaseSource(NeteaseSource.LIKES)
        if (liked) likedSongsMadeHere[songId] = listed
        _likeChanges.update { it + (songId to liked) }
        _likedIds.update { ids -> ids?.let { if (liked) it + songId else it - songId } }
        if (state(NeteaseSource.LIKES).hasLoaded) {
            updateSource(NeteaseSource.LIKES) { s ->
                val rest = s.songs.filterNot { it.netease?.songId == songId }
                s.copy(songs = if (liked) listOf(listed) + rest else rest)
            }
        }
        return try {
            client.setLiked(liked, songId, fetchUserId(context), context)
            null
        } catch (e: Exception) {
            if (gen != generation) return null
            // Takes back this song's change only; likes made meanwhile stay.
            _likeChanges.update { if (previousChange == null) it - songId else it + (songId to previousChange) }
            _likedIds.update { ids ->
                val was = previousIds?.contains(songId)
                if (ids == null || was == null) ids else if (was) ids + songId else ids - songId
            }
            if (state(NeteaseSource.LIKES).hasLoaded) {
                val index = previousLikes.indexOfFirst { it.netease?.songId == songId }
                updateSource(NeteaseSource.LIKES) { s ->
                    val rest = s.songs.filterNot { it.netease?.songId == songId }.toMutableList()
                    if (index >= 0) rest.add(index.coerceAtMost(rest.size), previousLikes[index])
                    s.copy(songs = rest)
                }
            }
            if (e is CancellationException) throw e
            handle(e)
            message(e)
        } finally {
            if (gen == generation) pendingLikes.remove(songId)
        }
    }

    private fun applyLikeChanges(ids: Set<String>): Set<String> {
        val changes = _likeChanges.value
        if (changes.isEmpty()) return ids
        return ids.toMutableSet().apply { changes.forEach { (id, liked) -> if (liked) add(id) else remove(id) } }
    }

    /** A 我喜欢的 list fetched before likes made here: those likes go on top, unlikes come out. */
    private fun applyLikeChanges(songs: List<EmbyAudioItem>): List<EmbyAudioItem> {
        val changes = _likeChanges.value
        if (changes.isEmpty()) return songs
        val kept = songs.filter { changes[it.netease?.songId] != false }
        val present = kept.mapNotNull { it.netease?.songId }.toSet()
        val added = changes.filter { it.value && it.key !in present }.keys.mapNotNull { likedSongsMadeHere[it] }
        return added + kept
    }

    // ---- 「VIP 歌曲用 Emby 音源」 ----

    fun setPlaysVipLikesFromEmby(value: Boolean) {
        prefs.edit().putBoolean(KEY_VIP_FROM_EMBY, value).apply()
        _playsVipLikesFromEmby.value = value
        buildMatcherIfNeeded()
        resolveLikesList()
    }

    /** The Emby library the switch matches against. A new list rebuilds the matcher off the main thread. */
    fun updateLibrary(songs: List<EmbyAudioItem>) {
        if (songs === librarySongs) return
        librarySongs = songs
        matcher = null
        matcherJob?.cancel()
        matcherJob = null
        buildMatcherIfNeeded()
        resolveLikesList()
    }

    private fun buildMatcherIfNeeded() {
        if (!_playsVipLikesFromEmby.value || matcher != null || matcherJob != null || librarySongs.isEmpty()) return
        val library = librarySongs
        matcherJob = scope.launch {
            val built = withContext(Dispatchers.Default) { NeteaseLibraryMatcher(library) }
            if (library === librarySongs) {
                matcher = built
                matcherJob = null
                resolveLikesList()
            }
        }
    }

    private fun resolveLikesList() {
        val songs = state(NeteaseSource.LIKES).songs
        if (!_playsVipLikesFromEmby.value) {
            _likesList.value = NeteaseSongList(songs)
            return
        }
        val m = matcher
        _likesList.value = if (m != null) m.resolve(songs)
        else NeteaseSongList.resolving(songs, emptySet()) { null }
    }

    /** How a source's list shows and plays. */
    fun songList(source: NeteaseSource, states: Map<NeteaseSource, SourceState> = _sources.value): NeteaseSongList =
        if (source == NeteaseSource.LIKES) _likesList.value else NeteaseSongList(states[source]?.songs.orEmpty())

    // ---- Playback and lyrics ----

    /**
     * The stream for a NetEase song. Asks for 极高; should NetEase answer with only a clip or
     * nothing, 标准 is tried too, in case a scene grants the full song only at that quality.
     */
    suspend fun playback(song: EmbyAudioItem): NeteasePlayback {
        val track = song.netease ?: return NeteasePlayback.UNAVAILABLE
        val context = context ?: throw NeteaseException.NotSignedIn()
        try {
            val item = client.songUrl(track.songId, track.source.trialMode, context = context)
            var playback = NeteasePlayback.classify(item, song.durationMs)
            if (playback.kind != NeteasePlayback.Kind.FULL && NeteaseStreamLevel.PREFERRED != NeteaseStreamLevel.STANDARD) {
                val standard = runCatching {
                    client.songUrl(track.songId, track.source.trialMode, NeteaseStreamLevel.STANDARD, context)
                }.getOrNull()?.let { NeteasePlayback.classify(it, song.durationMs) }
                if (standard?.kind == NeteasePlayback.Kind.FULL) playback = standard
            }
            withContext(Dispatchers.Main) {
                _trialIds.update { if (playback.kind == NeteasePlayback.Kind.TRIAL) it + song.id else it - song.id }
            }
            return playback
        } catch (e: Exception) {
            withContext(Dispatchers.Main) { handle(e) }
            throw e
        }
    }

    /** The song's LRC text: null both on failure and for a song without lyrics. */
    suspend fun lyrics(song: EmbyAudioItem): String? {
        val songId = song.netease?.songId ?: return null
        val context = context ?: return null
        return try {
            client.lyrics(songId, context)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.w(TAG, "lyrics failed: ${e.message}")
            null
        }
    }

    // ---- Helpers ----

    private val context: NeteaseClient.Context?
        get() = credentials?.takeIf { it.musicU != null }?.let { NeteaseClient.Context(it, device) }

    /** Login requests go out before there's an account. */
    private val anonymousContext get() = NeteaseClient.Context(NeteaseCredentials(), device)

    private fun handle(error: Throwable) {
        if (!_isSignedIn.value) return
        when (error) {
            is NeteaseException.NotSignedIn -> {
                signOut()
                _loginNotice.value = error.message
            }
            is NeteaseException.AccountUnavailable, is NeteaseException.MissingLikes -> _loginNotice.value = error.message
        }
    }

    private fun loadCredentials(): NeteaseCredentials? = prefs.getString(KEY_CREDENTIALS, null)
        ?.let { SecretBox.open(it) }
        ?.let { runCatching { AppJson.decodeFromString(NeteaseCredentials.serializer(), it) }.getOrNull() }

    private fun loadDevice(): NeteaseDevice {
        prefs.getString(KEY_DEVICE, null)
            ?.let { runCatching { AppJson.decodeFromString(NeteaseDevice.serializer(), it) }.getOrNull() }
            ?.let { return it }
        return NeteaseDevice.generate().also {
            prefs.edit().putString(KEY_DEVICE, AppJson.encodeToString(NeteaseDevice.serializer(), it)).apply()
        }
    }

    private fun loadCachedProfile(): NeteaseProfile? = prefs.getString(KEY_PROFILE, null)
        ?.let { runCatching { AppJson.decodeFromString(NeteaseProfile.serializer(), it) }.getOrNull() }

    companion object {
        private const val TAG = "NeteaseStore"
        private const val KEY_CREDENTIALS = "credentials_sealed"
        private const val KEY_DEVICE = "device"
        private const val KEY_PROFILE = "profile"
        private const val KEY_VIP_FROM_EMBY = "vip_likes_from_emby"
        /** Tracks the 我喜欢的 detail asks for in full; NetEase may send fewer, the rest are looked up by ID. */
        private const val LIKED_DETAIL_TRACKS = 1000
        /** The Beijing hour 每日推荐 changes at. */
        const val DAILY_UPDATE_HOUR = 6
        private val BEIJING: ZoneId = ZoneId.of("Asia/Shanghai")
        private val DAY: DateTimeFormatter = DateTimeFormatter.ofPattern("yyyy-MM-dd")

        fun songList(songs: List<NeteaseSong>, source: NeteaseSource): List<EmbyAudioItem> {
            val seen = HashSet<Long>()
            return songs.filter { seen.add(it.id) }.map { it.toItem(source) }
        }

        fun message(error: Throwable): String = when (error) {
            is NeteaseException -> error.message ?: "云音乐出错了。"
            is UnknownHostException -> "网络不可用，请检查网络连接。"
            is SocketTimeoutException -> "连接云音乐超时，请稍后重试。"
            is IOException -> "网络连接中断：${error.message ?: error.javaClass.simpleName}"
            else -> error.message ?: error.javaClass.simpleName
        }

        /**
         * The update period a list loaded at [nowMs] belongs to; a list from an earlier period is
         * reloaded. 每日推荐 changes at 06:00 Beijing time; 私人雷达 is checked after midnight and
         * after 06:00; 我喜欢的 only changes with likes, which update it directly.
         */
        fun refreshPeriod(source: NeteaseSource, nowMs: Long = System.currentTimeMillis()): String? {
            val now = Instant.ofEpochMilli(nowMs).atZone(BEIJING)
            return when (source) {
                NeteaseSource.DAILY -> now.minusHours(DAILY_UPDATE_HOUR.toLong()).format(DAY)
                NeteaseSource.RADAR -> now.format(DAY) + if (now.hour < DAILY_UPDATE_HOUR) " 00:00" else " %02d:00".format(DAILY_UPDATE_HOUR)
                NeteaseSource.LIKES -> null
            }
        }

        fun beijingDay(nowMs: Long): String = Instant.ofEpochMilli(nowMs).atZone(BEIJING).format(DAY)
    }
}

/** The same NetEase song as listed under another entry point, which changes the scene its stream is requested under. */
fun EmbyAudioItem.withNeteaseSource(source: NeteaseSource): EmbyAudioItem {
    val n = netease ?: return this
    return if (n.source == source) this else copy(netease = n.copy(source = source))
}
