package com.privsong.app.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.collectIsDraggedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.layout.positionInParent
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.privsong.app.lyrics.LyricLine
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

/** Where the line being sung rests: a third of the way down, so that more of what's coming shows. */
private const val ANCHOR = 0.32f

/**
 * The phone's lyrics, moving as the iPhone's do. When the song moves on a line, the column goes with it on
 * a spring, and each line below the one just left sets off a moment after the one before it: they open
 * apart and close up again like a string of beads. The line being sung is bright and full size, the others
 * dim and shrink with distance.
 *
 * The scroll itself jumps to the new place at once. What's animated is how far each line is still drawn
 * from it ([Glide]), which comes to nothing by itself, so a finger can take hold at any time.
 */
@Composable
fun GlidingLyrics(lines: List<LyricLine>, current: Int, isTimed: Boolean, onPick: (Long) -> Unit, modifier: Modifier = Modifier) {
    BoxWithConstraints(modifier) {
        val viewport = constraints.maxHeight.toFloat()
        val scroll = rememberScrollState()
        val tops = remember(lines) { FloatArray(lines.size) }
        val heights = remember(lines) { FloatArray(lines.size) }
        val glides = remember(lines) { mutableStateListOf<Glide>() }
        var now by remember { mutableLongStateOf(0L) }
        // What the last move left behind; kept without redrawing for it.
        val follow = remember(lines) { Follow() }
        val dragged by scroll.interactionSource.collectIsDraggedAsState()

        LaunchedEffect(dragged) {
            if (!dragged) return@LaunchedEffect
            follow.touchedAt = System.currentTimeMillis()
            follow.restsAt = -1
            // The lines still on their way line up under the finger.
            for (glide in glides) if (glide.releasedAt == 0L) glide.releasedAt = now
        }
        LaunchedEffect(current, lines, viewport) {
            if (!isTimed || current !in lines.indices) return@LaunchedEffect
            // Not away from a finger, nor right after it let go.
            if (follow.restsAt >= 0 || !follow.hasShown || System.currentTimeMillis() - follow.touchedAt > 3_000) {
                // The rows' places are known once they're laid out.
                if (heights[current] == 0f) withFrameNanos {}
                val target = (tops[current] + heights[current] * ANCHOR).roundToInt()
                val from = scroll.value
                val moved = System.nanoTime()
                val isRapid = moved - follow.movedAt < Glide.MIN_INTERVAL
                val followed = follow.restsAt == from
                scroll.scrollTo(target)
                val distance = scroll.value - from
                if (follow.hasShown && distance != 0) {
                    glides += Glide(distance.toFloat(), current, lines.size, inTurn = followed && !isRapid && abs(distance) <= viewport * 0.6f)
                }
                follow.restsAt = scroll.value
                follow.movedAt = moved
                follow.hasShown = true
            }
        }
        val isMoving = glides.isNotEmpty()
        LaunchedEffect(isMoving, glides) {
            while (glides.isNotEmpty()) withFrameNanos { time ->
                for (glide in glides) if (glide.startedAt == 0L) glide.startedAt = time
                now = time
                glides.removeAll { it.isOver(time) }
            }
        }

        Column(
            Modifier.fillMaxSize().fadingEdges().verticalScroll(scroll).fillMaxWidth()
                .then(if (isTimed) Modifier.padding(top = maxHeight * ANCHOR, bottom = maxHeight * (1 - ANCHOR)) else Modifier.padding(vertical = 24.dp)),
            verticalArrangement = Arrangement.spacedBy(20.dp),
        ) {
            lines.forEachIndexed { index, line ->
                LyricRow(
                    line, distance = if (isTimed) min(abs(index - current), MAX_DISTANCE) else null,
                    lag = { glides.sumOf { it.lag(index, now).toDouble() }.toFloat() },
                    onPick = line.timeMs?.let { time -> { follow.touchedAt = 0; follow.restsAt = scroll.value; onPick(time) } },
                    modifier = Modifier.onPlaced { tops[index] = it.positionInParent().y; heights[index] = it.size.height.toFloat() },
                )
            }
        }
    }
}

private class Follow {
    /** Where the scroll was last brought, or -1 once a finger has moved it. */
    var restsAt = -1
    var movedAt = 0L
    var touchedAt = 0L
    var hasShown = false
}

/** Lines further than this from the one being sung all look the same. */
private const val MAX_DISTANCE = 3
private val DIMMED = floatArrayOf(1f, 0.46f, 0.32f, 0.22f)
private val LINE = TextStyle(fontSize = 25.sp, lineHeight = 33.sp, fontWeight = FontWeight.Bold)
/** A faint glow lifts the line off the cover's colours. */
private val SUNG = LINE.copy(shadow = Shadow(Color.White.copy(alpha = 0.32f), Offset.Zero, 24f))

@Composable
private fun LyricRow(line: LyricLine, distance: Int?, lag: () -> Float, onPick: (() -> Unit)?, modifier: Modifier) {
    val brightness = remember { Animatable(distance?.let { DIMMED[it] } ?: 0.8f) }
    val fullness = remember { Animatable(if (distance == null || distance == 0) 1f else 0.95f) }
    LaunchedEffect(distance) {
        // Lines further off change a touch later, so that it ripples out.
        if (distance != null) delay(distance * 40L)
        launch { brightness.animateTo(distance?.let { DIMMED[it] } ?: 0.8f, swiftSpring(0.45f, 0.82f)) }
        fullness.animateTo(if (distance == null || distance == 0) 1f else 0.95f, swiftSpring(0.45f, 0.82f))
    }
    val tap = rememberTap()
    Text(
        line.text, color = Color.White, style = if (distance == 0) SUNG else LINE,
        modifier = modifier.fillMaxWidth()
            .graphicsLayer {
                translationY = lag()
                alpha = brightness.value.coerceIn(0f, 1f)
                scaleX = fullness.value
                scaleY = fullness.value
                transformOrigin = TransformOrigin(0f, 0.5f)
            }
            .clickable(interactionSource = null, indication = null, enabled = onPick != null) { tap(); onPick?.invoke() },
    )
}

/** The lyrics fade out toward the top and the bottom instead of being cut. */
private fun Modifier.fadingEdges(): Modifier = graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }.drawWithContent {
    drawContent()
    drawRect(Brush.verticalGradient(0f to Color.Transparent, 0.08f to Color.Black, 0.9f to Color.Black, 1f to Color.Transparent), blendMode = BlendMode.DstIn)
}

/**
 * One move of the lyrics by [distance] to the line [target]. Every line runs the same spring; those past
 * the line just left each start a step later than the one before.
 */
private class Glide(private val distance: Float, private val target: Int, count: Int, private val inTurn: Boolean) {
    var startedAt = 0L
    var releasedAt = 0L

    private val lastDelay = if (inTurn) STAGGER * (if (distance > 0) count - target else target + 1).coerceIn(0, MAX_STEPS) else 0.0
    /** Until every line is within half a pixel of its place. */
    private val length = lastDelay + ln((abs(distance) * (1 + DECAY / RINGING) / 0.5).coerceAtLeast(1.0)) / DECAY + 0.05

    fun isOver(time: Long): Boolean =
        seconds(startedAt, time) > length || (releasedAt != 0L && seconds(releasedAt, time) > RELEASE)

    /** How far from its place the line is still drawn. */
    fun lag(line: Int, time: Long): Float {
        val steps = if (!inTurn) 0 else if (distance > 0) line - target + 1 else target + 1 - line
        val elapsed = if (startedAt == 0L) 0.0 else seconds(startedAt, time) - STAGGER * steps.coerceIn(0, MAX_STEPS)
        val held = if (releasedAt == 0L) 1f else 1 - smoothStep((seconds(releasedAt, time) / RELEASE).toFloat())
        return distance * (1 - progress(elapsed)).toFloat() * held
    }

    companion object {
        const val MIN_INTERVAL = 300_000_000L
        private const val STAGGER = 0.055
        private const val MAX_STEPS = 9
        private const val RELEASE = 0.25
        private const val DAMPING = 0.78
        private const val OMEGA = 2 * PI / 0.6
        private const val DECAY = DAMPING * OMEGA
        private val RINGING = OMEGA * sqrt(1 - DAMPING * DAMPING)

        private fun seconds(from: Long, to: Long): Double = (to - from) / 1e9

        /** How far along the spring is, that long after setting off from rest. */
        private fun progress(time: Double): Double =
            if (time <= 0) 0.0 else 1 - exp(-DECAY * time) * (cos(RINGING * time) + DECAY / RINGING * sin(RINGING * time))
    }
}
