package com.privsong.app.data

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import kotlinx.serialization.DeserializationStrategy
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonObjectBuilder
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.putJsonObject
import kotlinx.serialization.json.add
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import java.io.IOException
import java.io.InterruptedIOException
import java.net.URLEncoder
import java.security.MessageDigest
import java.time.Instant
import java.util.concurrent.TimeUnit
import kotlin.random.Random

/** The parts of the protocol that need no server: addresses, digests and request signatures. */
internal object FnosProtocol {
    const val API = "music/api/v1/"

    // Handed out to every visitor in fnOS Music's own web page; they aren't anyone's credentials.
    private const val SIGN_PREFIX = "NDzZTVxnRKP8Z0jXg1VAMonaG8akvh"
    private const val API_KEY = "6D5602D4-A342-4799-A0F0-BB795E7167D0"
    private const val HTTP_PORT = 5666
    private const val HTTPS_PORT = 5667

    private val privateHost = Regex("""localhost|.*\.local|127\..*|10\..*|192\.168\..*|169\.254\..*|172\.(1[6-9]|2\d|3[01])\..*""")
    private val ipv4 = Regex("""\d{1,3}(\.\d{1,3}){3}""")

    /** The server's address without fnOS Music's own `/music`, filling in what people leave out. */
    fun normalizedServerUrl(raw: String): HttpUrl {
        val typed = raw.trim()
        val url = if (typed.contains("://")) typed.toHttpUrlOrNull() else withScheme(typed)
        if (url == null || url.username.isNotEmpty() || url.query != null || url.fragment != null) throw ServerException.InvalidUrl()
        val path = url.pathSegments.filter { it.isNotEmpty() }.takeWhile { it != "music" }
        return url.newBuilder().encodedPath("/").apply {
            path.forEach { addPathSegment(it) }
            if (path.isNotEmpty()) addPathSegment("")
        }.build()
    }

    /** fnOS answers HTTP on 5666 and HTTPS on 5667; at home it is usually typed as a bare address. */
    private fun withScheme(typed: String): HttpUrl? {
        val probe = "http://$typed".toHttpUrlOrNull() ?: return null
        val typedPort = Regex("""^[^/]*:(\d+)""").find(typed)?.groupValues?.get(1)?.toIntOrNull()
        val atHome = privateHost.matches(probe.host) && (ipv4.matches(probe.host) || !probe.host.first().isDigit())
        return when {
            typedPort == HTTPS_PORT -> "https://$typed".toHttpUrlOrNull()
            typedPort == HTTP_PORT || (atHome && typedPort != null) -> probe
            atHome -> probe.newBuilder().port(HTTP_PORT).build()
            else -> "https://$typed".toHttpUrlOrNull()
        }
    }

    fun passwordDigest(password: String): String = hex(MessageDigest.getInstance("SHA-256").digest(password.toByteArray()))

    /** Signs a GET's query or any other method's body; [path] is the whole path of the URL. */
    fun signature(method: String, path: String, query: Map<String, String>, body: String, nonce: String, timestamp: String): String {
        val data = if (method == "GET") query.toSortedMap().map { (key, value) -> "$key=$value" }.joinToString("&") else body
        return md5(listOf(SIGN_PREFIX, path, nonce, timestamp, md5(data), API_KEY).joinToString("_"))
    }

    fun authx(request: Request, body: String): String {
        val url = request.url
        val query = url.queryParameterNames.associateWith { url.queryParameter(it).orEmpty() }
        val nonce = Random.nextInt(100_000, 1_000_000).toString()
        val timestamp = System.currentTimeMillis().toString()
        return "nonce=$nonce&timestamp=$timestamp&sign=" + signature(request.method, url.encodedPath, query, body, nonce, timestamp)
    }

    private fun md5(text: String) = hex(MessageDigest.getInstance("MD5").digest(text.toByteArray()))
    private fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it) }
}

/**
 * Sends the session's cookie with everything fetched from its server: API calls, audio, HLS segments
 * and covers. It has to be a network interceptor, which sees each hop of a redirect: a song kept on a
 * cloud drive redirects to the drive's own host, and that one must not be handed the token.
 */
class FnosCookie(private val current: () -> ServerSession?) : Interceptor {
    override fun intercept(chain: Interceptor.Chain): Response {
        val request = chain.request()
        val session = request.tag(ServerSession::class.java) ?: current()
        if (session == null || session.kind != ServerKind.FNOS || !session.isServerOf(request.url)) return chain.proceed(request)
        // As JavaScript's encodeURIComponent has it: fnOS's own page writes the cookie with that.
        val token = URLEncoder.encode(session.accessToken, "UTF-8").replace("+", "%20").replace("%21", "!")
            .replace("%27", "'").replace("%28", "(").replace("%29", ")").replace("%7E", "~")
        return chain.proceed(request.newBuilder().header("Cookie", "music-token=$token").build())
    }

    private fun ServerSession.isServerOf(url: HttpUrl): Boolean {
        val server = serverUrl.toHttpUrlOrNull() ?: return false
        return url.scheme == server.scheme && url.host == server.host && url.port == server.port
    }
}

@Serializable
internal data class FnosPage(val list: List<FnosTrack> = emptyList(), val total: Int? = null)

@Serializable
internal data class FnosTrack(
    val guid: String,
    val title: String? = null,
    val coverId: String? = null,
    val year: Int? = null,
    val discNo: Int? = null,
    val trackNo: Int? = null,
    val duration: Long? = null,
    val isCue: Boolean = false,
    val createdAt: Long? = null,
    val accessStatus: Int? = null,
    val isFavorite: Boolean? = null,
    val album: FnosAlbum? = null,
    val artists: List<FnosArtist>? = null,
    val audioSpec: FnosAudioSpec? = null,
) {
    /** The file is gone or the account may not read it. */
    val isUnavailable: Boolean get() = (accessStatus ?: 0) != 0

    fun toItem(isBook: Boolean = false, lastPlayed: Instant? = null): AudioItem {
        val format = audioSpec?.format?.lowercase()?.takeIf { it.isNotBlank() && it != "cue" } ?: audioSpec?.codec?.lowercase()
        // An album without a cover of its own still has its tracks'.
        val cover = coverId?.takeIf { it.isNotBlank() }
        return AudioItem(
            id = guid,
            name = title.orEmpty(),
            album = album?.name,
            albumId = album?.guid?.takeIf { it.isNotBlank() },
            albumPrimaryImageTag = album?.coverId,
            artists = artists?.mapNotNull { it.name?.takeIf(String::isNotBlank) },
            type = if (isBook) "AudioBook" else "Audio",
            mediaType = "Audio",
            container = format,
            bitrate = audioSpec?.bitrate?.takeIf { it > 0 }?.toInt(),
            mediaSources = audioSpec?.codec?.let { codec ->
                listOf(EmbyMediaSource(container = format, mediaStreams = listOf(EmbyMediaStream(type = "Audio", codec = codec.lowercase()))))
            },
            runTimeTicks = duration?.let { it * 10_000L },
            indexNumber = trackNo?.takeIf { it > 0 },
            parentIndexNumber = discNo?.takeIf { it > 0 },
            productionYear = year?.takeIf { it > 0 },
            imageTags = cover?.let { mapOf("Primary" to it) },
            // Seconds or milliseconds, depending on the field and the version.
            dateCreated = createdAt?.takeIf { it > 0 }
                ?.let { (if (it < 100_000_000_000L) Instant.ofEpochSecond(it) else Instant.ofEpochMilli(it)).toString() },
            userData = EmbyUserData(isFavorite = isFavorite == true, lastPlayedDate = lastPlayed?.toString()),
            isCue = isCue,
            isMissing = isUnavailable,
        )
    }
}

@Serializable
internal data class FnosAlbum(val guid: String? = null, val name: String? = null, val coverId: String? = null)

@Serializable
internal data class FnosArtist(val name: String? = null)

@Serializable
internal data class FnosAudioSpec(val format: String? = null, val codec: String? = null, val bitrate: Double? = null, val path: String? = null)

@Serializable
private data class FnosPlaylist(val guid: String, val name: String? = null, val coverId: String? = null, val trackCount: Int? = null) {
    fun toPlaylist() = MusicPlaylist(guid, name.orEmpty(), trackCount, coverId?.takeIf { it.isNotBlank() })
}

@Serializable
private data class FnosPlaylists(val list: List<FnosPlaylist> = emptyList())

@Serializable
private data class FnosLibraries(val list: List<FnosLibrary> = emptyList())

@Serializable
private data class FnosLibrary(val name: String? = null, val path: String? = null) {
    val isAudiobooks: Boolean
        get() = listOf("audiobook", "audio book", "有声书", "听书").any { name?.contains(it, ignoreCase = true) == true }
}

@Serializable
private data class FnosConfig(val capabilities: FnosCapabilities? = null)

@Serializable
private data class FnosCapabilities(val folderView: Boolean? = null)

@Serializable
private data class FnosFolderView(val folder: FnosFolder? = null)

@Serializable
private data class FnosFolder(
    val name: String? = null, val path: String? = null, val isAdminDeleted: Boolean = false,
    val folders: List<FnosFolder>? = null, val tracks: List<FnosTrack>? = null,
)

@Serializable
private data class FnosLyrics(val list: List<FnosLyric> = emptyList(), val preferred: String? = null)

@Serializable
private data class FnosLyric(val guid: String? = null, val content: String? = null, val offset: Double? = null)

/**
 * 飞牛音乐, the music service of fnOS. Its API isn't published, so everything known about it is kept
 * in this file; docs/飞牛音乐接入规范.md has the rules all PrivSong apps follow.
 */
class FnosClient(http: OkHttpClient, deviceId: String) : MusicSource {
    override val kind = ServerKind.FNOS
    override val features = SourceFeatures(ordersPlaylists = false, keepsPositions = false, playlistNameLimit = 32)

    /** An API call goes where it's sent and nowhere else: a redirect would take the password along. */
    private val api = http.newBuilder().callTimeout(45, TimeUnit.SECONDS).followRedirects(false).followSslRedirects(false).build()
    private val deviceId = deviceId.replace("-", "").lowercase()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    // ---- Auth ----

    override suspend fun authenticate(server: String, username: String, password: String): ServerSession {
        val base = FnosProtocol.normalizedServerUrl(server)
        // Asked first, so a password is only sent to something that answers as fnOS Music does.
        try {
            call(null, get(base, "sys/config"))
        } catch (e: ServerException) {
            throw ServerException.Rejected("没有在这个地址找到飞牛音乐")
        }
        val login = post(base, "user/password-login") {
            put("username", username.trim())
            put("password", FnosProtocol.passwordDigest(password))
            put("deviceId", deviceId)
        }
        val data = try {
            call(null, login) as? JsonObject
        } catch (_: ServerException.Unauthorized) {
            throw ServerException.InvalidCredentials()
        }
        val user = data?.get("user") as? JsonObject
        val token = data?.text("userToken")
        val userId = user?.text("guid")
        if (token.isNullOrEmpty() || userId.isNullOrEmpty()) throw IOException("飞牛音乐没有返回登录信息")
        return ServerSession(base.toString(), userId, user?.text("name")?.ifEmpty { null } ?: username.trim(), token, ServerKind.FNOS)
    }

    override suspend fun signOut(session: ServerSession) {
        // First the transcodes, which it takes the login to end.
        for (id in letGo(keep = emptySet())) orNull("transcode quit") { send(session, "track/transcode/quit") { put("guid", id) } }
        call(session, post(session.serverUrl.toHttpUrlOrNull() ?: throw ServerException.InvalidUrl(), "user/logout", ""))
    }

    override suspend fun checkLogin(session: ServerSession) {
        call(session, get(session.serverUrl.toHttpUrlOrNull() ?: throw ServerException.InvalidUrl(), "user/me"))
    }

    // ---- Library ----

    override suspend fun libraryContent(session: ServerSession): LibraryContent = coroutineScope {
        val playlists = async { orNull("playlists") { playlists(session) } }
        val libraries = async { orNull("libraries") { fetch(session, "shared-library/list", FnosLibraries.serializer()).list } }
        val history = async { orNull("history") { page(session, "play-history/list", 1, HISTORY_SIZE).list } }
        val config = async { orNull("config") { fetch(session, "sys/config", FnosConfig.serializer()) } }
        val tracks = allTracks(session, "track/list", mapOf("sort" to "title,asc")).filterNot { it.isUnavailable }
        val bookRoots = libraries.await()?.filter { it.isAudiobooks }?.mapNotNull { it.path?.trimEnd('/')?.plus("/") }
        // The history comes newest first, without times: spaced a minute apart it keeps its order.
        val now = Instant.now()
        val played = history.await().orEmpty().withIndex().associate { (i, track) -> track.guid to now.minusSeconds(60L * (i + 1)) }
        val (books, music) = withContext(Dispatchers.Default) {
            tracks.map { track ->
                val isBook = bookRoots.orEmpty().any { track.audioSpec?.path?.startsWith(it) == true }
                track.toItem(isBook, played[track.guid])
            }.partition { it.isAudiobookAudio }
        }
        LibraryContent(
            songs = music,
            audiobookEpisodes = if (bookRoots == null) null else books,
            playlists = playlists.await(),
            recentlyAdded = music.sortedByDescending { it.dateCreatedMillis }.take(50),
            hasFolders = config.await()?.let { it.capabilities?.folderView == true },
        )
    }

    override suspend fun searchSongs(session: ServerSession, term: String, limit: Int): List<AudioItem> =
        page(session, "search/track", 1, limit, mapOf("q" to term)).list.filterNot { it.isUnavailable }.map { it.toItem() }

    override suspend fun favoriteSongs(session: ServerSession): List<AudioItem> =
        allTracks(session, "favorite-track/list").filterNot { it.isUnavailable }.map { it.toItem().withFavorite(true) }

    override suspend fun setFavorite(session: ServerSession, itemId: String, favorite: Boolean) {
        send(session, if (favorite) "favorite-track/create" else "favorite-track/delete") { put("trackGUID", itemId) }
    }

    /** fnOS keeps no positions: the ones saved on this device are all there is. */
    override suspend fun audiobookEpisodes(session: ServerSession, ids: List<String>): List<AudioItem> = emptyList()

    override suspend fun musicFolders(session: ServerSession): List<AudioItem> =
        fetch(session, "shared-library/list", FnosLibraries.serializer()).list.filterNot { it.isAudiobooks }
            .mapNotNull { library -> library.path?.let { AudioItem(id = it, name = library.name.orEmpty(), isFolder = true) } }

    override suspend fun folderChildren(session: ServerSession, parentId: String): List<AudioItem> {
        val query = mapOf("parentPath" to parentId, "sort" to "title,asc")
        val folder = fetch(session, "folder-view/list", FnosFolderView.serializer(), query).folder
        val folders = folder?.folders.orEmpty().filterNot { it.isAdminDeleted }
            .mapNotNull { child -> child.path?.let { AudioItem(id = it, name = child.name.orEmpty(), isFolder = true) } }
        return folders + folder?.tracks.orEmpty().filterNot { it.isUnavailable }.map { it.toItem() }
    }

    // ---- Playlists ----

    private suspend fun playlists(session: ServerSession): List<MusicPlaylist> =
        fetch(session, "playlist/list", FnosPlaylists.serializer()).list.map { it.toPlaylist() }
            .sortedWith(compareBy(TitleComparator) { it.name })

    override suspend fun playlistEntries(session: ServerSession, playlistId: String): List<AudioItem> =
        allTracks(session, "track/playlist-detail/list", mapOf("playlistGUID" to playlistId)).map { it.toItem() }

    override suspend fun createPlaylist(session: ServerSession, name: String): MusicPlaylist {
        require(name.isNotBlank()) { "请输入歌单名称" }
        val data = send(session, "playlist/create") { put("name", name.trim()) }
        val id = (data as? JsonObject)?.text("guid")?.takeIf { it.isNotEmpty() } ?: throw IOException("服务器没有返回新歌单编号")
        return MusicPlaylist(id, name.trim(), 0)
    }

    override suspend fun renamePlaylist(session: ServerSession, id: String, name: String) {
        require(name.isNotBlank()) { "请输入歌单名称" }
        // Editing sets the cover as well, so the one it has goes along.
        val current = fetch(session, "playlist/detail", FnosPlaylist.serializer(), mapOf("guid" to id))
        send(session, "playlist/edit") {
            put("guid", id)
            put("name", name.trim())
            current.coverId?.takeIf { it.isNotBlank() }?.let { put("coverId", it) }
        }
    }

    override suspend fun deletePlaylist(session: ServerSession, id: String) {
        send(session, "playlist/delete") { put("guid", id) }
    }

    /** Only what changed is sent: fnOS has no order to set, and holds a song once. */
    override suspend fun replacePlaylistSongs(session: ServerSession, id: String, expected: List<String>, replacement: List<String>) {
        val before = playlistEntries(session, id).map { it.id }
        if (before != expected) throw IOException("歌单已在其他设备修改，请重新打开后再编辑")
        val wanted = replacement.toSet()
        changeTracks(session, "playlist/remove-track", id, before.filterNot { it in wanted })
        changeTracks(session, "playlist/add-track", id, wanted - before.toSet())
        if (playlistEntries(session, id).mapTo(HashSet()) { it.id } != wanted) throw IOException("歌单没有完整保存，请重新打开并核对")
    }

    private suspend fun changeTracks(session: ServerSession, path: String, playlistId: String, ids: Collection<String>) {
        for (chunk in ids.chunked(200)) send(session, path) {
            put("guid", playlistId)
            putJsonArray("trackGUIDs") { chunk.forEach { add(it) } }
        }
    }

    // ---- Playback ----

    override suspend fun lyrics(session: ServerSession, item: AudioItem): ServerLyrics? {
        val found = fetch(session, "lyric/list", FnosLyrics.serializer(), mapOf("trackGUID" to item.id))
        val written = found.list.filterNot { it.content.isNullOrBlank() }
        val lyric = written.firstOrNull { it.guid == found.preferred } ?: written.firstOrNull() ?: return null
        return ServerLyrics(lyric.content.orEmpty(), lyric.offset?.toLong() ?: 0)
    }

    override fun originalFileUrl(session: ServerSession, item: AudioItem): String? =
        address(session, "track/stream")?.addQueryParameter("guid", item.id)?.build()?.toString()

    override fun streamCandidates(
        session: ServerSession, item: AudioItem, bitrate: Int?, playSessionId: String,
    ): List<StreamCandidate> {
        val kbps = bitrate?.let { it / 1000 }
        val original = originalFileUrl(session, item)?.takeUnless { item.isCue }?.let { StreamCandidate(it, isHls = false) }
        val flac = transcodeUrl(session, item, "flac", kbps ?: LOSSLESS_KBPS)
        val opus = transcodeUrl(session, item, "opus", kbps ?: LOSSLESS_KBPS)
        val order = when {
            !item.isCue && !needsTranscode(item) && !isOverLimit(item, bitrate) -> listOf(original, flac, opus)
            kbps != null -> listOf(opus, flac, original)
            else -> listOf(flac, opus, original)
        }
        return order.filterNotNull()
    }

    /**
     * The playlist address is the same for every codec, so what to ask for travels in the fragment,
     * which is never sent.
     */
    private fun transcodeUrl(session: ServerSession, item: AudioItem, codec: String, kbps: Int): StreamCandidate? =
        address(session, "track/hls/${item.id}/preset.m3u8")?.fragment("$codec-$kbps")?.build()
            ?.let { StreamCandidate(it.toString(), isHls = true) }

    private class Transcode(val output: String, val heartbeat: Job)

    private val transcodes = HashMap<String, Transcode>()

    override fun prepareStream(session: ServerSession, url: String) {
        val address = url.toHttpUrlOrNull() ?: return
        val output = address.fragment ?: return
        val (codec, kbps) = output.split('-').takeIf { it.size == 2 } ?: return
        val id = address.pathSegments.getOrNull(address.pathSize - 2) ?: return
        synchronized(transcodes) { if (transcodes[id]?.output == output) return }
        startTranscode(session, id, codec, kbps.toInt())
        val heartbeat = scope.launch {
            while (true) {
                delay(HEARTBEAT_MS)
                orNull("transcode heartbeat") {
                    send(session, "track/transcode/heartbeat") { put("guid", id); put("timestamp", System.currentTimeMillis() / 1000) }
                }
            }
        }
        synchronized(transcodes) { transcodes.put(id, Transcode(output, heartbeat)) }?.heartbeat?.cancel()
    }

    /** Asks until there is something to play. The server may take a moment to get going, which isn't a refusal. */
    private fun startTranscode(session: ServerSession, id: String, codec: String, kbps: Int) {
        val giveUpAt = System.nanoTime() + TimeUnit.SECONDS.toNanos(TRANSCODE_START_S)
        while (true) {
            val answer = callBlocking(session, post(session, "track/transcode") {
                put("guid", id)
                putJsonObject("output") { put("codec", codec); put("bitrate", kbps); put("channel", 2) }
            }) as? JsonObject
            val status = answer?.text("status")
            if (status == "ready" || status == "success") return
            val refused = status == null || status == "failed" || (answer?.get("errno")?.jsonPrimitive?.intOrNull ?: 0) != 0
            if (refused || System.nanoTime() > giveUpAt) throw IOException("飞牛音乐无法转码这首歌（$codec）")
            try {
                Thread.sleep(1_000)
            } catch (e: InterruptedException) {
                // The player has moved on.
                throw InterruptedIOException()
            }
        }
    }

    /** Stops keeping the transcodes of all songs but [keep] alive. Returns whose the server is to end. */
    private fun letGo(keep: Set<String>): List<String> = synchronized(transcodes) {
        transcodes.keys.filterNot { it in keep }.onEach { transcodes.remove(it)?.heartbeat?.cancel() }
    }

    override fun releaseStreams(session: ServerSession, keep: Set<String>) {
        for (id in letGo(keep)) scope.launch { orNull("transcode quit") { send(session, "track/transcode/quit") { put("guid", id) } } }
    }

    override suspend fun reportPlayback(
        session: ServerSession, event: PlaybackEvent, item: AudioItem, playSessionId: String, transcoding: Boolean,
        positionMs: Long, isPaused: Boolean,
    ) {
        if (event != PlaybackEvent.HEARD) return
        send(session, "event/report") {
            put("events", buildJsonArray {
                add(buildJsonObject {
                    put("eventType", "track_play")
                    put("occurredAt", System.currentTimeMillis())
                    putJsonObject("payload") { put("trackGUID", item.id) }
                })
            })
        }
    }

    // ---- Covers ----

    override fun imageUrl(session: ServerSession, item: AudioItem, size: Int): String? =
        coverUrl(session, item.imageTags?.get("Primary") ?: item.albumPrimaryImageTag, size)

    override fun imageUrl(session: ServerSession, playlist: MusicPlaylist, size: Int): String? = coverUrl(session, playlist.imageTag, size)

    private fun coverUrl(session: ServerSession, coverId: String?, size: Int): String? = coverId?.takeIf { it.isNotBlank() }?.let {
        address(session, "static/cover")?.addQueryParameter("coverId", it)?.addQueryParameter("size", "$size")?.build()?.toString()
    }

    // ---- Plumbing ----

    /**
     * Every page of a listing; once the first has come the rest is fetched four at a time. The server
     * may give fewer than asked for, and then counts its pages by that.
     */
    private suspend fun allTracks(session: ServerSession, path: String, query: Map<String, String> = emptyMap()): List<FnosTrack> {
        val first = page(session, path, 1, PAGE_SIZE, query)
        val total = first.total ?: first.list.size
        if (first.list.isEmpty() || first.list.size >= total) return first.list
        val size = first.list.size
        val gate = Semaphore(4)
        val rest = coroutineScope {
            (2..(total + size - 1) / size).map { n -> async { gate.withPermit { page(session, path, n, size, query).list } } }.awaitAll()
        }
        return (first.list + rest.flatten()).distinctBy { it.guid }
    }

    private suspend fun page(session: ServerSession, path: String, page: Int, size: Int, query: Map<String, String> = emptyMap()): FnosPage =
        fetch(session, path, FnosPage.serializer(), query + mapOf("page" to "$page", "size" to "$size"))

    private suspend fun <T> fetch(
        session: ServerSession, path: String, type: DeserializationStrategy<T>, query: Map<String, String> = emptyMap(),
    ): T {
        val base = session.serverUrl.toHttpUrlOrNull() ?: throw ServerException.InvalidUrl()
        val data = call(session, get(base, path, query))
        // Off the caller's thread: a page of songs takes long enough to hold up drawing.
        return withContext(Dispatchers.Default) {
            try {
                AppJson.decodeFromJsonElement(type, data)
            } catch (e: IllegalArgumentException) {
                throw IOException("无法解析服务器响应：${e.message}", e)
            }
        }
    }

    private suspend fun send(session: ServerSession, path: String, body: JsonObjectBuilder.() -> Unit): JsonElement =
        call(session, post(session, path, body))

    private fun address(session: ServerSession, path: String): HttpUrl.Builder? =
        session.serverUrl.toHttpUrlOrNull()?.newBuilder()?.addPathSegments(FnosProtocol.API + path)

    private fun get(base: HttpUrl, path: String, query: Map<String, String> = emptyMap()): Request {
        val url = base.newBuilder().addPathSegments(FnosProtocol.API + path)
        query.forEach { (key, value) -> url.addQueryParameter(key, value) }
        return signed(Request.Builder().url(url.build()).build(), "")
    }

    private fun post(session: ServerSession, path: String, body: JsonObjectBuilder.() -> Unit): Request =
        post(session.serverUrl.toHttpUrlOrNull() ?: throw ServerException.InvalidUrl(), path, body)

    private fun post(base: HttpUrl, path: String, body: JsonObjectBuilder.() -> Unit): Request = post(base, path, buildJsonObject(body).toString())

    private fun post(base: HttpUrl, path: String, text: String): Request {
        val request = Request.Builder().url(base.newBuilder().addPathSegments(FnosProtocol.API + path).build())
            .post(text.toByteArray().toRequestBody(JSON.takeIf { text.isNotEmpty() })).build()
        return signed(request, text)
    }

    private fun signed(request: Request, body: String): Request =
        request.newBuilder().header("authx", FnosProtocol.authx(request, body)).header("Accept", "application/json").build()

    private suspend fun call(session: ServerSession?, request: Request): JsonElement =
        withContext(Dispatchers.IO) { callBlocking(session, request) }

    /** The `data` of a reply. Failures can come as an HTTP status or as a code inside a 200. */
    private fun callBlocking(session: ServerSession?, request: Request): JsonElement {
        val tagged = request.newBuilder().tag(ServerSession::class.java, session ?: SIGNED_OUT).build()
        api.newCall(tagged).execute().use { response ->
            if (response.code == 401) throw ServerException.Unauthorized()
            if (!response.isSuccessful) throw ServerException.Server(response.code)
            val reply = runCatching { AppJson.parseToJsonElement(response.body?.string().orEmpty()).jsonObject }.getOrNull()
                ?: throw ServerException.Rejected("这个地址返回的不是飞牛音乐的内容")
            when (val code = reply["code"]?.jsonPrimitive?.intOrNull) {
                0 -> return reply["data"] ?: JsonNull
                UNAUTHORIZED -> throw ServerException.Unauthorized()
                NAME_TAKEN -> throw ServerException.Rejected("已经有同名的歌单")
                TOO_MANY_PLAYLISTS -> throw ServerException.Rejected("歌单数量已达上限")
                else -> throw ServerException.Rejected("飞牛音乐返回错误 $code：${reply.text("msg").orEmpty()}")
            }
        }
    }

    private fun JsonObject.text(key: String): String? = (this[key] as? JsonPrimitive)?.contentOrNull

    private companion object {
        val JSON = "application/json".toMediaType()
        const val PAGE_SIZE = 200
        const val HISTORY_SIZE = 100
        const val HEARTBEAT_MS = 10_000L
        /** How long the transcoder may take to get its first piece ready. */
        const val TRANSCODE_START_S = 20L
        /** What fnOS's own page asks for when it can't play a file itself. */
        const val LOSSLESS_KBPS = 320
        const val UNAUTHORIZED = 120_001
        const val NAME_TAKEN = 160_001
        const val TOO_MANY_PLAYLISTS = 160_002
        /** Tags requests made before there is a session, so the current account's cookie stays out of them. */
        val SIGNED_OUT = ServerSession("", "", "", "")
    }
}
