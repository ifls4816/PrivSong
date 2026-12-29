package com.privsong.app.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.QueueMusic
import androidx.compose.material.icons.automirrored.rounded.MenuBook
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.privsong.app.data.AudioItem
import com.privsong.app.data.orderedPlaylists
import com.privsong.app.data.recentlyPlayed
import com.privsong.app.data.musicAlbums
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

@Composable
fun HomeScreen(nav: AppNav) {
    val library by nav.repo.library.collectAsStateWithLifecycle()
    val s = library.snapshot
    val recentIds by nav.repo.activity.playedIds.collectAsStateWithLifecycle()
    val playlistOrder by nav.repo.activity.playlistOrder.collectAsStateWithLifecycle()
    val recentlyPlayed by produceState(emptyList<AudioItem>(), nav.repo, s.songs, recentIds) {
        value = withContext(Dispatchers.Default) { s.songs.recentlyPlayed(recentIds) }
    }
    val playlists = remember(s.playlists, playlistOrder) { orderedPlaylists(s.playlists, playlistOrder) }
    val wasLoading = remember { library.isEmpty }
    val recentAlbums = remember(s.recentlyAdded) { s.recentlyAdded.musicAlbums().take(20) }

    LaunchedEffect(nav.repo) {
        while (true) {
            nav.repo.refreshDailyRecommendations()
            delay(60_000)
        }
    }

    // Keeping the few rows composed avoids subcomposition while scrolling on the Tmall Genie CC.
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(bottom = 24.dp)) {
        run {
            Row(Modifier.fillMaxWidth().padding(start = 24.dp, end = 12.dp, top = 16.dp, bottom = 4.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Text("首页", style = MaterialTheme.typography.headlineMedium, modifier = Modifier.weight(1f))
                if (library.isRefreshing && !library.isEmpty) {
                    Text("刷新中", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                IconButton(onClick = nav.repo::refresh) { Icon(Icons.Rounded.Refresh, "刷新") }
                IconButton(onClick = { nav.push(Route.Settings) }) { Icon(Icons.Rounded.Settings, "设置") }
            }
        }
        library.error?.let { err ->
            Text("刷新失败：$err", color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(horizontal = 24.dp))
        }
        if (library.isEmpty) {
            if (library.isRefreshing) {
                HomeSkeleton()
            } else {
                Box(Modifier.fillMaxWidth().height(320.dp)) {
                    EmptyState("资料库里还没有歌曲")
                }
            }
            return@Column
        }

        Column(Modifier.fadesIn(wasLoading)) {
            if (recentlyPlayed.isNotEmpty()) {
                run {
                    SectionHeader("最近播放", action = "查看全部") { nav.push(Route.RecentlyPlayed) }
                    LazyRow(contentPadding = PaddingValues(horizontal = 24.dp, vertical = 4.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        itemsIndexed(recentlyPlayed.take(12), key = { _, song -> song.id }) { index, song ->
                            Surface(onClick = { nav.player.play(recentlyPlayed, index) }, modifier = Modifier.width(224.dp),
                                color = MaterialTheme.colorScheme.surfaceContainerHigh, shape = RoundedCornerShape(10.dp)) {
                                Row(Modifier.padding(8.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                                    Artwork(nav.repo.imageUrl(song, 120), Modifier.size(44.dp), shape = RoundedCornerShape(6.dp), sizePx = 120)
                                    Column(Modifier.weight(1f)) {
                                        Text(song.name, style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                        Text(song.artistLine, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                                            maxLines = 1, overflow = TextOverflow.Ellipsis)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            if (s.randomSongs.isNotEmpty()) {
                SectionHeader("每日推荐", action = "全部播放") { nav.player.play(s.randomSongs, 0) }
                SongShelf(s.randomSongs, nav)
            }
            if (recentAlbums.isNotEmpty()) {
                run {
                    SectionHeader("最近添加", action = "查看全部") { nav.push(Route.Songs("最近添加", s.recentlyAdded)) }
                    LazyRow(contentPadding = PaddingValues(horizontal = 18.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        items(recentAlbums, key = { it.id }, contentType = { "card" }) { album ->
                            MediaCard(album.title, album.artist, nav.repo.imageUrl(album.representativeSong, CARD_IMAGE_PX)) {
                                nav.push(Route.Album(album.id))
                            }
                        }
                    }
                }
            }
            if (playlists.isNotEmpty()) {
                run {
                    SectionHeader("我的歌单", action = "管理") { nav.push(Route.Playlists) }
                    LazyRow(contentPadding = PaddingValues(horizontal = 18.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        items(playlists, key = { it.id }, contentType = { "card" }) { p ->
                            MediaCard(p.name, p.songCount?.let { "$it 首" }, nav.repo.playlistImageUrl(p, CARD_IMAGE_PX),
                                placeholderIcon = Icons.AutoMirrored.Rounded.QueueMusic) { nav.push(Route.Playlist(p)) }
                        }
                    }
                }
            }
            if (library.audiobooks.isNotEmpty()) {
                run {
                    SectionHeader("有声书")
                    LazyRow(contentPadding = PaddingValues(horizontal = 18.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        items(library.audiobooks.take(30), key = { it.id }, contentType = { "card" }) { book ->
                            MediaCard(book.title, book.author, nav.repo.imageUrl(book.representativeEpisode, CARD_IMAGE_PX),
                                placeholderIcon = Icons.AutoMirrored.Rounded.MenuBook) { nav.push(Route.Audiobook(book.id)) }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun HomeSkeleton() {
    val block = MaterialTheme.colorScheme.surfaceContainerHigh
    val detail = MaterialTheme.colorScheme.surfaceContainer
    val shape = RoundedCornerShape(6.dp)
    BoxWithConstraints(
        Modifier.fillMaxWidth().shimmer().padding(horizontal = 24.dp).semantics { contentDescription = "正在加载首页" },
    ) {
        val columns = (maxWidth.value / 146).toInt().coerceIn(2, 7)
        Column(verticalArrangement = Arrangement.spacedBy(20.dp)) {
            repeat(2) {
                Column {
                    Box(Modifier.padding(vertical = 9.dp).size(width = 96.dp, height = 20.dp).background(block, shape))
                    Spacer(Modifier.height(8.dp))
                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        repeat(columns) {
                            Column(Modifier.weight(1f)) {
                                Box(Modifier.fillMaxWidth().aspectRatio(1f).background(block, RoundedCornerShape(8.dp)))
                                Box(Modifier.padding(top = 8.dp).fillMaxWidth(0.72f).height(12.dp).background(block, shape))
                                Box(Modifier.padding(top = 5.dp).fillMaxWidth(0.45f).height(10.dp).background(detail, shape))
                            }
                        }
                    }
                }
            }
        }
    }
}

/** Songs as cards in a row; a tap plays the shelf from that song. */
@Composable
private fun SongShelf(songs: List<AudioItem>, nav: AppNav) {
    LazyRow(contentPadding = PaddingValues(horizontal = 18.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        itemsIndexed(songs.take(30), key = { _, s -> s.id }, contentType = { _, _ -> "card" }) { index, song ->
            MediaCard(song.name, song.artistLine, nav.repo.imageUrl(song, CARD_IMAGE_PX)) { nav.player.play(songs, index) }
        }
    }
}
