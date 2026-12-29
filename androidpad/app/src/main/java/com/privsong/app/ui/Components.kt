package com.privsong.app.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.PlaylistAdd
import androidx.compose.material.icons.automirrored.rounded.PlaylistPlay
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.rounded.MoreVert
import androidx.compose.material.icons.rounded.MusicNote
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Shuffle
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.material3.ripple
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.draw.alpha
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import coil.compose.AsyncImage
import coil.transform.CircleCropTransformation
import coil.transform.RoundedCornersTransformation
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.foundation.Image
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.painter.Painter
import androidx.compose.ui.graphics.vector.rememberVectorPainter
import coil.request.ImageRequest
import com.privsong.app.data.AudioItem
import com.privsong.app.data.LibraryRepository
import com.privsong.app.data.clockText
import kotlinx.coroutines.launch

/**
 * Cover art with a placeholder note while it loads or when there is none.
 *
 * Tuned for the Tmall Genie's weak CPU and GPU: a plain AsyncImage with painter placeholders
 * (SubcomposeAsyncImage composed a sub-tree per cover), decoded at the size it's shown at, with
 * the rounded corners baked into the bitmap once instead of a clipping layer drawn every frame.
 */
@Composable
fun Artwork(
    url: String?,
    modifier: Modifier = Modifier,
    shape: Shape = RoundedCornerShape(8.dp),
    placeholderIcon: ImageVector = Icons.Rounded.MusicNote,
    @Suppress("UNUSED_PARAMETER") sizePx: Int = 0,
) {
    val tint = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.6f)
    val vector = rememberVectorPainter(placeholderIcon)
    val placeholder = remember(vector, tint) { CenteredIconPainter(vector, tint) }
    val context = LocalContext.current
    val density = LocalDensity.current
    val request = remember(url, shape, density) {
        url?.let {
            // The shape's corner radius in pixels; a circle reports half its size.
            val probe = 1000f
            val radius = (shape.createOutline(Size(probe, probe), LayoutDirection.Ltr, density) as? Outline.Rounded)
                ?.roundRect?.topLeftCornerRadius?.x ?: 0f
            val corners = when {
                radius >= probe / 2 - 1 -> CircleCropTransformation()
                radius > 0f -> RoundedCornersTransformation(radius)
                else -> null
            }
            ImageRequest.Builder(context).data(it).apply { corners?.let { t -> transformations(t) } }.build()
        }
    }
    Box(modifier.background(MaterialTheme.colorScheme.surfaceVariant, shape)) {
        if (request == null) {
            Image(placeholder, null, Modifier.fillMaxSize())
        } else {
            AsyncImage(
                model = request,
                contentDescription = null,
                contentScale = ContentScale.Crop,
                placeholder = placeholder,
                error = placeholder,
                modifier = Modifier.fillMaxSize(),
            )
        }
    }
}

/** A vector icon drawn at 40% of the space, centered: the placeholder behind a cover. */
private class CenteredIconPainter(private val icon: Painter, tint: Color) : Painter() {
    private val filter = ColorFilter.tint(tint)
    override val intrinsicSize: Size get() = Size.Unspecified
    override fun DrawScope.onDraw() {
        val side = minOf(size.width, size.height) * 0.4f
        translate((size.width - side) / 2, (size.height - side) / 2) {
            with(icon) { draw(Size(side, side), colorFilter = filter) }
        }
    }
}

@Composable
fun SectionHeader(title: String, modifier: Modifier = Modifier, action: String? = null, onAction: (() -> Unit)? = null) {
    Row(modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, style = MaterialTheme.typography.titleLarge, modifier = Modifier.weight(1f))
        if (action != null && onAction != null) {
            Text(action, color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.bodyMedium,
                modifier = Modifier.clip(RoundedCornerShape(6.dp)).clickable(onClick = onAction).padding(8.dp))
        }
    }
}

/**
 * Pixels card covers are fetched and decoded at: a 150 dp card is 150 px at the Tmall Genie's
 * 160 dpi, and still sharp at 240 dpi.
 */
const val CARD_IMAGE_PX = 240

/** Narrower than this is a phone held upright: the tab bar sits at the bottom and rows drop what doesn't fit. */
const val PHONE_WIDTH_DP = 600

/** A square card in a horizontal shelf or grid: artwork over one or two lines of text. */
@Composable
fun MediaCard(
    title: String,
    subtitle: String?,
    imageUrl: String?,
    modifier: Modifier = Modifier,
    width: Dp? = 150.dp,
    circle: Boolean = false,
    placeholderIcon: ImageVector = Icons.Rounded.MusicNote,
    onClick: () -> Unit,
) {
    Column(
        (if (width != null) modifier.width(width) else modifier)
            .cardClickable(onClick)
            .padding(6.dp)
    ) {
        Artwork(imageUrl, Modifier.fillMaxWidth().aspectRatio(1f),
            shape = if (circle) CircleShape else RoundedCornerShape(8.dp), placeholderIcon = placeholderIcon,
            sizePx = CARD_IMAGE_PX)
        Spacer(Modifier.height(6.dp))
        Text(title, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium,
            maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (!subtitle.isNullOrEmpty()) {
            Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

/** NetEase hearts: the account's liked IDs with the likes made here applied. */
data class NeteaseLikes(val ids: Set<String>? = null, val changes: Map<String, Boolean> = emptyMap()) {
    fun isLiked(song: AudioItem): Boolean {
        val id = song.netease?.songId ?: return false
        return changes[id] ?: ids?.contains(id) ?: false
    }
}

val LocalNeteaseLikes = staticCompositionLocalOf { NeteaseLikes() }

/**
 * Library hearts as they are now, for pages whose songs were loaded before one changed. A new object
 * for each [revision] makes every heart on screen read again.
 */
class LibraryFavorites(private val repo: LibraryRepository?, @Suppress("unused") private val revision: Int) {
    fun isFavorite(song: AudioItem): Boolean = repo?.isFavorite(song) ?: song.isFavorite
}

val LocalLibraryFavorites = compositionLocalOf { LibraryFavorites(null, 0) }

/** Library favorite or NetEase heart, whichever the song has. */
@Composable
fun AudioItem.isLiked(): Boolean =
    if (netease != null) LocalNeteaseLikes.current.isLiked(this) else LocalLibraryFavorites.current.isFavorite(this)

/** What a song row's menu can do; kept in one place so every list offers the same actions. */
class SongActions(
    val play: (List<AudioItem>, Int) -> Unit,
    val playNext: (AudioItem) -> Unit,
    val addToQueue: (AudioItem) -> Unit,
    val setFavorite: suspend (AudioItem, Boolean) -> Unit,
    val imageUrl: (AudioItem) -> String?,
    val addToPlaylist: ((AudioItem) -> Unit)? = null,
)

@Composable
fun SongRow(
    song: AudioItem,
    actions: SongActions,
    isCurrent: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    trackNumber: Int? = null,
    showArtwork: Boolean = true,
    /** False greys the row out and ignores taps (NetEase VIP songs with nothing to play, songs whose file is gone). */
    enabled: Boolean = !song.isMissing,
    /** A small tag after the title, e.g. 「资料库」 for a library song standing in for a NetEase one. */
    badge: String? = null,
    subtitle: String = song.subtitle,
) {
    var menuOpen by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val liked = song.isLiked()
    Row(
        // alpha() is a graphics layer, so only the rows that need it get one.
        modifier.fillMaxWidth().then(if (enabled) Modifier else Modifier.alpha(0.4f)).clickable(enabled = enabled, onClick = onClick)
            .padding(horizontal = 24.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        val motion = LocalMotion.current
        if (trackNumber != null && motion && isCurrent) {
            Box(Modifier.width(32.dp)) { PlayingBars(MaterialTheme.colorScheme.primary) }
        } else if (trackNumber != null) {
            Text("$trackNumber", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.width(32.dp))
        }
        if (showArtwork) {
            Box {
                Artwork(actions.imageUrl(song), Modifier.size(44.dp), shape = RoundedCornerShape(6.dp), sizePx = 120)
                if (motion && isCurrent) PlayingMarker(Modifier.matchParentSize().clip(RoundedCornerShape(6.dp)))
            }
            Spacer(Modifier.width(12.dp))
        }
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(song.name, style = MaterialTheme.typography.bodyLarge, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    color = if (isCurrent) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
                    fontWeight = if (isCurrent) FontWeight.SemiBold else FontWeight.Normal,
                    modifier = Modifier.weight(1f, fill = false))
                if (badge != null) {
                    Spacer(Modifier.width(6.dp))
                    TagChip(badge)
                }
            }
            Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (liked) {
            Icon(Icons.Rounded.Favorite, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(16.dp))
            Spacer(Modifier.width(8.dp))
        }
        // Time and quality tag in one paragraph: one text layout per row instead of two.
        val dim = MaterialTheme.colorScheme.onSurfaceVariant
        val small = MaterialTheme.typography.labelSmall
        val trailing = remember(song, dim) {
            buildAnnotatedString {
                append(song.durationMs.clockText())
                val tags = if (song.isMissing) listOf("文件不可用") else song.infoTags
                if (tags.isNotEmpty()) {
                    append('\n')
                    withStyle(SpanStyle(fontSize = small.fontSize, fontWeight = small.fontWeight, color = dim.copy(alpha = 0.7f))) {
                        append(tags.joinToString(" · "))
                    }
                }
            }
        }
        Text(trailing, style = MaterialTheme.typography.bodySmall, color = dim, textAlign = TextAlign.End)
        // A plain clickable icon rather than an IconButton, and the menu only exists while open:
        // both are composed for every row that scrolls into view.
        Box(
            Modifier.size(40.dp).clickable(
                interactionSource = null,
                indication = ripple(bounded = false, radius = 20.dp),
                onClick = { menuOpen = true },
            ),
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.Rounded.MoreVert, "更多")
            if (menuOpen) DropdownMenu(expanded = true, onDismissRequest = { menuOpen = false }) {
                if (!song.isMissing) {
                    DropdownMenuItem(text = { Text("下一首播放") }, leadingIcon = { Icon(Icons.AutoMirrored.Rounded.PlaylistPlay, null) },
                        onClick = { menuOpen = false; actions.playNext(song) })
                    DropdownMenuItem(text = { Text("加入播放队列") }, leadingIcon = { Icon(Icons.AutoMirrored.Rounded.PlaylistAdd, null) },
                        onClick = { menuOpen = false; actions.addToQueue(song) })
                }
                if (song.netease == null && !song.isAudiobookAudio && !song.isMissing) {
                    actions.addToPlaylist?.let { add ->
                        DropdownMenuItem(text = { Text("加入歌单") }, leadingIcon = { Icon(Icons.AutoMirrored.Rounded.PlaylistAdd, null) },
                            onClick = { menuOpen = false; add(song) })
                    }
                }
                DropdownMenuItem(
                    text = { Text(if (liked) "取消喜欢" else "喜欢") },
                    leadingIcon = { Icon(if (liked) Icons.Rounded.FavoriteBorder else Icons.Rounded.Favorite, null) },
                    onClick = {
                        menuOpen = false
                        scope.launch { runCatching { actions.setFavorite(song, !liked) } }
                    },
                )
            }
        }
    }
}

/** A small outlined tag such as 「资料库」 or 「试听」. */
@Composable
fun TagChip(text: String, color: Color = MaterialTheme.colorScheme.primary) {
    Text(
        text,
        style = MaterialTheme.typography.labelSmall,
        color = color,
        modifier = Modifier
            .border(androidx.compose.foundation.BorderStroke(1.dp, color.copy(alpha = 0.7f)), RoundedCornerShape(4.dp))
            .padding(horizontal = 4.dp, vertical = 1.dp),
    )
}

@Composable
fun PlayShuffleButtons(onPlay: () -> Unit, onShuffle: () -> Unit, modifier: Modifier = Modifier, compact: Boolean = false) {
    if (compact) {
        Row(modifier) {
            IconButton(onClick = onPlay) { Icon(Icons.Rounded.PlayArrow, "播放", tint = MaterialTheme.colorScheme.primary) }
            IconButton(onClick = onShuffle) { Icon(Icons.Rounded.Shuffle, "随机播放", tint = MaterialTheme.colorScheme.primary) }
        }
        return
    }
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Button(onClick = onPlay, colors = ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.primary)) {
            Icon(Icons.Rounded.PlayArrow, null); Spacer(Modifier.width(6.dp)); Text("播放")
        }
        FilledTonalButton(onClick = onShuffle) {
            Icon(Icons.Rounded.Shuffle, null); Spacer(Modifier.width(6.dp)); Text("随机播放")
        }
    }
}

@Composable
fun EmptyState(message: String, modifier: Modifier = Modifier) {
    Box(modifier.fillMaxSize().padding(32.dp), contentAlignment = Alignment.Center) {
        Text(message, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyLarge)
    }
}
