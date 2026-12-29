package com.privsong.app.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.History
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.privsong.app.data.AudioItem
import com.privsong.app.data.LibrarySearchResults
import com.privsong.app.data.SearchMatch
import com.privsong.app.data.searchLibrary
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

@Composable
fun SearchScreen(nav: AppNav) {
    val library by nav.repo.library.collectAsStateWithLifecycle()
    val recent by nav.repo.activity.searches.collectAsStateWithLifecycle()
    val playerState by nav.player.state.collectAsStateWithLifecycle()
    var query by rememberSaveable { mutableStateOf("") }
    var resultTerm by remember { mutableStateOf("") }
    var results by remember { mutableStateOf(LibrarySearchResults()) }
    var serverSongs by remember { mutableStateOf(emptyList<AudioItem>()) }
    var searchingServer by remember { mutableStateOf(false) }
    var serverError by remember { mutableStateOf(false) }
    val term = query.trim()
    val motion = LocalMotion.current
    val focus = LocalFocusManager.current
    val keyboard = LocalSoftwareKeyboardController.current

    fun submit(value: String = term) {
        query = value
        nav.repo.activity.recordSearch(value)
        focus.clearFocus()
        keyboard?.hide()
    }

    LaunchedEffect(term, library.songs, library.albums, library.artists) {
        if (term.isEmpty()) { resultTerm = ""; return@LaunchedEffect }
        delay(220)
        val matched = withContext(Dispatchers.Default) { searchLibrary(library, term) }
        results = matched
        serverSongs = emptyList()
        serverError = false
        searchingServer = matched.songs.isEmpty()
        resultTerm = term
        if (searchingServer) {
            try {
                serverSongs = nav.repo.searchServer(term)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                serverError = true
            } finally {
                searchingServer = false
            }
        }
    }

    Column(Modifier.fillMaxSize()) {
        OutlinedTextField(
            value = query, onValueChange = { query = it }, singleLine = true,
            label = { Text("搜索资料库") }, placeholder = { Text("歌曲、专辑、艺人") },
            leadingIcon = { Icon(Icons.Rounded.Search, null) },
            trailingIcon = {
                if (query.isNotEmpty()) IconButton(onClick = { query = ""; resultTerm = "" }) { Icon(Icons.Rounded.Close, "清除搜索词") }
            },
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
            keyboardActions = KeyboardActions(onSearch = { submit() }),
            shape = RoundedCornerShape(12.dp),
            modifier = Modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 8.dp),
        )

        if (term.isEmpty()) {
            if (recent.isEmpty()) EmptyState("输入关键字搜索资料库") else LazyColumn(
                Modifier.fillMaxSize().risesIn(), contentPadding = PaddingValues(horizontal = 24.dp, vertical = 4.dp),
            ) {
                item {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("搜索历史", style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f))
                        TextButton(onClick = nav.repo.activity::clearSearches) { Text("清空历史") }
                    }
                }
                items(recent, key = { it }) { item ->
                    Row((if (motion) Modifier.animateItem() else Modifier).fillMaxWidth().heightIn(min = 50.dp), verticalAlignment = Alignment.CenterVertically) {
                        Row(Modifier.weight(1f).heightIn(min = 48.dp).clickable { submit(item) },
                            horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                            Icon(Icons.Rounded.History, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
                            Text(item, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                        IconButton(onClick = { nav.repo.activity.removeSearch(item) }) { Icon(Icons.Rounded.Close, "移除搜索记录：$item") }
                    }
                }
            }
            return@Column
        }
        // With motion the last results stay until the next are in, which then move into place.
        if (resultTerm != term && !(motion && resultTerm.isNotEmpty())) return@Column

        val songs = results.songs.ifEmpty { serverSongs }
        val albums = results.albums
        val artists = results.artists
        if (results.suggestions.isNotEmpty()) {
            LazyRow(contentPadding = PaddingValues(horizontal = 24.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                items(results.suggestions, key = { it }) { suggestion ->
                    FilterChip(selected = false, onClick = { submit(suggestion) }, modifier = Modifier.widthIn(max = 245.dp),
                        label = { Text(suggestion, maxLines = 1, overflow = TextOverflow.Ellipsis) })
                }
            }
        }
        if (songs.isEmpty() && albums.isEmpty() && artists.isEmpty()) {
            if (searchingServer) Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
            else EmptyState(if (serverError) "搜索服务器失败，请稍后重试" else "没有找到「$term」")
            return@Column
        }

        fun play(song: AudioItem, index: Int = songs.indexOfFirst { it.id == song.id }) {
            submit()
            if (index >= 0) nav.player.play(songs, index) else nav.player.play(listOf(song))
        }

        LazyColumn(Modifier.fillMaxSize().risesIn(), contentPadding = PaddingValues(bottom = 12.dp)) {
            results.best?.let { best ->
                item {
                    SectionHeader("最佳匹配")
                    when (best) {
                        is SearchMatch.Song -> SearchHighlight(best.value.name, "歌曲 · ${best.value.artistLine}", nav.repo.imageUrl(best.value, 160)) { play(best.value) }
                        is SearchMatch.Album -> SearchHighlight(best.value.title, "专辑 · ${best.value.artist}",
                            nav.repo.imageUrl(best.value.representativeSong, 160)) { submit(); nav.push(Route.Album(best.value.id)) }
                        is SearchMatch.Artist -> SearchHighlight(best.value.name, "艺人", nav.repo.imageUrl(best.value.representativeSong, 160)) {
                            submit(); nav.push(Route.Artist(best.value.name))
                        }
                    }
                }
            }
            if (songs.isNotEmpty()) {
                item {
                    SectionHeader("歌曲", action = "查看全部".takeIf { songs.size > 6 }) {
                        submit()
                        nav.push(Route.Songs("歌曲 · $term", songs))
                    }
                }
                itemsIndexed(songs.take(6), key = { _, song -> song.id }) { index, song ->
                    SongRow(song, nav.actions, isCurrent = song.id == playerState.current?.id, onClick = { play(song, index) },
                        modifier = if (motion) Modifier.animateItem() else Modifier)
                }
            }
            if (artists.isNotEmpty()) item {
                SectionHeader("艺人")
                LazyRow(contentPadding = PaddingValues(horizontal = 18.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    items(artists, key = { it.id }) { artist ->
                        MediaCard(artist.name, null, nav.repo.imageUrl(artist.representativeSong), width = 120.dp, circle = true,
                            placeholderIcon = Icons.Rounded.Person) { submit(); nav.push(Route.Artist(artist.name)) }
                    }
                }
            }
            if (albums.isNotEmpty()) item {
                SectionHeader("专辑")
                LazyRow(contentPadding = PaddingValues(horizontal = 18.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    items(albums, key = { it.id }) { album ->
                        MediaCard(album.title, album.artist, nav.repo.imageUrl(album.representativeSong), width = 140.dp) {
                            submit(); nav.push(Route.Album(album.id))
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun SearchHighlight(title: String, detail: String, imageUrl: String?, onClick: () -> Unit) {
    Surface(onClick = onClick, modifier = Modifier.fillMaxWidth().padding(horizontal = 24.dp),
        shape = RoundedCornerShape(12.dp), color = MaterialTheme.colorScheme.surfaceContainerHigh) {
        Row(Modifier.padding(10.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Artwork(imageUrl, Modifier.size(48.dp), shape = RoundedCornerShape(6.dp), sizePx = 160)
            Column(Modifier.weight(1f)) {
                Text(title, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(detail, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}
