package com.privsong.app.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Cloud
import androidx.compose.material.icons.rounded.Home
import androidx.compose.material.icons.rounded.LibraryMusic
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationRail
import androidx.compose.material3.NavigationRailItem
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.saveable.SaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.privsong.app.data.AudioItem
import com.privsong.app.data.LibraryRepository
import com.privsong.app.data.MusicPlaylist
import com.privsong.app.lyrics.LyricsRepository
import com.privsong.app.netease.NeteaseStore
import com.privsong.app.playback.PlayerConnection
import android.widget.Toast
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity

enum class AppTab(val title: String, val icon: ImageVector) {
    HOME("首页", Icons.Rounded.Home),
    LIBRARY("资料库", Icons.Rounded.LibraryMusic),
    NETEASE("云音乐", Icons.Rounded.Cloud),
    SEARCH("搜索", Icons.Rounded.Search),
    SETTINGS("设置", Icons.Rounded.Settings),
}

/** Screens pushed on top of a tab. */
sealed interface Route {
    data class Album(val id: String) : Route
    data class Artist(val name: String) : Route
    data class Playlist(val playlist: MusicPlaylist) : Route
    data object Playlists : Route
    data class EditPlaylist(val playlist: MusicPlaylist) : Route
    data class AddToPlaylist(val song: AudioItem) : Route
    data object RecentlyPlayed : Route
    data class Audiobook(val id: String) : Route
    data class Songs(val title: String, val songs: List<AudioItem>) : Route
    data object Favorites : Route
    /** Null for the list of music libraries. */
    data class Folder(val folder: AudioItem?) : Route
}

/** Everything a screen needs to reach the rest of the app. */
class AppNav(
    val repo: LibraryRepository,
    val player: PlayerConnection,
    val netease: NeteaseStore,
    val lyrics: LyricsRepository,
    val push: (Route) -> Unit,
    val back: () -> Unit,
    val actions: SongActions,
)

@Composable
fun AppRoot(repo: LibraryRepository, player: PlayerConnection, netease: NeteaseStore, lyrics: LyricsRepository) {
    val session by repo.session.collectAsStateWithLifecycle()
    val expired by repo.sessionExpired.collectAsStateWithLifecycle()

    if (session == null) {
        SignInScreen(repo)
        return
    }

    var tab by rememberSaveable { mutableStateOf(AppTab.HOME) }
    val stacks = remember { AppTab.entries.associateWith { mutableStateListOf<Route>() } }
    var showPlayer by remember { mutableStateOf(false) }
    // Each tab's first screen keeps its scroll position and selection while another screen shows.
    val tabStates = rememberSaveableStateHolder()
    val stack = stacks.getValue(tab)

    val context = LocalContext.current
    val likedIds by netease.likedIds.collectAsStateWithLifecycle()
    val likeChanges by netease.likeChanges.collectAsStateWithLifecycle()
    val songsRevision by repo.songsRevision.collectAsStateWithLifecycle()
    val favorites = remember(repo, songsRevision) { LibraryFavorites(repo, songsRevision) }
    val actions = remember(repo, player, stack) {
        SongActions(
            play = { songs, index -> player.play(songs, index) },
            playNext = player::playNext,
            addToQueue = player::addToQueue,
            setFavorite = { song, fav ->
                if (song.netease != null) {
                    // A NetEase song's heart is its like on NetEase.
                    netease.toggleLike(song)?.let { Toast.makeText(context, it, Toast.LENGTH_SHORT).show() }
                } else repo.setFavorite(song, fav)
            },
            imageUrl = { repo.imageUrl(it, 160) },
            addToPlaylist = { stack.add(Route.AddToPlaylist(it)) },
        )
    }
    // Kept across recompositions, so the screens under it aren't recomposed whenever AppRoot is.
    val nav = remember(stack, actions) {
        AppNav(repo, player, netease, lyrics, push = { stack.add(it) }, back = { if (stack.isNotEmpty()) stack.removeAt(stack.lastIndex) }, actions = actions)
    }

    BackHandler(enabled = showPlayer) { showPlayer = false }
    BackHandler(enabled = !showPlayer && stack.isNotEmpty()) { nav.back() }
    // Android convention: back on another tab's root goes home before it leaves the app.
    BackHandler(enabled = !showPlayer && stack.isEmpty() && tab != AppTab.HOME) { tab = AppTab.HOME }

    CompositionLocalProvider(
        LocalNeteaseLikes provides NeteaseLikes(likedIds, likeChanges),
        LocalLibraryFavorites provides favorites,
    ) {
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val wide = maxWidth >= PHONE_WIDTH_DP.dp
        // The CC reports resized app bounds instead of IME insets on its Android 8.1 ROM.
        val keyboardVisible = WindowInsets.ime.getBottom(LocalDensity.current) > 0 ||
            maxHeight + 140.dp < LocalConfiguration.current.screenHeightDp.dp
        val selectTab: (AppTab) -> Unit = { selected ->
            // Tapping the tab that's showing goes back to its first screen.
            if (selected == tab) stacks.getValue(selected).clear()
            tab = selected
        }
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            if (wide) {
                Row(Modifier.fillMaxSize()) {
                    NavigationRail(modifier = Modifier.width(88.dp), containerColor = MaterialTheme.colorScheme.surfaceContainer) {
                        Spacer(Modifier.height(12.dp))
                        AppTab.entries.forEach { t ->
                            NavigationRailItem(
                                modifier = Modifier.heightIn(min = if (keyboardVisible) 54.dp else 64.dp),
                                selected = t == tab,
                                onClick = { selectTab(t) },
                                icon = { Icon(t.icon, null, Modifier.size(28.dp)) },
                                label = { Text(t.title) },
                            )
                        }
                    }
                    Column(Modifier.weight(1f).fillMaxHeight()) {
                        Box(Modifier.weight(1f)) { TabContent(tab, stack.lastOrNull(), nav, tabStates) }
                        if (!keyboardVisible) MiniPlayer(nav, onOpen = { showPlayer = true })
                    }
                }
            } else {
                Column(Modifier.fillMaxSize()) {
                    Box(Modifier.weight(1f)) { TabContent(tab, stack.lastOrNull(), nav, tabStates) }
                    if (!keyboardVisible) {
                        MiniPlayer(nav, onOpen = { showPlayer = true })
                        NavigationBar {
                            AppTab.entries.forEach { t ->
                                NavigationBarItem(selected = t == tab, onClick = { selectTab(t) },
                                    icon = { Icon(t.icon, null, Modifier.size(28.dp)) }, label = { Text(t.title) })
                            }
                        }
                    }
                }
            }
        }

        AnimatedVisibility(
            visible = showPlayer,
            enter = slideInVertically { it },
            exit = slideOutVertically { it },
        ) {
            NowPlayingScreen(nav, onClose = { showPlayer = false }, onOpenAlbum = { id ->
                showPlayer = false
                tab = AppTab.LIBRARY
                stacks.getValue(AppTab.LIBRARY).add(Route.Album(id))
            })
        }
    }
    }

    if (expired) {
        AlertDialog(
            onDismissRequest = repo::dismissSessionExpired,
            title = { Text("${session?.kind?.title.orEmpty()} 登录已过期") },
            text = { Text("服务器不再接受当前的登录，需要重新登录才能播放和同步。已缓存的资料库仍可浏览。") },
            confirmButton = { TextButton(onClick = { player.stopAndClear(); repo.signOut() }) { Text("重新登录") } },
            dismissButton = { TextButton(onClick = repo::dismissSessionExpired) { Text("稍后") } },
        )
    }
}

@Composable
private fun TabContent(tab: AppTab, route: Route?, nav: AppNav, tabStates: SaveableStateHolder) {
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.TopStart) {
        when (route) {
            is Route.Album -> AlbumScreen(route.id, nav)
            is Route.Artist -> ArtistScreen(route.name, nav)
            is Route.Playlist -> PlaylistScreen(route.playlist, nav)
            Route.Playlists -> PlaylistManagerPage(nav)
            is Route.EditPlaylist -> PlaylistEditor(route.playlist, nav)
            is Route.AddToPlaylist -> AddSongToPlaylist(route.song, nav)
            Route.RecentlyPlayed -> RecentlyPlayedScreen(nav)
            is Route.Audiobook -> AudiobookScreen(route.id, nav)
            is Route.Songs -> SongListScreen(route.title, route.songs, nav)
            Route.Favorites -> FavoritesScreen(nav)
            is Route.Folder -> FolderScreen(route.folder, nav)
            null -> tabStates.SaveableStateProvider(tab.name) {
                when (tab) {
                    AppTab.HOME -> HomeScreen(nav)
                    AppTab.LIBRARY -> LibraryScreen(nav)
                    AppTab.NETEASE -> NeteaseScreen(nav)
                    AppTab.SEARCH -> SearchScreen(nav)
                    AppTab.SETTINGS -> SettingsScreen(nav)
                }
            }
        }
    }
}
