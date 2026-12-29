package com.privsong.app.data

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.put
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.IOException
import java.util.concurrent.TimeUnit

/**
 * Emby REST API, ported from the iOS app's EmbyClient: the same endpoints, query parameters and
 * fallbacks, so the server sees the same requests from both apps.
 */
class EmbyClient(private val http: OkHttpClient, private val deviceId: String) : MusicSource {
    override val kind = ServerKind.EMBY
    override val features = SourceFeatures(ordersPlaylists = true, keepsPositions = true, playlistNameLimit = 120)

    private val itemFields = "Album,AlbumId,AlbumArtist,AlbumPrimaryImageTag,Artists,Bitrate,Container," +
        "DateCreated,ImageTags,IndexNumber,MediaType,ParentId,ParentIndexNumber,PrimaryImageItemId," +
        "ProductionYear,RunTimeTicks,SortName,UserData"

    private val reportClient = http.newBuilder().callTimeout(15, TimeUnit.SECONDS).build()

    fun authorizationHeader(accessToken: String?): String {
        val parts = mutableListOf(
            "MediaBrowser Client=\"PrivSong\"",
            "Device=\"Android Tablet\"",
            "DeviceId=\"$deviceId\"",
            "Version=\"0.1.0\"",
        )
        if (accessToken != null) parts += "Token=\"$accessToken\""
        return parts.joinToString(", ")
    }

    // ---- Auth ----

    override suspend fun authenticate(server: String, username: String, password: String): ServerSession {
        val base = normalizedServerUrl(server)
        val body = buildJsonObject { put("Username", username); put("Pw", password) }.toString()
        val request = request(base, "Users/AuthenticateByName", null)
            .post(body.toRequestBody(JSON))
            .build()
        val response = try {
            send(request, EmbyAuthResponse.serializer())
        } catch (_: ServerException.Unauthorized) {
            // Here a 401 turns down the name and password, not a session.
            throw ServerException.InvalidCredentials()
        }
        return ServerSession(base.toString(), response.user.id, response.user.name.ifEmpty { username }, response.accessToken, ServerKind.EMBY)
    }

    // ---- Library ----

    suspend fun views(session: ServerSession): List<EmbyLibraryView> =
        send(
            request(session, "Users/${session.userId}/Views", mapOf("IncludeExternalContent" to "false")).build(),
            EmbyViewsResponse.serializer(),
        ).items

    override suspend fun libraryContent(session: ServerSession): LibraryContent = coroutineScope {
        val views = views(session)
        val musicViews = views.filter { it.isMusicLibrary }
        val bookViews = views.filter { it.isAudiobookLibrary }
        if (musicViews.isEmpty() && bookViews.isEmpty()) {
            // No library says music: look for audio anywhere the user can see, like the iOS app.
            val anywhere = allSongs(session, null, "IncludeItemTypes", "Audio")
                .ifEmpty { allSongs(session, null, "MediaTypes", "Audio") }
                .filter { it.isAudio && !it.isAudiobookAudio }
            if (anywhere.isEmpty()) throw ServerException.NoPlayableLibrary(views.map { "${it.name}(${it.collectionType ?: "unknown"})" })
            return@coroutineScope LibraryContent(anywhere, emptyList(), orNull("playlists") { playlists(session) },
                anywhere.sortedByDescending { it.dateCreatedMillis }.take(50))
        }
        val playlists = async { orNull("playlists") { playlists(session) } }
        val books = async { orNull("audiobooks") { audioIn(session, bookViews, "Audio,AudioBook") } }
        val recent = async { orNull("recently added") { recentSongs(session, musicViews, 50) } }
        val songs = audioIn(session, musicViews, "Audio").filter { !it.isAudiobookAudio }
        LibraryContent(songs, books.await(), playlists.await(), recent.await())
    }

    /** Audio in each library, by type filter first, then by media type. */
    private suspend fun audioIn(session: ServerSession, views: List<EmbyLibraryView>, types: String): List<AudioItem> {
        val songs = mutableListOf<AudioItem>()
        for (view in views) {
            val primary = allSongs(session, view.id, "IncludeItemTypes", types)
            if (primary.isNotEmpty()) { songs += primary; continue }
            songs += allSongs(session, view.id, "MediaTypes", "Audio")
        }
        return songs.distinctBy { it.id }
    }

    override suspend fun audiobookEpisodes(session: ServerSession, ids: List<String>): List<AudioItem> =
        ids.chunked(80).flatMap { chunk ->
            val query = mapOf("Ids" to chunk.joinToString(","), "Fields" to "UserData,RunTimeTicks", "Limit" to chunk.size.toString())
            send(request(session, "Users/${session.userId}/Items", query).build(), EmbyItemsResponse.serializer()).items
        }

    /** Every page of a listing; once the total is known the rest is fetched four pages at a time. */
    suspend fun allSongs(session: ServerSession, parentId: String?, filterName: String?, filterValue: String?): List<AudioItem> {
        val pageLimit = 200
        suspend fun page(start: Int) = songPage(session, parentId, filterName, filterValue, start, pageLimit, "SortName", "Ascending")
        val first = page(0)
        if (first.items.size < pageLimit) return first.items
        val total = first.totalRecordCount
        if (total == null) {
            val all = first.items.toMutableList()
            while (true) {
                val next = page(all.size)
                all += next.items
                if (next.items.size < pageLimit) break
            }
            return all
        }
        val gate = Semaphore(4)
        val rest = coroutineScope {
            (pageLimit until total step pageLimit).map { start -> async { gate.withPermit { page(start).items } } }.awaitAll()
        }
        return first.items + rest.flatten()
    }

    suspend fun songPage(
        session: ServerSession,
        parentId: String?,
        filterName: String?,
        filterValue: String?,
        startIndex: Int,
        limit: Int,
        sortBy: String,
        sortOrder: String,
        extra: Map<String, String> = emptyMap(),
        searchTerm: String? = null,
    ): EmbyItemsResponse {
        val query = linkedMapOf<String, String>()
        if (filterName != null && filterValue != null) query[filterName] = filterValue
        query["Recursive"] = "true"
        query["Fields"] = itemFields
        query["SortBy"] = sortBy
        query["SortOrder"] = sortOrder
        query["StartIndex"] = startIndex.toString()
        query["Limit"] = limit.toString()
        if (parentId != null) query["ParentId"] = parentId
        query.putAll(extra)
        if (!searchTerm.isNullOrBlank()) query["SearchTerm"] = searchTerm
        return send(request(session, "Users/${session.userId}/Items", query).build(), EmbyItemsResponse.serializer())
    }

    private suspend fun recentSongs(
        session: ServerSession, views: List<EmbyLibraryView>, limit: Int,
    ): List<AudioItem> {
        val songs = views.flatMap { view ->
            songPage(session, view.id, "IncludeItemTypes", "Audio", 0, limit, "DateCreated", "Descending").items
                .filter { it.isAudio && !it.isAudiobookAudio }
        }.distinctBy { it.id }
        return songs.sortedByDescending { it.dateCreatedMillis }.take(limit)
    }

    override suspend fun searchSongs(session: ServerSession, term: String, limit: Int): List<AudioItem> {
        val views = views(session).filter { it.isMusicLibrary }
        return views.flatMap { view ->
            songPage(session, view.id, "IncludeItemTypes", "Audio", 0, limit, "SortName", "Ascending", searchTerm = term).items
        }.filter { it.isAudio && !it.isAudiobookAudio }.distinctBy { it.id }.take(limit)
    }

    suspend fun playlists(session: ServerSession): List<MusicPlaylist> {
        val items = paginate(100) { start, limit ->
            send(
                request(session, "Users/${session.userId}/Items", linkedMapOf(
                    "Recursive" to "true",
                    "IncludeItemTypes" to "Playlist",
                    "Fields" to "ChildCount,DateCreated,ImageTags",
                    "SortBy" to "SortName",
                    "SortOrder" to "Ascending",
                    "StartIndex" to start.toString(),
                    "Limit" to limit.toString(),
                )).build(),
                EmbyItemsResponse.serializer(),
            )
        }
        return items.map { MusicPlaylist(it.id, it.name, it.childCount, it.imageTags?.get("Primary")) }
            .sortedWith(compareBy(TitleComparator) { it.name })
    }

    override suspend fun playlistEntries(session: ServerSession, playlistId: String): List<AudioItem> =
        paginate(200) { start, limit ->
            send(
                request(session, "Playlists/$playlistId/Items", linkedMapOf(
                    "UserId" to session.userId,
                    "Fields" to "$itemFields,PlaylistItemId",
                    "StartIndex" to start.toString(),
                    "Limit" to limit.toString(),
                )).header("Cache-Control", "no-cache").build(),
                EmbyItemsResponse.serializer(),
            )
        }

    override suspend fun createPlaylist(session: ServerSession, name: String): MusicPlaylist {
        require(name.isNotBlank()) { "请输入歌单名称" }
        val query = mapOf("UserId" to session.userId, "Name" to name.trim(), "MediaType" to "Audio")
        val response = AppJson.parseToJsonElement(sendRaw(request(session, "Playlists", query).post(EMPTY_BODY).build())).jsonObject
        val id = (response["Id"] ?: response["PlaylistId"])?.jsonPrimitive?.contentOrNull
            ?.takeIf { it.isNotBlank() } ?: throw IOException("服务器没有返回新歌单编号")
        return MusicPlaylist(id, name.trim(), 0)
    }

    override suspend fun renamePlaylist(session: ServerSession, id: String, name: String) {
        require(name.isNotBlank()) { "请输入歌单名称" }
        suspend fun readItem(): JsonObject = AppJson.parseToJsonElement(
            sendRaw(request(session, "Users/${session.userId}/Items/$id").header("Cache-Control", "no-cache").build()),
        ).jsonObject
        val item = readItem()
        val updated = JsonObject(item + mapOf("Name" to JsonPrimitive(name.trim()), "SortName" to JsonPrimitive(name.trim())))
        sendRaw(request(session, "Items/$id").post(updated.toString().toRequestBody(JSON)).build())
        if (readItem()["Name"]?.jsonPrimitive?.contentOrNull != name.trim()) throw IOException("服务器未保存歌单名称")
    }

    override suspend fun deletePlaylist(session: ServerSession, id: String) {
        val params = mapOf("Ids" to id)
        sendRaw(request(session, "Items/Delete", params).post(EMPTY_BODY).build())
        if (playlists(session).any { it.id == id }) throw IOException("服务器未删除此歌单，请检查 Emby 权限")
    }

    override suspend fun replacePlaylistSongs(session: ServerSession, id: String, expected: List<String>, replacement: List<String>) {
        val original = playlistEntries(session, id)
        val originalIds = original.map { it.id }
        if (originalIds != expected) throw IOException("歌单已在其他设备修改，请重新打开后再编辑")
        if (originalIds == replacement) return
        val appendOnly = replacement.take(originalIds.size) == originalIds
        val entriesToRemove = if (appendOnly) emptyList() else editableEntryIds(original)
        try {
            mutatePlaylistItems(session, id, entriesToRemove, remove = true)
            mutatePlaylistItems(session, id, if (appendOnly) replacement.drop(originalIds.size) else replacement, remove = false)
            if (playlistEntries(session, id).map { it.id } != replacement) throw IOException("服务器返回的曲目顺序不符")
        } catch (error: Exception) {
            val restored = withContext(NonCancellable) {
                runCatching {
                    val current = playlistEntries(session, id)
                    if (current.map { it.id } != originalIds) {
                        mutatePlaylistItems(session, id, editableEntryIds(current), remove = true)
                        mutatePlaylistItems(session, id, originalIds, remove = false)
                    }
                }
                runCatching { playlistEntries(session, id).map { it.id } == originalIds }.getOrDefault(false)
            }
            if (error is CancellationException) throw error
            throw IOException(if (restored) "歌单保存失败，原曲目已恢复" else "歌单保存中断，请重新打开并核对服务器上的曲目", error)
        }
    }

    private fun editableEntryIds(items: List<AudioItem>): List<String> =
        items.map { it.playlistItemId?.takeIf(String::isNotBlank) ?: throw IOException("此服务器未返回歌单条目编号") }

    private suspend fun mutatePlaylistItems(session: ServerSession, id: String, ids: List<String>, remove: Boolean) {
        for (chunk in ids.chunked(80)) {
            val params = mapOf("UserId" to session.userId, (if (remove) "EntryIds" else "Ids") to chunk.joinToString(","))
            val builder = request(session, "Playlists/$id/Items", params)
            sendRaw((if (remove) builder.delete() else builder.post(EMPTY_BODY)).build())
        }
    }

    override suspend fun musicFolders(session: ServerSession): List<AudioItem> =
        views(session).filter { it.isMusicLibrary }.map { AudioItem(id = it.id, name = it.name, isFolder = true) }

    override suspend fun folderChildren(session: ServerSession, parentId: String): List<AudioItem> =
        paginate(200) { start, limit ->
            val query = mapOf("ParentId" to parentId, "Recursive" to "false", "SortBy" to "IsFolder,SortName",
                "StartIndex" to start.toString(), "Limit" to limit.toString(), "Fields" to itemFields)
            send(request(session, "Users/${session.userId}/Items", query).build(), EmbyItemsResponse.serializer())
        }.filter { it.isFolder == true || (it.isAudio && !it.isAudiobookAudio) }

    override suspend fun favoriteSongs(session: ServerSession): List<AudioItem> {
        val views = views(session).filter { it.isMusicLibrary }
        val parents: List<String?> = views.map { it.id }.ifEmpty { listOf(null) }
        return parents.flatMap { parent ->
            paginate(200) { start, limit ->
                songPage(session, parent, "IncludeItemTypes", "Audio", start, limit, "SortName", "Ascending",
                    extra = mapOf("Filters" to "IsFavorite"))
            }
        }.filter { it.isAudio && !it.isAudiobookAudio }.distinctBy { it.id }
    }

    override suspend fun setFavorite(session: ServerSession, itemId: String, favorite: Boolean) {
        val builder = request(session, "Users/${session.userId}/FavoriteItems/$itemId")
        sendRaw((if (favorite) builder.post(EMPTY_BODY) else builder.delete()).build())
    }

    // ---- Playback ----

    /** Emby songs carry their lyrics in the file. */
    override suspend fun lyrics(session: ServerSession, item: AudioItem): ServerLyrics? = null

    override fun originalFileUrl(session: ServerSession, item: AudioItem): String? =
        session.serverUrl.toHttpUrlOrNull()?.newBuilder()?.addPathSegments("Audio/${item.id}/stream")
            ?.addQueryParameter("Static", "true")
            ?.addQueryParameter("api_key", session.accessToken)
            ?.build()?.toString()

    /**
     * Stream URLs for `item`, best first, as the iOS app orders them: the transcode when the quality
     * asks for one, then the original file, then its download. The token also travels in the URL:
     * HLS segment URLs are generated by Emby from the playlist URL's query.
     */
    override fun streamCandidates(
        session: ServerSession, item: AudioItem, bitrate: Int?, playSessionId: String,
    ): List<StreamCandidate> {
        val base = session.serverUrl.toHttpUrlOrNull() ?: return emptyList()
        val list = mutableListOf<StreamCandidate>()
        val transcode = bitrate ?: if (needsTranscode(item)) 320_000 else null
        if (transcode != null) {
            val b = base.newBuilder().addPathSegments("Audio/${item.id}/universal")
                .addQueryParameter("UserId", session.userId)
                .addQueryParameter("DeviceId", deviceId)
                .addQueryParameter("PlaySessionId", playSessionId)
                .addQueryParameter("Static", "false")
                .addQueryParameter("Container", "ts")
                .addQueryParameter("TranscodingContainer", "ts")
                .addQueryParameter("TranscodingProtocol", "hls")
                .addQueryParameter("AudioCodec", "aac")
                .addQueryParameter("AudioBitRate", "$transcode")
                .addQueryParameter("MaxAudioBitrate", "$transcode")
                .addQueryParameter("MaxStreamingBitrate", "$transcode")
                .addQueryParameter("EnableAutoStreamCopy", "false")
                .addQueryParameter("EnableDirectPlay", "false")
                .addQueryParameter("EnableDirectStream", "false")
                .addQueryParameter("api_key", session.accessToken)
            item.mediaSources?.firstOrNull()?.id?.takeIf { it.isNotEmpty() }?.let { b.addQueryParameter("MediaSourceId", it) }
            list += StreamCandidate(b.build().toString(), isHls = true)
        }
        val original = base.newBuilder().addPathSegments("Audio/${item.id}/stream")
            .addQueryParameter("Static", "true")
            .addQueryParameter("PlaySessionId", playSessionId)
            .addQueryParameter("api_key", session.accessToken)
            .build().toString()
        val download = base.newBuilder().addPathSegments("Items/${item.id}/Download")
            .addQueryParameter("api_key", session.accessToken)
            .build().toString()
        list += StreamCandidate(original, isHls = false)
        list += StreamCandidate(download, isHls = false)
        // The transcode last as well, for a file this device turns out not to decode.
        if (transcode == null) {
            list += streamCandidates(session, item, 320_000, playSessionId).first()
        }
        return list.distinct()
    }

    override suspend fun reportPlayback(
        session: ServerSession, event: PlaybackEvent, item: AudioItem, playSessionId: String, transcoding: Boolean,
        positionMs: Long, isPaused: Boolean,
    ) {
        val path = when (event) {
            PlaybackEvent.STARTED -> "Sessions/Playing"
            PlaybackEvent.HEARD -> return
            PlaybackEvent.PROGRESS -> "Sessions/Playing/Progress"
            PlaybackEvent.STOPPED -> "Sessions/Playing/Stopped"
        }
        val body = buildJsonObject {
            put("ItemId", item.id)
            put("PlaySessionId", playSessionId)
            put("PlayMethod", if (transcoding) "Transcode" else "DirectStream")
            put("PositionTicks", positionMs * 10_000L)
            put("IsPaused", isPaused)
            put("IsMuted", false)
            put("VolumeLevel", 100)
            item.mediaSources?.firstOrNull()?.id?.takeIf { it.isNotEmpty() }?.let { put("MediaSourceId", it) }
            if (event == PlaybackEvent.STARTED) {
                put("CanSeek", true)
                put("QueueableMediaTypes", buildJsonArray { add(kotlinx.serialization.json.JsonPrimitive("Audio")) })
            }
        }.toString()
        val request = request(session, path).post(body.toRequestBody(JSON)).build()
        withContext(Dispatchers.IO) {
            reportClient.newCall(request).execute().use { r ->
                if (r.code == 401) throw ServerException.Unauthorized()
            }
        }
    }

    override fun imageUrl(session: ServerSession, item: AudioItem, size: Int): String? {
        val (imageItemId, tag) = when {
            !item.imageTags?.get("Primary").isNullOrEmpty() -> item.id to item.imageTags!!["Primary"]
            !item.primaryImageItemId.isNullOrEmpty() ->
                item.primaryImageItemId to (if (item.primaryImageItemId == item.albumId) item.albumPrimaryImageTag else null)
            !item.albumId.isNullOrEmpty() && !item.albumPrimaryImageTag.isNullOrEmpty() -> item.albumId to item.albumPrimaryImageTag
            else -> return null
        }
        return imageUrl(session, imageItemId!!, tag, size)
    }

    override fun imageUrl(session: ServerSession, playlist: MusicPlaylist, size: Int): String? =
        playlist.imageTag?.let { imageUrl(session, playlist.id, it, size) }

    private fun imageUrl(session: ServerSession, itemId: String, tag: String?, size: Int): String? {
        val b = session.serverUrl.toHttpUrlOrNull()?.newBuilder() ?: return null
        b.addPathSegments("Items/$itemId/Images/Primary")
            .addQueryParameter("maxHeight", "$size")
            .addQueryParameter("maxWidth", "$size")
            .addQueryParameter("quality", "90")
        if (!tag.isNullOrEmpty()) b.addQueryParameter("Tag", tag)
        return b.build().toString()
    }

    // ---- Plumbing ----

    private fun request(session: ServerSession, path: String, query: Map<String, String> = emptyMap()): Request.Builder =
        request(session.serverUrl.toHttpUrlOrNull() ?: throw ServerException.InvalidUrl(), path, session.accessToken, query)

    private fun request(base: HttpUrl, path: String, token: String?, query: Map<String, String> = emptyMap()): Request.Builder {
        val url = base.newBuilder().addPathSegments(path).apply {
            // OkHttp escapes "+" in query values, so "C++" and "Rock+Pop" reach Emby intact.
            query.forEach { (k, v) -> addQueryParameter(k, v) }
        }.build()
        return Request.Builder().url(url).header("X-Emby-Authorization", authorizationHeader(token)).header("Accept", "application/json")
    }

    private suspend fun <T> send(request: Request, serializer: kotlinx.serialization.KSerializer<T>): T {
        val text = sendRaw(request)
        // Off the caller's thread: the library asks from the main one, and a page of 200 songs
        // takes long enough to parse there to hold up drawing.
        return withContext(Dispatchers.Default) {
            try {
                AppJson.decodeFromString(serializer, text)
            } catch (e: Exception) {
                throw IOException("无法解析服务器响应：${e.message}", e)
            }
        }
    }

    private suspend fun sendRaw(request: Request): String = withContext(Dispatchers.IO) {
        http.newCall(request).execute().use { response ->
            when {
                response.code == 401 -> throw ServerException.Unauthorized()
                !response.isSuccessful -> throw ServerException.Server(response.code)
                else -> response.body?.string().orEmpty()
            }
        }
    }

    private suspend fun paginate(pageSize: Int, fetch: suspend (Int, Int) -> EmbyItemsResponse): List<AudioItem> {
        val items = mutableListOf<AudioItem>()
        while (true) {
            val page = fetch(items.size, pageSize)
            items += page.items
            if (page.items.size < pageSize) break
            if (page.totalRecordCount != null && items.size >= page.totalRecordCount) break
        }
        return items
    }

    companion object {
        private val JSON = "application/json".toMediaType()
        private val EMPTY_BODY = ByteArray(0).toRequestBody(null)

        /** Defaults to HTTPS like the iOS app; http:// must be typed out. */
        fun normalizedServerUrl(raw: String): HttpUrl {
            var value = raw.trim()
            if (!value.contains("://")) value = "https://$value"
            val url = value.toHttpUrlOrNull() ?: throw ServerException.InvalidUrl()
            if (url.username.isNotEmpty() || url.query != null || url.fragment != null) throw ServerException.InvalidUrl()
            return if (url.encodedPath.endsWith("/")) url else url.newBuilder().addPathSegment("").build()
        }
    }
}
