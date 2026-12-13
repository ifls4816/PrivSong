package com.privsong.app.ui

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.text.TextUtils
import android.view.ContextThemeWrapper
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import android.widget.AbsListView
import android.widget.BaseAdapter
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.PopupMenu
import android.widget.TextView
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.viewinterop.AndroidView
import coil.load
import coil.request.Disposable
import com.privsong.app.data.EmbyAudioItem
import com.privsong.app.data.clockText
import com.privsong.app.netease.NeteaseSongList
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

/** The CC's CPU can reuse an entire native row while flinging, including its text and cover views. */
@Composable
internal fun NeteaseTrackList(list: NeteaseSongList, currentId: String?, nav: AppNav, modifier: Modifier) {
    val colors = MaterialTheme.colorScheme
    val palette = TrackPalette(
        colors.onSurface.toArgb(), colors.onSurfaceVariant.toArgb(), colors.primary.toArgb(),
        colors.surfaceVariant.toArgb(), colors.surface.luminance() < 0.5f,
    )
    val likes = LocalNeteaseLikes.current
    val scope = rememberCoroutineScope()
    val first = rememberSaveable { mutableIntStateOf(0) }
    val offset = rememberSaveable { mutableIntStateOf(0) }
    val onFavorite: (EmbyAudioItem, Boolean) -> Unit = { song, liked ->
        scope.launch {
            try { nav.actions.setFavorite(song, liked) }
            catch (e: CancellationException) { throw e }
            catch (_: Exception) { /* The store restores the previous favorite on failure. */ }
        }
    }
    AndroidView(
        modifier = modifier.clipToBounds(),
        factory = { context ->
            ListView(context).apply {
                divider = null
                selector = ColorDrawable(Color.TRANSPARENT)
                outlineProvider = ViewOutlineProvider.BOUNDS
                clipToOutline = true
                setItemsCanFocus(true)
                setPadding(0, 0, 0, context.dp(12))
                adapter = NeteaseTrackAdapter(context).also {
                    it.update(list, currentId, likes, palette, nav, onFavorite)
                }
                setSelectionFromTop(first.intValue.coerceIn(0, list.songs.lastIndex), offset.intValue)
                setOnScrollListener(object : AbsListView.OnScrollListener {
                    override fun onScrollStateChanged(view: AbsListView, scrollState: Int) {
                        if (scrollState == AbsListView.OnScrollListener.SCROLL_STATE_IDLE) {
                            first.intValue = view.firstVisiblePosition
                            offset.intValue = view.getChildAt(0)?.top ?: 0
                        }
                    }
                    override fun onScroll(view: AbsListView, firstItem: Int, visible: Int, total: Int) = Unit
                })
            }
        },
        update = { view ->
            (view.adapter as NeteaseTrackAdapter).update(list, currentId, likes, palette, nav, onFavorite)
        },
    )
}

private data class TrackPalette(val text: Int, val detail: Int, val accent: Int, val placeholder: Int, val dark: Boolean)

private class NeteaseTrackAdapter(private val context: Context) : BaseAdapter() {
    private var list = NeteaseSongList(emptyList())
    private var currentId: String? = null
    private var likes = NeteaseLikes()
    private lateinit var colors: TrackPalette
    private lateinit var nav: AppNav
    private lateinit var favorite: (EmbyAudioItem, Boolean) -> Unit

    fun update(list: NeteaseSongList, currentId: String?, likes: NeteaseLikes, colors: TrackPalette, nav: AppNav,
               favorite: (EmbyAudioItem, Boolean) -> Unit) {
        val changed = !this::colors.isInitialized || this.list !== list || this.currentId != currentId ||
            this.likes != likes || this.colors != colors
        this.list = list
        this.currentId = currentId
        this.likes = likes
        this.colors = colors
        this.nav = nav
        this.favorite = favorite
        if (changed) notifyDataSetChanged()
    }

    override fun getCount() = list.songs.size
    override fun getItem(position: Int) = list.songs[position]
    override fun getItemId(position: Int) = getItem(position).id.fold(0L) { id, char -> 31 * id + char.code }
    override fun hasStableIds() = true

    override fun getView(position: Int, convertView: View?, parent: ViewGroup): View {
        val row = convertView as? TrackRow ?: TrackRow(context, ::play, ::openMenu)
        val song = getItem(position)
        row.bind(song, song.id !in list.unavailableIds, song.id == currentId, song.id in list.libraryIds,
            isLiked(song), colors, nav.repo.imageUrl(song, context.dp(44)))
        return row
    }

    private fun play(song: EmbyAudioItem) {
        val playable = list.playableSongs
        val index = playable.indexOfFirst { it.id == song.id }
        if (index >= 0) nav.player.play(playable, index)
    }

    private fun isLiked(song: EmbyAudioItem) = if (song.netease == null) song.isFavorite else likes.isLiked(song)

    private fun openMenu(anchor: View, song: EmbyAudioItem) {
        val theme = if (colors.dark) android.R.style.Theme_Material else android.R.style.Theme_Material_Light
        val popup = PopupMenu(ContextThemeWrapper(context, theme), anchor)
        val liked = isLiked(song)
        popup.menu.add("下一首播放").setOnMenuItemClickListener { nav.actions.playNext(song); true }
        popup.menu.add("加入播放队列").setOnMenuItemClickListener { nav.actions.addToQueue(song); true }
        if (song.netease == null && !song.isAudiobookAudio) nav.actions.addToPlaylist?.let { add ->
            popup.menu.add("加入歌单").setOnMenuItemClickListener { add(song); true }
        }
        popup.menu.add(if (liked) "取消喜欢" else "喜欢").setOnMenuItemClickListener { favorite(song, !liked); true }
        popup.show()
    }
}

private class TrackRow(context: Context, play: (EmbyAudioItem) -> Unit, openMenu: (View, EmbyAudioItem) -> Unit) : LinearLayout(context) {
    private val coverSize = context.dp(44)
    private val coverShape = GradientDrawable().apply { cornerRadius = context.dp(6).toFloat() }
    private val cover = ImageView(context).apply {
        scaleType = ImageView.ScaleType.CENTER_CROP
        background = coverShape
        clipToOutline = true
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }
    private val title = label(16f)
    private val artist = label(12f)
    private val badge = label(11f).apply { text = "EMBY" }
    private val heart = label(16f).apply {
        gravity = Gravity.CENTER
        text = "♥"
        contentDescription = "已喜欢"
    }
    private val time = label(12f).apply { maxLines = 2; gravity = Gravity.END or Gravity.CENTER_VERTICAL }
    private val more = label(22f).apply { text = "⋮"; gravity = Gravity.CENTER }
    private var item: EmbyAudioItem? = null
    private var coverUrl: String? = null
    private var artwork: Disposable? = null

    init {
        orientation = HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        layoutParams = AbsListView.LayoutParams(LayoutParams.MATCH_PARENT, context.dp(56))
        setPadding(context.dp(24), 0, context.dp(20), 0)
        background = touchFeedback()
        setOnClickListener { item?.let(play) }
        addView(cover, LayoutParams(coverSize, coverSize).apply { marginEnd = context.dp(12) })
        val info = LinearLayout(context).apply { orientation = VERTICAL }
        val heading = LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            addView(title, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
            addView(badge, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply { marginStart = context.dp(4) })
        }
        info.addView(heading)
        info.addView(artist)
        addView(info, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f).apply { marginEnd = context.dp(8) })
        addView(heart, LayoutParams(context.dp(26), LayoutParams.MATCH_PARENT))
        addView(time, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
        more.background = touchFeedback()
        more.setOnClickListener { anchor -> item?.let { openMenu(anchor, it) } }
        addView(more, LayoutParams(context.dp(44), LayoutParams.MATCH_PARENT))
    }

    fun bind(song: EmbyAudioItem, available: Boolean, current: Boolean, fromLibrary: Boolean,
             liked: Boolean, palette: TrackPalette, url: String?) {
        if (item !== song) {
            item = song
            title.text = song.name
            artist.text = song.subtitle
            val tags = song.infoTags
            time.text = if (tags.isEmpty()) song.durationMs.clockText()
                else "${song.durationMs.clockText()}\n${tags.joinToString(" · ")}"
            more.contentDescription = "更多：${song.name}"
        }
        isEnabled = available
        more.isEnabled = available
        alpha = if (available) 1f else 0.45f
        title.setTypeface(null, if (current) Typeface.BOLD else Typeface.NORMAL)
        title.setTextColor(if (current) palette.accent else palette.text)
        artist.setTextColor(palette.detail)
        time.setTextColor(palette.detail)
        more.setTextColor(palette.text)
        coverShape.setColor(palette.placeholder)
        badge.setTextColor(palette.accent)
        badge.visibility = if (fromLibrary) View.VISIBLE else View.GONE
        heart.setTextColor(palette.accent)
        heart.visibility = if (liked) View.VISIBLE else View.GONE
        if (coverUrl != url) {
            coverUrl = url
            artwork?.dispose()
            cover.setImageDrawable(null)
            artwork = url?.let { cover.load(it) { size(coverSize); crossfade(false) } }
        }
    }

    private fun label(size: Float) = TextView(context).apply {
        textSize = size
        includeFontPadding = false
        maxLines = 1
        ellipsize = TextUtils.TruncateAt.END
    }

    private fun touchFeedback() = RippleDrawable(
        ColorStateList.valueOf(0x20878787), null, ColorDrawable(Color.WHITE),
    )
}

private fun Context.dp(value: Int) = (value * resources.displayMetrics.density).roundToInt()
