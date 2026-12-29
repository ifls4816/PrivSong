package com.privsong.app.ui

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas as BitmapCanvas
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.Paint
import androidx.activity.compose.PredictiveBackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.EaseOut
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.keyframes
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.QueueMusic
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.rounded.Lyrics
import androidx.compose.material.icons.rounded.Repeat
import androidx.compose.material.icons.rounded.RepeatOne
import androidx.compose.material.icons.rounded.Shuffle
import androidx.compose.material.icons.rounded.SkipNext
import androidx.compose.material.icons.rounded.SkipPrevious
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.geometry.lerp
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.core.graphics.drawable.toBitmap
import androidx.core.graphics.scale
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.media3.common.Player
import coil.compose.AsyncImage
import coil.imageLoader
import coil.request.ImageRequest
import coil.request.SuccessResult
import coil.transform.RoundedCornersTransformation
import com.privsong.app.data.AudioItem
import com.privsong.app.data.clockText
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlin.math.abs

/**
 * The phone's player page, which grows out of the bar at the bottom and shrinks back into it. One value
 * drives every part of it, so a finger can take hold halfway and carry on from there.
 */
@Stable
class PlayerSheet(private val scope: CoroutineScope) {
    private val amount = Animatable(0f)
    /** 0 is the bar, 1 the whole screen. */
    val progress: Float get() = amount.value
    /** Whether the page is there at all, however little of it shows. */
    var isShown by mutableStateOf(false)
        private set
    /** The bar gives a little as the page lands in it. */
    val landing = Animatable(1f)
    /** Where the bar, its cover and its titles are on screen. */
    var bar by mutableStateOf(Rect.Zero)
    var cover by mutableStateOf(Rect.Zero)
    var titles by mutableStateOf(Rect.Zero)

    private var dragStart = 0f
    private var dragged = 0f

    fun open() {
        isShown = true
        scope.launch {
            // The page is laid out in the first of these; that isn't charged to the movement.
            if (progress == 0f) repeat(2) { withFrameNanos {} }
            amount.animateTo(1f, tween(380, easing = CubicBezierEasing(0.16f, 0f, 0.21f, 1f)))
        }
    }

    fun close() {
        scope.launch {
            amount.animateTo(0f, tween((130 + 190 * progress).toInt(), easing = EaseOut))
            isShown = false
            landing.snapTo(0.965f)
            landing.animateTo(1f, keyframes { durationMillis = 220; 1.012f at 114 })
        }
    }

    /** At once, for a turned screen or a queue that has been emptied. */
    fun set(open: Boolean) {
        isShown = open
        moveTo(if (open) 1f else 0f)
    }

    fun moveTo(value: Float) {
        scope.launch(start = CoroutineStart.UNDISPATCHED) { amount.snapTo(value.coerceIn(0f, 1f)) }
    }

    fun beginDrag() {
        isShown = true
        dragStart = progress
        dragged = 0f
    }

    /** [delta] is downwards. The page is through most of its way when the finger has crossed two thirds of the screen. */
    fun drag(delta: Float, height: Float) {
        dragged += delta
        moveTo(dragStart - dragged / (height * 0.68f))
    }

    /** Goes the way it was flung, else to whichever end it's well on its way to. */
    fun endDrag(velocity: Float, fling: Float) {
        val closes = when {
            velocity > fling -> true
            velocity < -fling -> false
            dragStart > 0.5f -> progress <= dragStart * 0.59f
            else -> progress < 0.3f
        }
        if (closes) close() else open()
    }
}

/** The part of the screen the page fills on its way, rounded while it's between its two places. */
private class PanelShape(private val panel: Rect, private val radius: Float) : Shape {
    override fun createOutline(size: Size, layoutDirection: LayoutDirection, density: Density): Outline =
        Outline.Rounded(RoundRect(panel, CornerRadius(radius)))
}

/** Lays a drag down (or up) on the page, wherever it starts. */
@Composable
fun Modifier.pullsSheet(sheet: PlayerSheet, height: Float): Modifier {
    val fling = with(LocalDensity.current) { 550.dp.toPx() }
    return draggable(
        rememberDraggableState { sheet.drag(it, height) }, Orientation.Vertical,
        onDragStarted = { sheet.beginDrag() }, onDragStopped = { sheet.endDrag(it, fling) },
    )
}

/** Comes in during the second half of the way up, and goes in the first half of the way down. */
private fun Modifier.reveals(sheet: PlayerSheet, from: Float = 0.43f): Modifier = graphicsLayer {
    val shown = smoothStep((sheet.progress - from) / (1 - from))
    alpha = shown
    translationY = (1 - shown) * 12.dp.toPx()
}

private fun mix(from: Float, to: Float, amount: Float): Float = from + (to - from) * amount

private enum class Panel { COVER, LYRICS, QUEUE }

@Composable
fun PhonePlayerSheet(sheet: PlayerSheet, nav: AppNav, onOpenAlbum: (String) -> Unit) {
    val state by nav.player.state.collectAsStateWithLifecycle()
    val song = state.current
    LaunchedEffect(song == null) { if (song == null) sheet.set(open = false) }
    if (song == null) return

    var panel by rememberSaveable { mutableStateOf(Panel.COVER) }
    // The side the next song's titles come in from: the right, unless 上一首 is what brings it.
    var direction by remember { mutableIntStateOf(1) }
    LaunchedEffect(song.id) { direction = 1 }
    val scope = rememberCoroutineScope()
    fun previous() {
        direction = -1
        scope.launch {
            // The titles leaving have to be drawn with their new way out before the song changes.
            withFrameNanos {}
            nav.player.previous()
            // For the first song, which only starts over.
            delay(1_000)
            direction = 1
        }
    }
    var confirmsClear by remember { mutableStateOf(false) }

    PredictiveBackHandler { gesture ->
        try {
            gesture.collect { sheet.moveTo(1 - 0.14f * it.progress) }
            sheet.close()
        } catch (e: CancellationException) {
            sheet.open()
            throw e
        }
    }

    BoxWithConstraints(
        Modifier.fillMaxSize()
            .graphicsLayer {
                val p = sheet.progress
                val whole = Rect(0f, 0f, size.width, size.height)
                val radius = 30.dp.toPx() * (p / 0.1f).coerceAtMost(1f) * ((1 - p) / 0.06f).coerceIn(0f, 1f)
                shape = PanelShape(lerp(if (sheet.bar.isEmpty) whole else sheet.bar, whole, p), radius)
                clip = p < 1f
                // The bar takes over only once the page nearly is the bar.
                alpha = smoothStep(p / 0.035f)
            }
            // Nothing under the page is to be tapped through it.
            .pointerInput(Unit) { detectTapGestures { } },
    ) {
        val height = constraints.maxHeight.toFloat()
        val rise = (constraints.maxWidth * 0.035f).toInt()
        // The bar's own colour first, and the cover's over it as the page grows.
        Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.surfaceContainerHigh))
        PlayerBackdrop(nav.repo.imageUrl(song, 160), Modifier.fillMaxSize().graphicsLayer { alpha = smoothStep(sheet.progress) })

        Column(
            Modifier.fillMaxSize().safeDrawingPadding()
                // Lyrics and the queue scroll by themselves; there only the top strip pulls.
                .then(if (panel == Panel.COVER) Modifier.pullsSheet(sheet, height) else Modifier),
        ) {
            Box(
                Modifier.fillMaxWidth().height(44.dp)
                    .then(if (panel != Panel.COVER) Modifier.pullsSheet(sheet, height) else Modifier)
                    .clickable(interactionSource = null, indication = null, role = Role.Button, onClick = sheet::close)
                    .semantics { contentDescription = "收起" }
                    .reveals(sheet),
                contentAlignment = Alignment.Center,
            ) { Handle() }
            Column(Modifier.weight(1f).padding(start = 26.dp, end = 26.dp, bottom = 10.dp)) {
                Box(Modifier.weight(1f).fillMaxWidth()) {
                    FlyingCover(sheet, nav, song, state.wantsToPlay, state.isBuffering, isFront = panel == Panel.COVER)
                    AnimatedContent(
                        panel, Modifier.fillMaxSize().reveals(sheet), label = "panel",
                        transitionSpec = {
                            (fadeIn(swiftSpring(0.35f, 0.86f)) + slideInVertically(swiftSpring(0.35f, 0.86f)) { rise }) togetherWith
                                (fadeOut(tween(140)) + slideOutVertically(tween(200)) { rise }) using SizeTransform(clip = false)
                        },
                    ) { shown ->
                        when (shown) {
                            Panel.COVER -> Spacer(Modifier.fillMaxSize())
                            Panel.LYRICS -> LyricsPanel(nav, Modifier.fillMaxSize())
                            Panel.QUEUE -> Column(Modifier.fillMaxSize()) {
                                Row(Modifier.fillMaxWidth().height(48.dp), verticalAlignment = Alignment.CenterVertically) {
                                    Text("播放队列", Modifier.weight(1f), Color.White, style = MaterialTheme.typography.titleMedium)
                                    if (state.currentIndex in 0 until state.queue.lastIndex) TextButton({ confirmsClear = true }) { Text("清空待播", color = Color.White) }
                                }
                                QueuePanel(nav, Modifier.weight(1f).fillMaxWidth())
                            }
                        }
                    }
                }
                Spacer(Modifier.height(16.dp))
                Titles(sheet, nav, song, direction, onOpenAlbum)
                Progress(nav, song, Modifier.reveals(sheet, from = 0.74f))
                Spacer(Modifier.height(10.dp))
                Transport(nav, Modifier.reveals(sheet), ::previous)
                Row(Modifier.fillMaxWidth().padding(top = 10.dp).reveals(sheet), Arrangement.SpaceEvenly) {
                    PanelButton(Icons.Rounded.Lyrics, "歌词", panel == Panel.LYRICS) { panel = if (panel == Panel.LYRICS) Panel.COVER else Panel.LYRICS }
                    SleepButton(nav.player.sleepTimer, Color.White.copy(alpha = 0.7f))
                    PanelButton(Icons.AutoMirrored.Rounded.QueueMusic, "播放队列", panel == Panel.QUEUE) { panel = if (panel == Panel.QUEUE) Panel.COVER else Panel.QUEUE }
                }
            }
        }
    }
    if (confirmsClear) ClearUpcomingDialog(nav) { confirmsClear = false }
}

@Composable
private fun Handle() {
    Box(Modifier.size(width = 38.dp, height = 5.dp).background(Color.White.copy(alpha = 0.55f), CircleShape))
}

// ---- The bar ----

/** The bar the page grows out of; pulling it up brings the page along with the finger. */
@Composable
fun PhoneMiniPlayer(sheet: PlayerSheet, nav: AppNav) {
    val state by nav.player.state.collectAsStateWithLifecycle()
    val position by nav.player.positionMs.collectAsStateWithLifecycle()
    // Kept while the bar leaves, once the queue has been emptied.
    val last = remember { arrayOfNulls<AudioItem>(1) }
    val song = state.current ?: last[0] ?: return
    last[0] = song
    val height = LocalWindowInfo.current.containerSize.height.toFloat()
    Column(
        Modifier.fillMaxWidth().onGloballyPositioned { sheet.bar = it.boundsInRoot() }
            .graphicsLayer { scaleX = sheet.landing.value; scaleY = sheet.landing.value }
            .background(MaterialTheme.colorScheme.surfaceContainerHigh).pullsSheet(sheet, height),
    ) {
        LinearProgressIndicator(
            progress = { if (state.durationMs > 0) (position.toFloat() / state.durationMs).coerceIn(0f, 1f) else 0f },
            modifier = Modifier.fillMaxWidth().height(2.dp), drawStopIndicator = {}, gapSize = 0.dp,
        )
        Row(
            Modifier.fillMaxWidth().height(64.dp).clickable(interactionSource = null, indication = null, onClick = sheet::open)
                .padding(start = 16.dp, end = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            // A new song's cover and titles fade in over the last ones, in place.
            AnimatedContent(
                song, Modifier.size(MINI_COVER).onGloballyPositioned { sheet.cover = it.boundsInRoot() }, contentKey = { it.id }, label = "cover",
                transitionSpec = { fadeIn(tween(300)) togetherWith fadeOut(tween(1, delayMillis = 300)) },
            ) { Artwork(nav.repo.imageUrl(it, 160), Modifier.fillMaxSize(), RoundedCornerShape(MINI_CORNER)) }
            Spacer(Modifier.width(12.dp))
            AnimatedContent(
                song, Modifier.weight(1f).onGloballyPositioned { sheet.titles = it.boundsInRoot() }, contentKey = { it.id }, label = "titles",
                transitionSpec = { fadeIn(tween(300)) togetherWith fadeOut(tween(200)) },
            ) {
                Column(Modifier.fillMaxWidth()) {
                    Text(it.name, style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(it.artistLine, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
            SpringButton(nav.player::togglePlay, 46, color = MaterialTheme.colorScheme.primary) {
                PlayPauseGlyph(state.wantsToPlay, state.isBuffering, 26, MaterialTheme.colorScheme.onPrimary)
            }
            SpringButton(nav.player::next, 46) { Icon(Icons.Rounded.SkipNext, "下一首", tint = MaterialTheme.colorScheme.onSurface) }
        }
    }
}

// ---- The cover ----

/**
 * The cover on its way between the bar and its place on the page. There it shrinks while the song is
 * paused, and a new song's cover starts small and grows once the song is really playing.
 */
@Composable
private fun FlyingCover(sheet: PlayerSheet, nav: AppNav, song: AudioItem, isPlaying: Boolean, isBuffering: Boolean, isFront: Boolean) {
    val covers = rememberCovers(nav)
    val context = LocalContext.current
    // Whose cover shows. The last one stays until the next is there to take its place.
    var shown by remember { mutableStateOf(song) }
    var hasGrown by remember { mutableStateOf(true) }
    val growth = remember { Animatable(if (isPlaying) 1f else PAUSED) }
    LaunchedEffect(song.id) {
        if (shown.id == song.id) return@LaunchedEffect
        covers.small(song)?.let { withTimeoutOrNull(500) { context.imageLoader.execute(it) } }
        hasGrown = false
        growth.snapTo(PAUSED)
        shown = song
        // Long enough to be seen small.
        delay(180)
        hasGrown = true
    }
    val isSounding = isPlaying && !isBuffering
    LaunchedEffect(shown.id, hasGrown, isPlaying, isSounding) {
        // A new song's waits until it can be heard; one that only buffers for a moment stays as it is.
        if (!hasGrown || (isPlaying && !isSounding && growth.value < 1f)) return@LaunchedEffect
        growth.animateTo(if (isPlaying) 1f else PAUSED, swiftSpring(0.4f))
    }
    val state by nav.player.state.collectAsStateWithLifecycle()
    LaunchedEffect(state.currentIndex, state.queue) {
        // The songs either side, so that their covers are there when they're wanted.
        for (offset in listOf(1, -1)) state.queue.getOrNull(state.currentIndex + offset)?.let { next ->
            covers.small(next)?.let(context.imageLoader::enqueue)
            covers.large(next)?.let { context.imageLoader.enqueue(it.newBuilder().size(720).build()) }
        }
    }
    val presence by animateFloatAsState(if (isFront) 1f else 0f, tween(220), label = "cover")
    var place by remember { mutableStateOf(Rect.Zero) }
    BoxWithConstraints(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        val side = minOf(maxWidth, maxHeight, 400.dp)
        Box(Modifier.size(side).onGloballyPositioned { place = it.boundsInRoot() }) {
            Box(
                Modifier.fillMaxSize().graphicsLayer {
                    val p = sheet.progress
                    val from = if (sheet.cover.isEmpty) place else sheet.cover
                    if (!place.isEmpty) {
                        val scale = mix(from.width / place.width, growth.value, p)
                        scaleX = scale
                        scaleY = scale
                        translationX = (from.center.x - place.center.x) * (1 - p)
                        translationY = (from.center.y - place.center.y) * (1 - p)
                    }
                    alpha = mix(1f, presence, p)
                    shape = RoundedCornerShape(COVER_CORNER)
                    clip = true
                    shadowElevation = 22.dp.toPx() * p * presence
                },
            ) {
                Artwork(null, Modifier.fillMaxSize(), RoundedCornerShape(COVER_CORNER))
                // The bar's small cover is in memory already, so there's a picture from the first frame. A
                // little larger than its place, since its own round corners are coarser than these.
                AsyncImage(covers.small(shown), null, Modifier.fillMaxSize().graphicsLayer { scaleX = 1.1f; scaleY = 1.1f }, contentScale = ContentScale.Crop)
                AsyncImage(covers.large(shown), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
            }
        }
    }
}

private const val PAUSED = 0.84f
private val COVER_CORNER = 16.dp
/** The bar's cover, whose picture is in memory already. */
val MINI_COVER = 46.dp
val MINI_CORNER = 6.dp

/** The two pictures of a song's cover that the page draws. */
private class Covers(private val nav: AppNav, private val context: Context, density: Density) {
    private val side = with(density) { MINI_COVER.roundToPx() }
    private val corner = with(density) { MINI_CORNER.toPx() }

    /** Asked for just as the bar asks, so that it's the same picture in the cache. */
    fun small(song: AudioItem): ImageRequest? = nav.repo.imageUrl(song, 160)?.let {
        ImageRequest.Builder(context).data(it).size(side).transformations(RoundedCornersTransformation(corner)).build()
    }

    fun large(song: AudioItem): ImageRequest? = nav.repo.imageUrl(song, 800)?.let { ImageRequest.Builder(context).data(it).crossfade(220).build() }
}

@Composable
private fun rememberCovers(nav: AppNav): Covers {
    val context = LocalContext.current
    val density = LocalDensity.current
    return remember(nav, context, density) { Covers(nav, context, density) }
}

// ---- The backdrop ----

/** The cover blurred to a wash of its colours, dimmed toward the bottom. A new song's fades in over the last. */
@Composable
private fun PlayerBackdrop(url: String?, modifier: Modifier) {
    val context = LocalContext.current
    val wash by produceState<ImageBitmap?>(null, url) {
        val request = ImageRequest.Builder(context).data(url ?: return@produceState).size(96).allowHardware(false).build()
        (context.imageLoader.execute(request) as? SuccessResult)?.let { value = it.drawable.toBitmap(96, 96).toWash().asImageBitmap() }
    }
    Box(modifier.background(Brush.verticalGradient(listOf(Color(0xFF333333), Color(0xFF101010))))) {
        AnimatedContent(
            wash, Modifier.fillMaxSize(), label = "backdrop",
            transitionSpec = {
                // The first one is simply there; fading it in would look like a black page taking on colour.
                if (initialState == null) EnterTransition.None togetherWith ExitTransition.None
                // The last one stays as it is underneath until the new one covers it.
                else fadeIn(tween(600)) togetherWith fadeOut(tween(1, delayMillis = 600))
            },
        ) { picture ->
            if (picture != null) Image(picture, null, Modifier.fillMaxSize(), contentScale = ContentScale.FillBounds, filterQuality = FilterQuality.High)
            else Spacer(Modifier.fillMaxSize())
        }
        Box(Modifier.fillMaxSize().background(Brush.verticalGradient(listOf(Color.Black.copy(alpha = 0.14f), Color.Black.copy(alpha = 0.5f)))))
    }
}

/** Blurred once at this size rather than by the GPU on every frame, and stretched over the screen. */
private fun Bitmap.toWash(): Bitmap {
    val side = 40
    val small = scale(side, side)
    var pixels = IntArray(side * side).also { small.getPixels(it, 0, side, 0, 0, side, side) }
    // Three passes of a box come close to the bell curve of a real blur.
    repeat(3) { pixels = pixels.boxBlurred(side, 5) }
    val blurred = Bitmap.createBitmap(pixels, side, side, Bitmap.Config.ARGB_8888)
    val vivid = Bitmap.createBitmap(side, side, Bitmap.Config.ARGB_8888)
    val paint = Paint().apply { colorFilter = ColorMatrixColorFilter(ColorMatrix().apply { setSaturation(1.6f) }) }
    BitmapCanvas(vivid).drawBitmap(blurred, 0f, 0f, paint)
    return vivid
}

private fun IntArray.boxBlurred(side: Int, radius: Int): IntArray {
    fun pass(source: IntArray, step: Int) = IntArray(size) { at ->
        val position = at / step % side
        var red = 0; var green = 0; var blue = 0
        for (offset in -radius..radius) {
            val pixel = source[at + ((position + offset).coerceIn(0, side - 1) - position) * step]
            red += pixel shr 16 and 0xFF; green += pixel shr 8 and 0xFF; blue += pixel and 0xFF
        }
        val count = 2 * radius + 1
        (0xFF shl 24) or (red / count shl 16) or (green / count shl 8) or (blue / count)
    }
    return pass(pass(this, 1), side)
}

// ---- Titles and controls ----

/** The titles travel with the cover, and a new song's push the old ones out. */
@Composable
private fun Titles(sheet: PlayerSheet, nav: AppNav, song: AudioItem, direction: Int, onOpenAlbum: (String) -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    val dimInk = MaterialTheme.colorScheme.onSurfaceVariant
    fun towards(start: Color, end: Color) = lerp(start, end, smoothStep((sheet.progress - 0.2f) / 0.58f))
    var place by remember { mutableStateOf(Rect.Zero) }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.weight(1f).onGloballyPositioned { place = it.boundsInRoot() }) {
            AnimatedContent(
                song, label = "titles", contentKey = { it.id },
                modifier = Modifier.fillMaxWidth()
                    .graphicsLayer {
                        val from = sheet.titles
                        if (from.isEmpty || place.isEmpty) return@graphicsLayer
                        val left = 1 - sheet.progress
                        val scale = 1 - (1 - (from.height / place.height).coerceAtMost(1f)) * left
                        transformOrigin = TransformOrigin(0f, 0f)
                        scaleX = scale
                        scaleY = scale
                        translationX = (from.left - place.left) * left
                        translationY = (from.top - place.top) * left
                        // Out of sight while the cover crosses their way.
                        alpha = smoothStep(abs(sheet.progress - 0.17f) / 0.15f)
                    }
                    .clipToBounds(),
                transitionSpec = {
                    val way = direction
                    (slideInHorizontally(swiftSpring(0.42f)) { way * it } + fadeIn(tween(250))) togetherWith
                        (slideOutHorizontally(swiftSpring(0.42f)) { -way * it } + fadeOut(tween(200))) using SizeTransform(clip = false)
                },
            ) { shown ->
                Column(Modifier.fillMaxWidth()) {
                    Ink(shown.name, MaterialTheme.typography.titleLarge) { towards(ink, Color.White) }
                    Ink(
                        shown.subtitle, MaterialTheme.typography.bodyLarge,
                        Modifier.clickable(enabled = shown.albumId != null || shown.album != null) { onOpenAlbum(shown.albumGroupId) },
                    ) { towards(dimInk, Color.White.copy(alpha = 0.65f)) }
                }
            }
        }
        HeartButton(nav, song, Modifier.reveals(sheet))
    }
}

/** Text whose colour changes along the way without being laid out again. */
@Composable
private fun Ink(text: String, style: TextStyle, modifier: Modifier = Modifier, color: () -> Color) =
    BasicText(text, modifier, style, maxLines = 1, overflow = TextOverflow.Ellipsis, color = { color() })

@Composable
private fun HeartButton(nav: AppNav, song: AudioItem, modifier: Modifier) {
    val liked = song.isLiked()
    val scope = rememberCoroutineScope()
    val bounce = remember { Animatable(1f) }
    val tap = rememberTap()
    val tint by animateColorAsState(if (liked) Color.White else Color.White.copy(alpha = 0.75f), tween(180), label = "heart")
    IconButton(
        modifier = modifier,
        onClick = {
            tap()
            scope.launch { runCatching { nav.actions.setFavorite(song, !liked) } }
            scope.launch {
                bounce.snapTo(0.7f)
                bounce.animateTo(1f, swiftSpring(0.35f, 0.4f))
            }
        },
    ) {
        Icon(if (liked) Icons.Rounded.Favorite else Icons.Rounded.FavoriteBorder, "喜欢", Modifier.graphicsLayer { scaleX = bounce.value; scaleY = bounce.value }, tint)
    }
}

@Composable
private fun Progress(nav: AppNav, song: AudioItem, modifier: Modifier) {
    val state by nav.player.state.collectAsStateWithLifecycle()
    val position by nav.player.positionMs.collectAsStateWithLifecycle()
    val trialIds by nav.netease.trialIds.collectAsStateWithLifecycle()
    var held by remember { mutableStateOf<Float?>(null) }
    val duration = state.durationMs.coerceAtLeast(1)
    val shown = held?.let { (it * duration).toLong() } ?: position
    val dim = Color.White.copy(alpha = 0.65f)
    Column(modifier) {
        Slider(
            value = held ?: (position.toFloat() / duration).coerceIn(0f, 1f),
            onValueChange = { held = it },
            onValueChangeFinished = { held?.let { nav.player.seekTo((it * duration).toLong()) }; held = null },
            colors = SliderDefaults.colors(thumbColor = Color.White, activeTrackColor = Color.White, inactiveTrackColor = Color.White.copy(alpha = 0.25f)),
            modifier = Modifier.height(34.dp),
        )
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(shown.clockText(), color = dim, style = MaterialTheme.typography.bodySmall)
            Row(Modifier.weight(1f), Arrangement.Center, Alignment.CenterVertically) {
                // A NetEase VIP song without VIP plays a preview clip.
                if (song.id in trialIds) { TagChip("试听"); Spacer(Modifier.width(6.dp)) }
                Text(song.infoTags.joinToString(" · "), color = dim, style = MaterialTheme.typography.labelSmall)
            }
            Text("-" + (duration - shown).coerceAtLeast(0).clockText(), color = dim, style = MaterialTheme.typography.bodySmall)
        }
    }
}

@Composable
private fun Transport(nav: AppNav, modifier: Modifier, onPrevious: () -> Unit) {
    val state by nav.player.state.collectAsStateWithLifecycle()
    // White on the cover's colours, where the app's red would be lost.
    val dim = Color.White.copy(alpha = 0.5f)
    val accent = MaterialTheme.colorScheme.primary
    Row(modifier.fillMaxWidth(), Arrangement.SpaceEvenly, Alignment.CenterVertically) {
        SpringButton(nav.player::toggleShuffle, 48) {
            Icon(Icons.Rounded.Shuffle, "随机", tint = animateColorAsState(if (state.shuffle) Color.White else dim, tween(180), label = "shuffle").value)
        }
        SpringButton(onPrevious, 60) { Icon(Icons.Rounded.SkipPrevious, "上一首", Modifier.size(42.dp), Color.White) }
        SpringButton(nav.player::togglePlay, 72, color = accent) {
            PlayPauseGlyph(state.wantsToPlay, state.isBuffering, 40, MaterialTheme.colorScheme.onPrimary)
        }
        SpringButton(nav.player::next, 60) { Icon(Icons.Rounded.SkipNext, "下一首", Modifier.size(42.dp), Color.White) }
        SpringButton(nav.player::cycleRepeat, 48) {
            AnimatedContent(state.repeatMode == Player.REPEAT_MODE_ONE, label = "repeat", transitionSpec = { fadeIn(tween(120)) togetherWith fadeOut(tween(90)) }) { one ->
                Icon(
                    if (one) Icons.Rounded.RepeatOne else Icons.Rounded.Repeat, "循环",
                    tint = animateColorAsState(if (state.repeatMode == Player.REPEAT_MODE_OFF) dim else Color.White, tween(180), label = "repeat").value,
                )
            }
        }
    }
}

/** A round button that gives under the finger and taps back. */
@Composable
fun SpringButton(onClick: () -> Unit, size: Int, modifier: Modifier = Modifier, color: Color = Color.Transparent, content: @Composable () -> Unit) {
    val source = remember { MutableInteractionSource() }
    val tap = rememberTap()
    Surface(
        onClick = { tap(); onClick() }, modifier = modifier.pressScale(source, pressed = 0.88f).size(size.dp),
        shape = CircleShape, color = color, interactionSource = source,
    ) { Box(contentAlignment = Alignment.Center) { content() } }
}

/** Opens its panel, and a second tap brings the cover back. */
@Composable
private fun PanelButton(icon: ImageVector, label: String, isSelected: Boolean, onClick: () -> Unit) {
    val tint by animateColorAsState(if (isSelected) Color.White else Color.White.copy(alpha = 0.55f), tween(180), label = label)
    SpringButton(onClick, 48) { Icon(icon, label, tint = tint) }
}
