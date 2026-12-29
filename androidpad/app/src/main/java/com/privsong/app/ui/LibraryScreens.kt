package com.privsong.app.ui

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.MenuBook
import androidx.compose.material.icons.automirrored.rounded.QueueMusic
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ScrollableTabRow
import androidx.compose.material3.Tab
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.privsong.app.data.AudiobookListeningState
import com.privsong.app.data.AudioItem
import com.privsong.app.data.MusicPlaylist
import com.privsong.app.data.clockText
import com.privsong.app.data.recentlyPlayed
import kotlinx.coroutines.CancellationException

private enum class LibraryTab(val title: String) { SONGS("歌曲"), ALBUMS("专辑"), ARTISTS("艺人"), PLAYLISTS("歌单"), BOOKS("有声书") }

@Composable
fun LibraryScreen(nav: AppNav) {
    val library by nav.repo.library.collectAsStateWithLifecycle()
    val playerState by nav.player.state.collectAsStateWithLifecycle()
    var tab by rememberSaveable { mutableStateOf(LibraryTab.SONGS) }
    val tabs = LibraryTab.entries.filter { it != LibraryTab.BOOKS || library.audiobooks.isNotEmpty() }

    Column(Modifier.fillMaxSize()) {
        Row(Modifier.fillMaxWidth().padding(start = 24.dp, end = 12.dp, top = 16.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("资料库", style = MaterialTheme.typography.headlineMedium, modifier = Modifier.weight(1f))
            if (library.snapshot.hasFolders) Text("文件夹", color = MaterialTheme.colorScheme.primary,
                modifier = Modifier.clickable { nav.push(Route.Folder(null)) }.padding(8.dp))
            Text("我喜欢的", color = MaterialTheme.colorScheme.primary,
                modifier = Modifier.clickable { nav.push(Route.Favorites) }.padding(8.dp))
        }
        ScrollableTabRow(
            selectedTabIndex = tabs.indexOf(tab).coerceAtLeast(0),
            edgePadding = 16.dp,
            containerColor = MaterialTheme.colorScheme.background,
            divider = {},
        ) {
            tabs.forEach { t ->
                Tab(selected = t == tab, onClick = { tab = t }, text = { Text(t.title) },
                    selectedContentColor = MaterialTheme.colorScheme.primary, unselectedContentColor = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        val page: @Composable (LibraryTab) -> Unit = { shown ->
            when {
                shown == LibraryTab.PLAYLISTS -> PlaylistManager(nav)
                library.isEmpty && library.isRefreshing -> EmptyState("正在载入资料库…")
                library.isEmpty -> EmptyState(library.error?.let { "载入失败：$it" } ?: "资料库里还没有歌曲")
                else -> when (shown) {
                    LibraryTab.SONGS -> SongList(library.songs, nav, playerState.current?.id, header = {
                        item {
                            PlayShuffleButtons(
                                onPlay = { nav.player.play(library.songs, 0) },
                                onShuffle = { nav.player.play(library.songs, shuffle = true) },
                                modifier = Modifier.padding(horizontal = 24.dp, vertical = 8.dp),
                            )
                        }
                    })
                    LibraryTab.ALBUMS -> CardGrid(library.albums, key = { it.id }) { album ->
                        MediaCard(album.title, album.artist, nav.repo.imageUrl(album.representativeSong, CARD_IMAGE_PX), width = null) {
                            nav.push(Route.Album(album.id))
                        }
                    }
                    LibraryTab.ARTISTS -> CardGrid(library.artists, key = { it.id }) { artist ->
                        MediaCard(artist.name, "${artist.songs.size} 首", nav.repo.imageUrl(artist.representativeSong, CARD_IMAGE_PX),
                            width = null, circle = true, placeholderIcon = Icons.Rounded.Person) { nav.push(Route.Artist(artist.name)) }
                    }
                    LibraryTab.PLAYLISTS -> Unit
                    LibraryTab.BOOKS -> CardGrid(library.audiobooks, key = { it.id }) { book ->
                        MediaCard(book.title, book.author, nav.repo.imageUrl(book.representativeEpisode, CARD_IMAGE_PX), width = null,
                            placeholderIcon = Icons.AutoMirrored.Rounded.MenuBook) { nav.push(Route.Audiobook(book.id)) }
                    }
                }
            }
        }
        // Towards the tab that was picked.
        if (LocalMotion.current) AnimatedContent(
            tab, Modifier.fillMaxSize(), label = "library",
            transitionSpec = {
                val way = if (targetState > initialState) 1 else -1
                (slideInHorizontally(swiftSpring(0.35f)) { way * it / 6 } + fadeIn(tween(200))) togetherWith fadeOut(tween(110))
            },
        ) { page(it) }
        else page(tab)
    }
}

@Composable
private fun <T> CardGrid(items: List<T>, key: (T) -> Any, content: @Composable (T) -> Unit) {
    LazyVerticalGrid(
        columns = GridCells.Adaptive(150.dp),
        contentPadding = PaddingValues(horizontal = 18.dp, vertical = 8.dp),
        modifier = Modifier.fillMaxSize(),
    ) {
        items(items, key = key) { content(it) }
    }
}

@Composable
internal fun SongList(
    songs: List<AudioItem>,
    nav: AppNav,
    currentId: String?,
    modifier: Modifier = Modifier,
    trackNumbers: Boolean = false,
    audiobook: AudiobookListeningState? = null,
    header: LazyListScope.() -> Unit = {},
) {
    val uniqueIds = remember(songs) { songs.mapTo(HashSet(songs.size)) { it.id }.size == songs.size }
    LazyColumn(modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 12.dp)) {
        header()
        itemsIndexed(songs,
            key = if (uniqueIds) { _, s -> s.id } else { i, s -> "$i-${s.id}" },
            contentType = { _, _ -> "song" }) { index, song ->
            SongRow(
                song, nav.actions, isCurrent = song.id == currentId, onClick = {
                    if (audiobook == null) nav.player.play(songs, index)
                    else nav.player.playAudiobookChapter(songs, index, audiobook.resumePosition(index))
                },
                trackNumber = if (trackNumbers) (song.indexNumber ?: (index + 1)) else null,
                showArtwork = !trackNumbers,
                subtitle = audiobook?.label(index) ?: song.subtitle,
            )
        }
    }
}

/**
 * A detail page: on a landscape tablet the artwork and buttons sit in a column on the left and the
 * tracks scroll on the right; on a narrow screen it's one list with the header on top.
 */
@Composable
private fun DetailScaffold(
    title: String,
    subtitle: String,
    meta: String,
    imageUrl: String?,
    songs: List<AudioItem>,
    nav: AppNav,
    loading: Boolean = false,
    circle: Boolean = false,
    placeholderIcon: ImageVector = androidx.compose.material.icons.Icons.Rounded.Favorite,
    trackNumbers: Boolean = false,
    audiobook: AudiobookListeningState? = null,
    headerAction: (@Composable () -> Unit)? = null,
) {
    val playerState by nav.player.state.collectAsStateWithLifecycle()
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val twoPane = maxWidth >= 720.dp
        val headerContent: @Composable (Modifier) -> Unit = { m ->
            Column(m, horizontalAlignment = if (twoPane) Alignment.Start else Alignment.CenterHorizontally) {
                Artwork(imageUrl, Modifier.size(if (twoPane) 240.dp else 200.dp),
                    shape = if (circle) CircleShape else RoundedCornerShape(12.dp), placeholderIcon = placeholderIcon, sizePx = 600)
                Spacer(Modifier.height(14.dp))
                Text(title, style = MaterialTheme.typography.titleLarge, maxLines = 2, overflow = TextOverflow.Ellipsis)
                if (subtitle.isNotEmpty()) Text(subtitle, color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.titleMedium, maxLines = 1)
                if (meta.isNotEmpty()) Text(meta, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
                Spacer(Modifier.height(14.dp))
                if (audiobook == null) {
                    if (songs.isNotEmpty()) PlayShuffleButtons(onPlay = { nav.player.play(songs, 0) }, onShuffle = { nav.player.play(songs, shuffle = true) })
                } else {
                    Button(onClick = {
                        val index = audiobook.resumeIndex
                        nav.player.playAudiobookChapter(
                            songs, index, audiobook.resumePosition(index), restart = audiobook.finished,
                        )
                    }) { Text(audiobook.actionLabel) }
                }
                headerAction?.invoke()
            }
        }
        Column(Modifier.fillMaxSize()) {
            IconButton(onClick = nav.back, modifier = Modifier.padding(start = 8.dp, top = 4.dp)) {
                Icon(Icons.AutoMirrored.Rounded.ArrowBack, "返回")
            }
            if (twoPane) {
                Row(Modifier.fillMaxSize()) {
                    Box(Modifier.width(300.dp).fillMaxHeight().verticalScroll(rememberScrollState()).padding(start = 24.dp, end = 12.dp)) {
                        headerContent(Modifier)
                    }
                    Box(Modifier.weight(1f)) {
                        if (loading) Box(Modifier.fillMaxSize(), Alignment.Center) { CircularProgressIndicator() }
                        else if (songs.isEmpty()) EmptyState("没有歌曲")
                        else SongList(songs, nav, playerState.current?.id, trackNumbers = trackNumbers, audiobook = audiobook)
                    }
                }
            } else {
                SongList(songs, nav, playerState.current?.id, trackNumbers = trackNumbers, audiobook = audiobook, header = {
                    item { headerContent(Modifier.fillMaxWidth().padding(16.dp)) }
                    if (loading) item { Box(Modifier.fillMaxWidth().padding(24.dp), Alignment.Center) { CircularProgressIndicator() } }
                })
            }
        }
    }
}

@Composable
fun AlbumScreen(albumId: String, nav: AppNav) {
    val library by nav.repo.library.collectAsStateWithLifecycle()
    val album = remember(library, albumId) {
        library.albums.firstOrNull { it.id == albumId }
            ?: library.snapshot.recentlyAdded.filter { it.albumGroupId == albumId }.takeIf { it.isNotEmpty() }
                ?.let { songs -> com.privsong.app.data.MusicAlbum(albumId, songs.first().albumTitle, songs.first().artistLine, songs) }
    }
    if (album == null) { EmptyState("找不到这张专辑"); return }
    val total = album.songs.sumOf { it.durationMs }
    DetailScaffold(
        title = album.title, subtitle = album.artist,
        meta = listOf(album.yearText, "${album.songs.size} 首", total.clockText()).filter { it.isNotEmpty() }.joinToString(" · "),
        imageUrl = nav.repo.imageUrl(album.representativeSong, 600), songs = album.songs, nav = nav, trackNumbers = true,
    )
}

@Composable
fun ArtistScreen(name: String, nav: AppNav) {
    val library by nav.repo.library.collectAsStateWithLifecycle()
    val artist = remember(library, name) { library.artists.firstOrNull { it.name == name } }
    if (artist == null) { EmptyState("找不到这位艺人"); return }
    DetailScaffold(
        title = artist.name, subtitle = "", meta = "${artist.songs.size} 首歌曲",
        imageUrl = nav.repo.imageUrl(artist.representativeSong, 600), songs = artist.songs, nav = nav,
        circle = true, placeholderIcon = Icons.Rounded.Person,
    )
}

@Composable
fun AudiobookScreen(id: String, nav: AppNav) {
    val library by nav.repo.library.collectAsStateWithLifecycle()
    val book = remember(library, id) { library.audiobooks.firstOrNull { it.id == id } }
    if (book == null) { EmptyState("找不到这本有声书"); return }
    val local by nav.repo.audiobookProgress.progress.collectAsStateWithLifecycle()
    val session by nav.repo.session.collectAsStateWithLifecycle()
    val player by nav.player.state.collectAsStateWithLifecycle()
    var refreshed by remember(id, session) { mutableStateOf(emptyMap<String, AudioItem>()) }
    LaunchedEffect(book, session) {
        try {
            refreshed = nav.repo.refreshAudiobookEpisodes(book)
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            // The library snapshot and local checkpoints also work offline.
        }
    }
    val currentId = player.current?.id?.takeIf { player.isPlaying || player.isBuffering }
    val listening = remember(book, local, refreshed, currentId) { AudiobookListeningState(book, local, refreshed, currentId) }
    val count = book.episodes.size
    val meta = when {
        listening.finished -> "已听完 · $count 集"
        listening.listenedIndex != null -> "听到第 ${listening.listenedIndex + 1}/$count 集"
        else -> "$count 集"
    }
    DetailScaffold(
        title = book.title, subtitle = book.author, meta = meta,
        imageUrl = nav.repo.imageUrl(book.representativeEpisode, 600), songs = book.episodes, nav = nav,
        placeholderIcon = Icons.AutoMirrored.Rounded.MenuBook, trackNumbers = true, audiobook = listening,
    )
}

@Composable
fun PlaylistScreen(playlist: MusicPlaylist, nav: AppNav) {
    val library by nav.repo.library.collectAsStateWithLifecycle()
    val latest = library.snapshot.playlists.firstOrNull { it.id == playlist.id } ?: playlist
    var songs by remember(playlist.id) { mutableStateOf<List<AudioItem>>(emptyList()) }
    var loading by remember(playlist.id) { mutableStateOf(true) }
    var error by remember(playlist.id) { mutableStateOf<String?>(null) }
    LaunchedEffect(latest.id, latest.songCount) {
        try { songs = nav.repo.playlistSongs(latest.id) } catch (e: CancellationException) { throw e }
        catch (e: Exception) { error = e.message } finally { loading = false }
    }
    DetailScaffold(
        title = latest.name, subtitle = "",
        meta = error?.let { "载入失败：$it" } ?: "${if (loading) (latest.songCount ?: 0) else songs.size} 首 · ${songs.sumOf { it.durationMs }.clockText()}",
        imageUrl = nav.repo.playlistImageUrl(latest, 600) ?: nav.repo.imageUrl(songs.firstOrNull(), 600),
        songs = songs, nav = nav, loading = loading, placeholderIcon = Icons.AutoMirrored.Rounded.QueueMusic,
        headerAction = {
            androidx.compose.material3.OutlinedButton(onClick = { nav.push(Route.EditPlaylist(latest)) }, modifier = Modifier.padding(top = 8.dp)) {
                Text("编辑曲目")
            }
        },
    )
}

@Composable
fun RecentlyPlayedScreen(nav: AppNav) {
    val library by nav.repo.library.collectAsStateWithLifecycle()
    val ids by nav.repo.activity.playedIds.collectAsStateWithLifecycle()
    val songs = remember(library.songs, ids) { library.songs.recentlyPlayed(ids) }
    SongListScreen("最近播放", songs, nav)
}

@Composable
fun FavoritesScreen(nav: AppNav) {
    var songs by remember { mutableStateOf<List<AudioItem>>(emptyList()) }
    var loading by remember { mutableStateOf(true) }
    LaunchedEffect(Unit) {
        try { songs = nav.repo.favoriteSongs() } catch (_: Exception) {
            songs = nav.repo.library.value.songs.filter { it.isFavorite }
        } finally { loading = false }
    }
    DetailScaffold(
        title = "我喜欢的", subtitle = "", meta = if (loading) "" else "${songs.size} 首",
        imageUrl = null, songs = songs, nav = nav, loading = loading,
    )
}

@Composable
fun SongListScreen(title: String, songs: List<AudioItem>, nav: AppNav) {
    val playerState by nav.player.state.collectAsStateWithLifecycle()
    Column(Modifier.fillMaxSize()) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(start = 8.dp, top = 4.dp, end = 16.dp)) {
            IconButton(onClick = nav.back) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, "返回") }
            Text(title, style = MaterialTheme.typography.titleLarge, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
            PlayShuffleButtons(onPlay = { nav.player.play(songs, 0) }, onShuffle = { nav.player.play(songs, shuffle = true) },
                compact = LocalConfiguration.current.screenWidthDp < PHONE_WIDTH_DP)
        }
        SongList(songs, nav, playerState.current?.id)
    }
}

@Suppress("unused")
private fun LazyListScope.spacer() = item { Spacer(Modifier.height(8.dp)) }

@Suppress("unused")
private val keepArrangement = Arrangement.Top

