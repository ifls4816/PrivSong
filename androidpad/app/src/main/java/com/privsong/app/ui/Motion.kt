package com.privsong.app.ui

import android.app.ActivityManager
import android.content.Context
import android.view.HapticFeedbackConstants
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.SpringSpec
import androidx.compose.animation.core.StartOffset
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.InteractionSource
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay
import kotlin.math.PI
import kotlin.math.sin

/**
 * Whether the app moves the way the iPhone's does. On phones only: the tablets this app began on have
 * a CPU and a GPU too weak for it, so they keep their plain page changes and nothing here runs there.
 */
val LocalMotion = staticCompositionLocalOf { false }

fun hasMotion(context: Context): Boolean =
    context.resources.configuration.smallestScreenWidthDp < PHONE_WIDTH_DP &&
        context.getSystemService(ActivityManager::class.java)?.isLowRamDevice != true

/** Whether a song is playing, for the bars on its rows. A state, so that only they redraw. */
val LocalIsPlaying = staticCompositionLocalOf<State<Boolean>> { mutableStateOf(false) }

/** The spring SwiftUI calls by its `response` and `dampingFraction`. */
fun <T> swiftSpring(response: Float, dampingFraction: Float = 1f): SpringSpec<T> {
    val frequency = (2 * PI / response).toFloat()
    return spring(dampingRatio = dampingFraction, stiffness = frequency * frequency)
}

fun smoothStep(value: Float): Float = value.coerceIn(0f, 1f).let { it * it * (3 - 2 * it) }

/** A light tap in the hand, for buttons whose effect is heard rather than seen. */
@Composable
fun rememberTap(): () -> Unit {
    val view = LocalView.current
    val motion = LocalMotion.current
    return remember(view, motion) { { if (motion) view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY) } }
}

/** Presses in a little while touched, and springs back. */
@Composable
fun Modifier.pressScale(source: InteractionSource, pressed: Float = 0.97f): Modifier {
    val isPressed by source.collectIsPressedAsState()
    val scale by animateFloatAsState(if (isPressed) pressed else 1f, swiftSpring(0.3f, 0.65f), label = "press")
    return graphicsLayer { scaleX = scale; scaleY = scale }
}

/** A card's tap: with motion it presses in, otherwise it shows the ripple it always has. */
@Composable
fun Modifier.cardClickable(onClick: () -> Unit): Modifier {
    if (!LocalMotion.current) return clickable(onClick = onClick)
    val source = remember { MutableInteractionSource() }
    return pressScale(source).clickable(source, indication = null, onClick = onClick)
}

/** Comes in from a little below as it fades in, once, when first shown. */
@Composable
fun Modifier.risesIn(): Modifier {
    if (!LocalMotion.current) return this
    val shown = remember { Animatable(0f) }
    LaunchedEffect(Unit) { shown.animateTo(1f, swiftSpring(0.4f)) }
    return graphicsLayer { alpha = shown.value; translationY = (1 - shown.value) * 12.dp.toPx() }
}

/** Fades in once, over whatever held its place while it loaded; [runs] false for what was there all along. */
@Composable
fun Modifier.fadesIn(runs: Boolean = true): Modifier {
    if (!LocalMotion.current || !runs) return this
    val shown = remember { Animatable(0f) }
    LaunchedEffect(Unit) { shown.animateTo(1f, tween(300)) }
    return graphicsLayer { alpha = shown.value }
}

/** One band of light sweeping over the blocks of a skeleton. */
@Composable
fun Modifier.shimmer(): Modifier {
    if (!LocalMotion.current) return this
    val travel by rememberInfiniteTransition(label = "shimmer")
        .animateFloat(0f, 1f, infiniteRepeatable(tween(1_700, easing = LinearEasing)), label = "band")
    val light = Color.White.copy(alpha = 0.14f)
    return graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }.drawWithContent {
        drawContent()
        val band = 110.dp.toPx()
        val x = -2 * band + travel * (size.width + 4 * band)
        // Over the blocks only, leaning a little.
        drawRect(
            Brush.linearGradient(listOf(Color.Transparent, light, Color.Transparent), Offset(x - band, 0f), Offset(x + band, band * 0.6f)),
            blendMode = BlendMode.SrcAtop,
        )
    }
}

/** Speed and phase of each bar's waves. */
private val BARS = listOf(5.2f to 0f, 6.9f to 1.9f, 4.4f to 3.5f, 6.1f to 0.9f)

/**
 * The level meter of the song that's playing. Each bar mixes two slow waves of its own, so the four
 * never move in step. They settle into short even pills when it pauses.
 */
@Composable
fun PlayingBars(color: Color, modifier: Modifier = Modifier) {
    val playing by LocalIsPlaying.current
    val movement = animateFloatAsState(if (playing) 1f else 0f, tween(350), label = "moving")
    // No clock runs while they're at rest.
    val isAtRest by remember(movement) { derivedStateOf { movement.value == 0f } }
    val clock = if (isAtRest) null else rememberInfiniteTransition(label = "bars")
        // The waves don't meet their beginning again, so it's long before they start over.
        .animateFloat(0f, 600f, infiniteRepeatable(tween(600_000, easing = LinearEasing)), label = "time")
    Canvas(modifier.size(width = 20.dp, height = 16.dp)) {
        val width = 3.dp.toPx()
        val gap = (size.width - BARS.size * width) / (BARS.size - 1)
        val now = clock?.value ?: 0f
        val moving = movement.value
        BARS.forEachIndexed { index, (speed, phase) ->
            val wave = 0.65f * sin(now * speed + phase) + 0.35f * sin(now * speed * 1.7f + phase * 2)
            val level = 0.2f + (0.08f + 0.72f * (wave + 1) / 2) * moving
            val height = size.height * level
            drawRoundRect(color, Offset(index * (width + gap), size.height - height), Size(width, height), CornerRadius(width / 2))
        }
    }
}

/** Covers the artwork of the song that's playing. */
@Composable
fun PlayingMarker(modifier: Modifier = Modifier) {
    Box(modifier.background(Color.Black.copy(alpha = 0.4f)), contentAlignment = Alignment.Center) { PlayingBars(Color.White) }
}

/** What shows on the play button while the song is on its way. */
@Composable
private fun LoadingWave(color: Color, scale: Float) {
    val transition = rememberInfiniteTransition(label = "wave")
    Row(Modifier.semantics { contentDescription = "正在缓冲" }, Arrangement.spacedBy((4 * scale).dp), Alignment.CenterVertically) {
        listOf(17, 26, 20).forEachIndexed { index, height ->
            val stretch by transition.animateFloat(
                0.45f, 1f,
                infiniteRepeatable(tween(620, easing = FastOutSlowInEasing), RepeatMode.Reverse, StartOffset(index * 240)),
                label = "bar$index",
            )
            Box(Modifier.width((5 * scale).dp).height((height * scale).dp)
                .graphicsLayer { scaleY = stretch }.background(color.copy(alpha = if (index == 1) 1f else 0.7f), CircleShape))
        }
    }
}

private enum class PlayGlyph { PLAY, PAUSE, LOADING }

/**
 * Play and pause turn into each other. The wave takes their place only once playback has been waiting for
 * a moment: a seek or a new song buffers for a fraction of a second, and swapping back and forth flickers.
 */
@Composable
fun PlayPauseGlyph(isPlaying: Boolean, isBuffering: Boolean, size: Int, color: Color) {
    var waited by remember { mutableStateOf(false) }
    LaunchedEffect(isBuffering) {
        waited = false
        if (isBuffering) { delay(400); waited = true }
    }
    val glyph = if (isBuffering && waited) PlayGlyph.LOADING else if (isPlaying) PlayGlyph.PAUSE else PlayGlyph.PLAY
    AnimatedContent(
        glyph, contentAlignment = Alignment.Center, label = "glyph",
        transitionSpec = {
            (fadeIn(tween(160)) + scaleIn(swiftSpring(0.3f, 0.7f), initialScale = 0.5f)) togetherWith
                (fadeOut(tween(110)) + scaleOut(tween(140), targetScale = 0.5f))
        },
    ) {
        when (it) {
            PlayGlyph.LOADING -> Box(Modifier.size(size.dp), Alignment.Center) { LoadingWave(color, size / 36f) }
            PlayGlyph.PAUSE -> Icon(Icons.Rounded.Pause, "暂停", Modifier.size(size.dp), color)
            PlayGlyph.PLAY -> Icon(Icons.Rounded.PlayArrow, "播放", Modifier.size(size.dp), color)
        }
    }
}
