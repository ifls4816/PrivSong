package com.privsong.app.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.scrollBy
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
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.DragHandle
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.automirrored.rounded.QueueMusic
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.Lyrics
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Repeat
import androidx.compose.material.icons.rounded.RepeatOne
import androidx.compose.material.icons.rounded.Shuffle
import androidx.compose.material.icons.rounded.SkipNext
import androidx.compose.material.icons.rounded.SkipPrevious
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.IconToggleButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.foundation.interaction.collectIsDraggedAsState
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.ui.text.style.TextAlign
import com.privsong.app.lyrics.LrcParser
import com.privsong.app.lyrics.LyricLine
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.media3.common.Player
import com.privsong.app.data.AudioItem
import com.privsong.app.data.clockText
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import kotlin.math.abs

@Composable
fun MiniPlayer(nav: AppNav, onOpen: () -> Unit) {
    val state by nav.player.state.collectAsStateWithLifecycle()
    val position by nav.player.positionMs.collectAsStateWithLifecycle()
    val song = state.current ?: return
    // The time and 上一首 leave a phone's row no room for the title.
    val phone = LocalConfiguration.current.screenWidthDp < PHONE_WIDTH_DP
    Column(Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.surfaceContainerHigh)) {
        LinearProgressIndicator(
            progress = { if (state.durationMs > 0) (position.toFloat() / state.durationMs).coerceIn(0f, 1f) else 0f },
            modifier = Modifier.fillMaxWidth().height(2.dp),
            drawStopIndicator = {},
            gapSize = 0.dp,
        )
        Row(
            Modifier.fillMaxWidth().height(64.dp).clickable(onClick = onOpen)
                .pointerInput(Unit) { detectVerticalDragGestures { _, drag -> if (drag < -12) onOpen() } }
                .padding(horizontal = 16.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Artwork(nav.repo.imageUrl(song, 160), Modifier.size(46.dp), shape = RoundedCornerShape(6.dp), sizePx = 160)
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text(song.name, style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(song.artistLine, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            if (!phone) {
                Text("${position.clockText()} / ${state.durationMs.clockText()}", style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(horizontal = 12.dp))
                IconButton(onClick = nav.player::previous) { Icon(Icons.Rounded.SkipPrevious, "上一首") }
            }
            PlayPauseButton(state.isPlaying, state.isBuffering, size = 44, onClick = nav.player::togglePlay)
            IconButton(onClick = nav.player::next) { Icon(Icons.Rounded.SkipNext, "下一首") }
        }
    }
}

@Composable
private fun PlayPauseButton(isPlaying: Boolean, isBuffering: Boolean, size: Int, onClick: () -> Unit) {
    Box(contentAlignment = Alignment.Center) {
        FilledIconButton(
            onClick = onClick, modifier = Modifier.size(size.dp),
            colors = IconButtonDefaults.filledIconButtonColors(containerColor = MaterialTheme.colorScheme.primary),
        ) {
            Icon(if (isPlaying) Icons.Rounded.Pause else Icons.Rounded.PlayArrow, if (isPlaying) "暂停" else "播放",
                modifier = Modifier.size((size * 0.55f).dp))
        }
        if (isBuffering) CircularProgressIndicator(Modifier.size((size + 6).dp), strokeWidth = 2.dp)
    }
}

/** What a phone shows above the controls. */
private enum class PhonePanel { COVER, LYRICS, QUEUE }

@Composable
fun NowPlayingScreen(nav: AppNav, onClose: () -> Unit, onOpenAlbum: (String) -> Unit) {
    val state by nav.player.state.collectAsStateWithLifecycle()
    val song = state.current
    LaunchedEffect(song == null) { if (song == null) onClose() }
    if (song == null) return

    var showLyrics by rememberSaveable { mutableStateOf(true) }
    var phonePanel by rememberSaveable { mutableStateOf(PhonePanel.COVER) }
    var confirmClear by remember { mutableStateOf(false) }
    val hasUpcoming = state.currentIndex in 0 until state.queue.lastIndex
    val canClear = !showLyrics && hasUpcoming
    val close by rememberUpdatedState(onClose)
    val dismissSwipe = Modifier.pointerInput(Unit) {
        val distance = 72.dp.toPx()
        var dragY = 0f
        detectVerticalDragGestures(
            onDragStart = { dragY = 0f },
            onDragEnd = { if (dragY >= distance) close() },
        ) { _, amount -> dragY += amount }
    }
    val bg = Brush.verticalGradient(listOf(Color(0xFF2A1418), Color(0xFF111114)))
    BoxWithConstraints(
        Modifier.fillMaxSize().background(bg).then(if (LocalMotion.current) Modifier.safeDrawingPadding() else Modifier)
    ) {
        val landscape = maxWidth > maxHeight * 1.2f
        val phone = !landscape && maxWidth < PHONE_WIDTH_DP.dp
        val cover = (maxHeight - 286.dp).coerceIn(90.dp, 380.dp)
        val portraitCover = minOf(maxWidth * 0.72f, maxHeight * 0.31f)
        Column(Modifier.fillMaxSize()) {
            Box(Modifier.fillMaxWidth().height(48.dp).padding(horizontal = 8.dp)) {
                IconButton(onClick = onClose, modifier = Modifier.align(Alignment.CenterStart)) {
                    Icon(Icons.Rounded.KeyboardArrowDown, "收起", tint = Color.White)
                }
                if (!phone) SleepButton(nav.player.sleepTimer, Color.White, Modifier.align(Alignment.CenterEnd))
            }
            if (phone) {
                PhonePlayer(nav, song, phonePanel, { phonePanel = it }, hasUpcoming, { confirmClear = true }, onOpenAlbum, dismissSwipe)
            } else if (landscape) {
                Row(Modifier.fillMaxSize().padding(start = 32.dp, top = 8.dp, end = 16.dp, bottom = 16.dp),
                    horizontalArrangement = Arrangement.spacedBy(32.dp)) {
                    Column(Modifier.weight(1f).fillMaxHeight().then(dismissSwipe),
                        horizontalAlignment = Alignment.CenterHorizontally) {
                        Spacer(Modifier.height(8.dp))
                        Artwork(nav.repo.imageUrl(song, 800), Modifier.size(cover), shape = RoundedCornerShape(14.dp), sizePx = 800)
                        Spacer(Modifier.height(14.dp))
                        PlayerControls(nav, onOpenAlbum, Modifier.widthIn(max = 520.dp))
                    }
                    BoxWithConstraints(Modifier.weight(1f).fillMaxHeight()) {
                        val inlineClear = maxWidth >= 360.dp
                        Column(Modifier.fillMaxSize()) {
                            Box(Modifier.fillMaxWidth().height(48.dp)) {
                                Box(Modifier.align(Alignment.Center)) {
                                    PlayerPanelTabs(showLyrics, state.queue.size) { showLyrics = it }
                                }
                                if (inlineClear && canClear) TextButton(
                                    onClick = { confirmClear = true }, modifier = Modifier.align(Alignment.CenterEnd),
                                ) { Text("清空待播", color = Color.White) }
                            }
                            if (!inlineClear && canClear) TextButton(
                                onClick = { confirmClear = true }, modifier = Modifier.align(Alignment.End),
                            ) { Text("清空待播", color = Color.White) }
                            val panel = Modifier.weight(1f).fillMaxWidth()
                            if (showLyrics) LyricsPanel(nav, panel) else QueuePanel(nav, panel)
                        }
                    }
                }
            } else {
                Column(Modifier.fillMaxSize().padding(horizontal = 16.dp, vertical = 8.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    Artwork(nav.repo.imageUrl(song, 800), Modifier.size(portraitCover).then(dismissSwipe),
                        shape = RoundedCornerShape(14.dp), sizePx = 800)
                    Spacer(Modifier.height(12.dp))
                    PlayerControls(nav, onOpenAlbum, Modifier.fillMaxWidth())
                    Spacer(Modifier.height(16.dp))
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        PlayerPanelTabs(showLyrics, state.queue.size) { showLyrics = it }
                        if (canClear) TextButton(onClick = { confirmClear = true }) { Text("清空待播", color = Color.White) }
                    }
                    val panel = Modifier.weight(1f).fillMaxWidth()
                    if (showLyrics) LyricsPanel(nav, panel) else QueuePanel(nav, panel)
                }
            }
        }
    }
    if (confirmClear) ClearUpcomingDialog(nav) { confirmClear = false }
}

@Composable
internal fun ClearUpcomingDialog(nav: AppNav, onClose: () -> Unit) = AlertDialog(
    onDismissRequest = onClose,
    title = { Text("清空待播？") },
    text = { Text("当前曲目会继续播放，后面的待播曲目将从队列移除。") },
    confirmButton = { TextButton(onClick = { nav.player.clearUpcoming(); onClose() }) { Text("清空") } },
    dismissButton = { TextButton(onClick = onClose) { Text("取消") } },
)

/** A phone held upright: the cover, the lyrics or the queue fills what the controls leave. */
@Composable
private fun PhonePlayer(
    nav: AppNav, song: AudioItem, panel: PhonePanel, show: (PhonePanel) -> Unit, canClear: Boolean, onClear: () -> Unit,
    onOpenAlbum: (String) -> Unit, dismissSwipe: Modifier,
) {
    Column(Modifier.fillMaxSize().padding(start = 24.dp, end = 24.dp, bottom = 12.dp)) {
        val area = Modifier.weight(1f).fillMaxWidth()
        when (panel) {
            PhonePanel.COVER -> BoxWithConstraints(area.then(dismissSwipe).padding(vertical = 16.dp), contentAlignment = Alignment.Center) {
                Artwork(nav.repo.imageUrl(song, 800), Modifier.size(minOf(maxWidth, maxHeight)), shape = RoundedCornerShape(14.dp), sizePx = 800)
            }
            PhonePanel.LYRICS -> LyricsPanel(nav, area)
            PhonePanel.QUEUE -> Column(area) {
                Row(Modifier.fillMaxWidth().height(48.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("播放队列", color = Color.White, style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f))
                    if (canClear) TextButton(onClick = onClear) { Text("清空待播", color = Color.White) }
                }
                QueuePanel(nav, Modifier.weight(1f).fillMaxWidth())
            }
        }
        Spacer(Modifier.height(12.dp))
        PlayerControls(nav, onOpenAlbum, Modifier.fillMaxWidth())
        Row(Modifier.fillMaxWidth().padding(top = 8.dp), horizontalArrangement = Arrangement.SpaceEvenly) {
            PanelButton(Icons.Rounded.Lyrics, "歌词", panel == PhonePanel.LYRICS) { on -> show(if (on) PhonePanel.LYRICS else PhonePanel.COVER) }
            SleepButton(nav.player.sleepTimer, Color.White.copy(alpha = 0.7f))
            PanelButton(Icons.AutoMirrored.Rounded.QueueMusic, "播放队列", panel == PhonePanel.QUEUE) { on ->
                show(if (on) PhonePanel.QUEUE else PhonePanel.COVER)
            }
        }
    }
}

/** Opens its panel, and a second tap brings the cover back. */
@Composable
private fun PanelButton(icon: ImageVector, label: String, selected: Boolean, onChange: (Boolean) -> Unit) {
    IconToggleButton(checked = selected, onCheckedChange = onChange) {
        Icon(icon, label, tint = if (selected) MaterialTheme.colorScheme.primary else Color.White.copy(alpha = 0.7f))
    }
}

@Composable
private fun PlayerControls(nav: AppNav, onOpenAlbum: (String) -> Unit, modifier: Modifier) {
    val state by nav.player.state.collectAsStateWithLifecycle()
    val position by nav.player.positionMs.collectAsStateWithLifecycle()
    val song = state.current ?: return
    val scope = rememberCoroutineScope()
    val trialIds by nav.netease.trialIds.collectAsStateWithLifecycle()
    val liked = song.isLiked()
    var dragging by remember { mutableStateOf<Float?>(null) }
    val duration = state.durationMs.coerceAtLeast(1)
    val white = Color.White
    val dim = Color.White.copy(alpha = 0.6f)

    Column(modifier) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(song.name, color = white, style = MaterialTheme.typography.titleLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(song.subtitle, color = dim, style = MaterialTheme.typography.bodyLarge, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.clickable(enabled = song.albumId != null || song.album != null) { onOpenAlbum(song.albumGroupId) })
            }
            IconButton(onClick = { scope.launch { runCatching { nav.actions.setFavorite(song, !liked) } } }) {
                Icon(if (liked) Icons.Rounded.Favorite else Icons.Rounded.FavoriteBorder, "喜欢",
                    tint = if (liked) MaterialTheme.colorScheme.primary else white)
            }
        }
        Slider(
            value = dragging ?: (position.toFloat() / duration).coerceIn(0f, 1f),
            onValueChange = { dragging = it },
            onValueChangeFinished = { dragging?.let { nav.player.seekTo((it * duration).toLong()) }; dragging = null },
            colors = SliderDefaults.colors(thumbColor = white, activeTrackColor = white, inactiveTrackColor = white.copy(alpha = 0.25f)),
            modifier = Modifier.height(32.dp),
        )
        Row {
            Text(((dragging?.let { (it * duration).toLong() }) ?: position).clockText(), color = dim, style = MaterialTheme.typography.bodySmall)
            Spacer(Modifier.weight(1f))
            Row(verticalAlignment = Alignment.CenterVertically) {
                // A NetEase VIP song without VIP plays a preview clip.
                if (song.id in trialIds) { TagChip("试听"); Spacer(Modifier.width(6.dp)) }
                song.infoTags.takeIf { it.isNotEmpty() }?.let { Text(it.joinToString(" · "), color = dim, style = MaterialTheme.typography.labelSmall) }
            }
            Spacer(Modifier.weight(1f))
            val displayedPosition = dragging?.let { (it * duration).toLong() } ?: position
            Text("-" + (duration - displayedPosition).coerceAtLeast(0).clockText(), color = dim, style = MaterialTheme.typography.bodySmall)
        }
        Spacer(Modifier.height(8.dp))
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly, verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = nav.player::toggleShuffle) {
                Icon(Icons.Rounded.Shuffle, "随机", tint = if (state.shuffle) MaterialTheme.colorScheme.primary else dim)
            }
            IconButton(onClick = nav.player::previous, modifier = Modifier.size(56.dp)) {
                Icon(Icons.Rounded.SkipPrevious, "上一首", tint = white, modifier = Modifier.size(40.dp))
            }
            PlayPauseButton(state.isPlaying, state.isBuffering, size = 68, onClick = nav.player::togglePlay)
            IconButton(onClick = nav.player::next, modifier = Modifier.size(56.dp)) {
                Icon(Icons.Rounded.SkipNext, "下一首", tint = white, modifier = Modifier.size(40.dp))
            }
            IconButton(onClick = nav.player::cycleRepeat) {
                Icon(
                    if (state.repeatMode == Player.REPEAT_MODE_ONE) Icons.Rounded.RepeatOne else Icons.Rounded.Repeat, "循环",
                    tint = if (state.repeatMode == Player.REPEAT_MODE_OFF) dim else MaterialTheme.colorScheme.primary,
                )
            }
        }
    }
}

@Composable
private fun PlayerPanelTabs(showLyrics: Boolean, queueSize: Int, selectLyrics: (Boolean) -> Unit) {
    val colors = FilterChipDefaults.filterChipColors(
        labelColor = Color.White.copy(alpha = 0.7f),
        selectedContainerColor = Color.White.copy(alpha = 0.16f),
        selectedLabelColor = Color.White,
    )
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        FilterChip(selected = showLyrics, onClick = { selectLyrics(true) }, label = { Text("歌词") }, colors = colors, border = null)
        FilterChip(selected = !showLyrics, onClick = { selectLyrics(false) }, label = { Text("播放队列 · $queueSize") },
            colors = colors, border = null)
    }
}

/** The line being sung, asked of the player ten times a second: [position] only comes twice a second. */
@Composable
private fun rememberExactLine(nav: AppNav, lines: List<LyricLine>, position: Long, isPlaying: Boolean) =
    produceState(-1, lines, position, isPlaying) {
        fun find() = LrcParser.currentIndex(lines, (nav.player.exactPositionMs ?: position) + 150)
        value = find()
        while (isPlaying) { delay(100); value = find() }
    }

/**
 * Synced lyrics: the line being sung is highlighted and kept in view, unless the list was just
 * scrolled by hand; tapping a line seeks there. Untimed lyrics are shown as they are.
 */
@Composable
internal fun LyricsPanel(nav: AppNav, modifier: Modifier) {
    val playerState by nav.player.state.collectAsStateWithLifecycle()
    val lyrics by nav.lyrics.state.collectAsStateWithLifecycle()
    val position by nav.player.positionMs.collectAsStateWithLifecycle()
    val song = playerState.current ?: return
    LaunchedEffect(song.id) { nav.lyrics.loadIfNeeded(song) }

    val lines = if (lyrics.songId == song.id) lyrics.lines else emptyList()
    // A little ahead, so a line lights up as it starts rather than after the next poll.
    val current by if (LocalMotion.current) rememberExactLine(nav, lines, position, playerState.isPlaying)
        else remember(lines) { derivedStateOf { LrcParser.currentIndex(lines, position + 250) } }
    val listState = rememberLazyListState()
    val dragged by listState.interactionSource.collectIsDraggedAsState()
    var lastDragAt by remember(song.id) { mutableStateOf(0L) }
    LaunchedEffect(dragged) { if (dragged) lastDragAt = System.currentTimeMillis() }
    LaunchedEffect(current, lines) {
        if (current < 0 || dragged || System.currentTimeMillis() - lastDragAt < 3_000) return@LaunchedEffect
        listState.animateScrollToItem(current)
    }

    BoxWithConstraints(modifier, contentAlignment = Alignment.Center) {
        when {
            lyrics.songId != song.id || lyrics.isLoading -> CircularProgressIndicator(color = Color.White.copy(alpha = 0.6f))
            lines.isEmpty() -> Text(if (lyrics.failed) "歌词加载失败" else "暂无歌词", color = Color.White.copy(alpha = 0.55f),
                style = MaterialTheme.typography.titleMedium)
            LocalMotion.current -> GlidingLyrics(
                lines, current, lyrics.isTimed, modifier = Modifier.fillMaxSize(),
                onPick = { nav.player.seekTo(it); if (!playerState.wantsToPlay) nav.player.togglePlay() },
            )
            else -> LazyColumn(
                state = listState,
                modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(vertical = if (lyrics.isTimed) (maxHeight / 2 - 24.dp).coerceAtLeast(0.dp) else 16.dp),
            ) {
                itemsIndexed(lines, key = { i, _ -> i }) { index, line ->
                    val active = index == current
                    Text(
                        line.text,
                        color = if (active) Color.White else Color.White.copy(alpha = if (lyrics.isTimed) 0.45f else 0.8f),
                        style = if (active) MaterialTheme.typography.titleLarge else MaterialTheme.typography.titleMedium,
                        fontWeight = if (active) FontWeight.Bold else FontWeight.Normal,
                        textAlign = TextAlign.Center,
                        modifier = Modifier.fillMaxWidth()
                            .clickable(enabled = line.timeMs != null) {
                                line.timeMs?.let { nav.player.seekTo(it); if (!playerState.isPlaying) nav.player.togglePlay() }
                                lastDragAt = 0
                            }
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                    )
                }
            }
        }
    }
}

@Composable
internal fun QueuePanel(nav: AppNav, modifier: Modifier) {
    val state by nav.player.state.collectAsStateWithLifecycle()
    val listState = rememberLazyListState()
    val density = LocalDensity.current
    val edge = with(density) { 44.dp.toPx() }
    val step = with(density) { 12.dp.toPx() }
    val handleLeft = with(density) { 108.dp.toPx() }
    val handleRight = with(density) { 60.dp.toPx() }
    val motion = LocalMotion.current
    // With motion a row is known by its song, so that it's seen moving when the order changes.
    val keys = remember(state.queue, motion) {
        val seen = HashMap<String, Int>()
        state.queue.mapIndexed { i, song -> if (motion) "${seen.merge(song.id, 1) { a, b -> a + b }}-${song.id}" else "$i-${song.id}" }
    }
    var draggedIndex by remember { mutableIntStateOf(-1) }
    var dragY by remember { mutableFloatStateOf(0f) }
    val targetIndex by remember(listState, state.currentIndex) {
        derivedStateOf {
            if (draggedIndex < 0) -1 else listState.layoutInfo.visibleItemsInfo
                .filter { it.index > state.currentIndex }.minByOrNull { abs(it.offset + it.size / 2f - dragY) }?.index ?: -1
        }
    }
    LaunchedEffect(state.currentIndex) {
        if (state.currentIndex >= 0) listState.scrollToItem((state.currentIndex - 1).coerceAtLeast(0))
    }
    LaunchedEffect(draggedIndex) {
        while (draggedIndex >= 0) {
            val viewport = listState.layoutInfo
            when {
                dragY >= viewport.viewportEndOffset - edge -> listState.scrollBy(step)
                dragY <= viewport.viewportStartOffset + edge -> listState.scrollBy(-step)
            }
            delay(35)
        }
    }
    Column(modifier) {
        LazyColumn(
            state = listState,
            contentPadding = PaddingValues(bottom = 8.dp),
            modifier = Modifier.pointerInput(state.currentIndex, handleLeft, handleRight) {
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
                    if (down.position.x !in (size.width - handleLeft)..(size.width - handleRight)) return@awaitEachGesture
                    val item = listState.layoutInfo.visibleItemsInfo.firstOrNull {
                        down.position.y >= it.offset && down.position.y < it.offset + it.size
                    } ?: return@awaitEachGesture
                    if (item.index <= state.currentIndex) return@awaitEachGesture
                    try {
                        while (true) {
                            val change = awaitPointerEvent(PointerEventPass.Initial).changes.firstOrNull { it.id == down.id } ?: break
                            if (!change.pressed) {
                                if (draggedIndex >= 0) {
                                    change.consume()
                                    nav.player.moveUpcoming(draggedIndex, targetIndex)
                                }
                                break
                            }
                            if (draggedIndex < 0 && abs(change.position.y - down.position.y) >= viewConfiguration.touchSlop) {
                                draggedIndex = item.index
                            }
                            if (draggedIndex >= 0) {
                                change.consume()
                                dragY = change.position.y
                            }
                        }
                    } finally {
                        draggedIndex = -1
                    }
                }
            },
        ) {
            itemsIndexed(state.queue, key = { i, _ -> keys[i] }) { index, song ->
                val current = index == state.currentIndex
                val movable = index > state.currentIndex
                val background = when (index) {
                    targetIndex -> Color.White.copy(alpha = 0.19f)
                    draggedIndex, state.currentIndex -> Color.White.copy(alpha = 0.08f)
                    else -> Color.Transparent
                }
                Row(
                    (if (motion) Modifier.animateItem() else Modifier).fillMaxWidth().background(background, RoundedCornerShape(8.dp))
                        .padding(horizontal = 12.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Row(Modifier.weight(1f).clickable { nav.player.playAt(index) }, verticalAlignment = Alignment.CenterVertically) {
                        Box {
                            Artwork(nav.repo.imageUrl(song, 120), Modifier.size(40.dp), shape = RoundedCornerShape(5.dp), sizePx = 120)
                            if (motion && current) PlayingMarker(Modifier.matchParentSize().clip(RoundedCornerShape(5.dp)))
                        }
                        Spacer(Modifier.width(12.dp))
                        Column(Modifier.weight(1f)) {
                            Text(song.name, color = if (current && !motion) MaterialTheme.colorScheme.primary else Color.White,
                                maxLines = 1, overflow = TextOverflow.Ellipsis, fontWeight = if (current) FontWeight.SemiBold else FontWeight.Normal)
                            Text(song.artistLine, color = Color.White.copy(alpha = 0.7f), style = MaterialTheme.typography.bodySmall,
                                maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                    if (movable) {
                        var moveMenu by remember { mutableStateOf(false) }
                        Box {
                            IconButton(onClick = { moveMenu = true }) {
                                Icon(Icons.Rounded.DragHandle, "调整待播顺序：${song.name}", tint = Color.White.copy(alpha = 0.76f))
                            }
                            DropdownMenu(expanded = moveMenu, onDismissRequest = { moveMenu = false }) {
                                DropdownMenuItem(text = { Text("上移") }, enabled = index > state.currentIndex + 1,
                                    onClick = { moveMenu = false; nav.player.moveUpcoming(index, index - 1) })
                                DropdownMenuItem(text = { Text("下移") }, enabled = index < state.queue.lastIndex,
                                    onClick = { moveMenu = false; nav.player.moveUpcoming(index, index + 1) })
                            }
                        }
                    }
                    if (!current) {
                        IconButton(onClick = { nav.player.removeAt(index) }) {
                            Icon(Icons.Rounded.Close, "移出队列：${song.name}", tint = Color.White.copy(alpha = 0.6f), modifier = Modifier.size(18.dp))
                        }
                    }
                }
            }
        }
    }
}
