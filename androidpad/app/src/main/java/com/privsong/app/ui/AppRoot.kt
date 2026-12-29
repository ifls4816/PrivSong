package com.privsong.app.ui

import androidx.activity.compose.BackHandler
import android.app.Activity
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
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
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Cloud
import androidx.compose.material.icons.rounded.Home
import androidx.compose.material.icons.rounded.LibraryMusic
import androidx.compose.material.icons.rounded.Search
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
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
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
import androidx.compose.ui.platform.LocalView
import androidx.core.view.WindowCompat
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map

enum class AppTab(val title: String, val icon: ImageVector) {
    HOME("首页", Icons.Rounded.Home),
    LIBRARY("资料库", Icons.Rounded.LibraryMusic),
    NETEASE("云音乐", Icons.Rounded.Cloud),
    SEARCH("搜索", Icons.Rounded.Search),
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
    data object Settings : Route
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
    val darkTheme by repo.darkTheme.collectAsStateWithLifecycle()
    val session by repo.session.collectAsStateWithLifecycle()
    val expired by repo.sessionExpired.collectAsStateWithLifecycle()

    val motion = LocalMotion.current
    if (session == null) {
        // Behind the system's bars as well, on the phones that draw there.
        if (motion) Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            Box(Modifier.safeDrawingPadding().fadesIn()) { SignInScreen(repo) }
        } else SignInScreen(repo)
        return
    }

    var tab by rememberSaveable { mutableStateOf(AppTab.HOME) }
    val stacks = remember { AppTab.entries.associateWith { mutableStateListOf<Route>() } }
    var showPlayer by remember { mutableStateOf(false) }
    val motionScope = rememberCoroutineScope()
    val sheet = remember { PlayerSheet(motionScope) }
    // A phone held upright has the page that grows out of the bar; lying down it has the tablets' page.
    val isUpright = LocalConfiguration.current.let { it.screenWidthDp < PHONE_WIDTH_DP && it.screenHeightDp > it.screenWidthDp }
    val usesSheet = motion && isUpright
    LaunchedEffect(usesSheet) {
        if (usesSheet && showPlayer) { sheet.set(open = true); showPlayer = false }
        if (!usesSheet && sheet.isShown) { sheet.set(open = false); showPlayer = true }
    }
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
    // Worked out apart from this function, which the page's every step would otherwise run again.
    val sheetCovers by remember(sheet) { derivedStateOf { sheet.progress > 0.5f } }
    if (motion) SystemBarIcons(dark = !darkTheme && !sheetCovers && !showPlayer)

    val isPlaying = remember(player) { player.state.map { it.isPlaying }.distinctUntilChanged() }.collectAsStateWithLifecycle(false)
    val hasSong by remember(player) { player.state.map { it.current != null }.distinctUntilChanged() }.collectAsStateWithLifecycle(false)
    CompositionLocalProvider(
        LocalNeteaseLikes provides NeteaseLikes(likedIds, likeChanges),
        LocalLibraryFavorites provides favorites,
        LocalIsPlaying provides isPlaying,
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
                Row(Modifier.fillMaxSize().then(if (motion) Modifier.safeDrawingPadding() else Modifier)) {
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
                Column(Modifier.fillMaxSize().then(if (motion) Modifier.statusBarsPadding().imePadding() else Modifier)) {
                    Box(Modifier.weight(1f)) {
                        if (motion) MovingTabContent(tab, stack, nav, tabStates) else TabContent(tab, stack.lastOrNull(), nav, tabStates)
                    }
                    if (!keyboardVisible) {
                        if (usesSheet) AnimatedVisibility(
                            hasSong, enter = expandVertically(swiftSpring(0.4f)) + fadeIn(), exit = shrinkVertically(swiftSpring(0.35f)) + fadeOut(),
                        ) { PhoneMiniPlayer(sheet, nav) }
                        else MiniPlayer(nav, onOpen = { showPlayer = true })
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

        if (usesSheet && sheet.isShown) PhonePlayerSheet(sheet, nav) { id ->
            sheet.close()
            tab = AppTab.LIBRARY
            stacks.getValue(AppTab.LIBRARY).add(Route.Album(id))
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

/** The clock and the icons beside it, in the shade that reads on what's behind them. */
@Composable
private fun SystemBarIcons(dark: Boolean) {
    val view = LocalView.current
    LaunchedEffect(view, dark) {
        val window = (view.context as? Activity)?.window ?: return@LaunchedEffect
        WindowCompat.getInsetsController(window, view).apply { isAppearanceLightStatusBars = dark; isAppearanceLightNavigationBars = dark }
    }
}

/** What a tab shows, and how deep in it that is. */
private class Place(val tab: AppTab, val depth: Int, val route: Route?) {
    val key = Triple(tab, depth, System.identityHashCode(route))
    override fun equals(other: Any?) = other is Place && other.key == key
    override fun hashCode() = key.hashCode()
}

/** A page opened comes in over the one it was opened from, which makes way a little, and leaves the way it came. */
@Composable
private fun MovingTabContent(tab: AppTab, stack: List<Route>, nav: AppNav, tabStates: SaveableStateHolder) {
    AnimatedContent(
        Place(tab, stack.size, stack.lastOrNull()), Modifier.fillMaxSize(), contentKey = { it.key }, label = "page",
        transitionSpec = {
            when {
                initialState.tab != targetState.tab -> fadeIn(tween(200, delayMillis = 60)) togetherWith fadeOut(tween(90))
                targetState.depth >= initialState.depth ->
                    slideInHorizontally(swiftSpring(0.4f)) { it } togetherWith slideOutHorizontally(swiftSpring(0.4f)) { -it / 4 } + fadeOut(tween(260))
                else -> (slideInHorizontally(swiftSpring(0.4f)) { -it / 4 } + fadeIn(tween(200)) togetherWith slideOutHorizontally(swiftSpring(0.4f)) { it })
                    .apply { targetContentZIndex = -1f }
            }
        },
    ) { place ->
        // Opaque, since one page moves over another.
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) { TabContent(place.tab, place.route, nav, tabStates) }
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
            Route.Settings -> SettingsScreen(nav)
            null -> tabStates.SaveableStateProvider(tab.name) {
                when (tab) {
                    AppTab.HOME -> HomeScreen(nav)
                    AppTab.LIBRARY -> LibraryScreen(nav)
                    AppTab.NETEASE -> NeteaseScreen(nav)
                    AppTab.SEARCH -> SearchScreen(nav)
                }
            }
        }
    }
}
