package com.privsong.app.data

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.serializer

internal class AccountActivity(private val context: Context, accountId: String?) {
    private val strings = ListSerializer(String.serializer())
    private var preferences = accountId?.let(::preferencesFor)
    private val _playedIds = MutableStateFlow(read("played"))
    private val _searches = MutableStateFlow(read("searches"))
    private val _playlistOrder = MutableStateFlow(read("playlist_order"))
    val playedIds = _playedIds.asStateFlow()
    val searches = _searches.asStateFlow()
    val playlistOrder = _playlistOrder.asStateFlow()

    fun selectAccount(accountId: String?) {
        preferences = accountId?.let(::preferencesFor)
        _playedIds.value = read("played")
        _searches.value = read("searches")
        _playlistOrder.value = read("playlist_order")
    }

    fun recordPlayback(id: String) = write("played", _playedIds, listOf(id) + _playedIds.value.filter { it != id }.take(99))

    fun recordSearch(value: String) {
        val term = value.trim()
        if (term.isNotEmpty()) write("searches", _searches, listOf(term) + _searches.value.filterNot { it.equals(term, true) }.take(19))
    }

    fun removeSearch(term: String) = write("searches", _searches, _searches.value.filterNot { it.equals(term, true) })
    fun clearSearches() = write("searches", _searches, emptyList())
    fun setPlaylistOrder(ids: List<String>) = write("playlist_order", _playlistOrder, ids)

    private fun preferencesFor(id: String) = context.getSharedPreferences("activity-$id", Context.MODE_PRIVATE)

    private fun read(key: String) = preferences?.getString(key, null)?.let {
        runCatching { AppJson.decodeFromString(strings, it) }.getOrNull()
    }.orEmpty()

    private fun write(key: String, state: MutableStateFlow<List<String>>, value: List<String>) {
        if (state.value == value || preferences == null) return
        preferences?.edit()?.putString(key, AppJson.encodeToString(strings, value))?.apply()
        state.value = value
    }
}

internal fun orderedPlaylists(playlists: List<MusicPlaylist>, order: List<String>): List<MusicPlaylist> {
    val byId = playlists.associateBy { it.id }
    val ordered = order.mapNotNull(byId::get)
    val placed = order.toHashSet()
    return ordered + playlists.filterNot { it.id in placed }
}

internal fun List<EmbyAudioItem>.recentlyPlayed(ids: List<String>): List<EmbyAudioItem> {
    val byId = associateBy { it.id }
    val local = ids.mapNotNull(byId::get)
    val recorded = local.mapTo(HashSet()) { it.id }
    val fromServer = asSequence().filterNot { it.id in recorded }
        .map { it to (it.userData?.lastPlayedMillis ?: 0L) }
        .filter { (_, time) -> time > 0 }
        .sortedByDescending { (_, time) -> time }
        .take((100 - local.size).coerceAtLeast(0)).map { (song, _) -> song }.toList()
    return local + fromServer
}
