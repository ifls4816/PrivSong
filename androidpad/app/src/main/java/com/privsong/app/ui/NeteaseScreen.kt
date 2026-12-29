package com.privsong.app.ui

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CalendarToday
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.QrCode2
import androidx.compose.material.icons.rounded.Radar
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.AlertDialog
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.common.BitMatrix
import com.google.zxing.qrcode.QRCodeWriter
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import com.privsong.app.netease.NeteaseSongList
import com.privsong.app.netease.NeteaseSource
import com.privsong.app.netease.NeteaseStore
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import java.io.IOException
import java.time.LocalTime
import java.time.ZoneId

@Composable
fun NeteaseScreen(nav: AppNav) {
    val signedIn by nav.netease.isSignedIn.collectAsStateWithLifecycle()
    val notice by nav.netease.loginNotice.collectAsStateWithLifecycle()
    if (LocalMotion.current) Crossfade(signedIn, animationSpec = tween(300), label = "netease") { if (it) NeteaseHome(nav) else NeteaseLogin(nav.netease) }
    else if (signedIn) NeteaseHome(nav) else NeteaseLogin(nav.netease)
    notice?.let { message ->
        AlertDialog(
            onDismissRequest = nav.netease::dismissLoginNotice,
            title = { Text("云音乐登录提示") },
            text = { Text(message) },
            confirmButton = { TextButton(onClick = {
                if (signedIn) nav.netease.signOut() else nav.netease.dismissLoginNotice()
            }) { Text("重新登录") } },
            dismissButton = { TextButton(onClick = nav.netease::dismissLoginNotice) { Text("稍后") } },
        )
    }
}

// ---- Signed in ----

@Composable
private fun NeteaseHome(nav: AppNav) {
    val store = nav.netease
    val profile by store.profile.collectAsStateWithLifecycle()
    val sources by store.sources.collectAsStateWithLifecycle()
    val likesList by store.likesList.collectAsStateWithLifecycle()
    var selected by rememberSaveable { mutableStateOf(NeteaseSource.DAILY) }
    val sourceScroll = rememberSaveableStateHolder()

    LaunchedEffect(Unit) {
        store.loadAllIfNeeded()
        if (store.state(NeteaseSource.LIKES).hasLoaded) store.loadProfile()
    }

    val daily = sources[NeteaseSource.DAILY]?.songs.orEmpty()
    val radar = sources[NeteaseSource.RADAR]?.songs.orEmpty()
    val lists = remember(daily, radar, likesList) {
        mapOf(NeteaseSource.DAILY to NeteaseSongList(daily), NeteaseSource.RADAR to NeteaseSongList(radar), NeteaseSource.LIKES to likesList)
    }

    BoxWithConstraints(Modifier.fillMaxSize()) {
        val wide = maxWidth >= 720.dp
        val state = sources[selected] ?: NeteaseStore.SourceState()
        val list = lists.getValue(selected)
        val header: @Composable () -> Unit = {
            Row(Modifier.fillMaxWidth().padding(start = 24.dp, end = 12.dp, top = 12.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("云音乐", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
                    Text("${greeting()}，${profile?.nickname ?: "云音乐用户"}", style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                IconButton(onClick = store::refreshAll) { Icon(Icons.Rounded.Refresh, "刷新") }
            }
        }

        if (wide) {
            Row(Modifier.fillMaxSize()) {
                Column(Modifier.width(280.dp).fillMaxHeight().verticalScroll(rememberScrollState())) {
                    header()
                    Spacer(Modifier.height(8.dp))
                    NeteaseSource.entries.forEach { source ->
                        SourceCard(source, lists.getValue(source), sources[source], selected == source, nav) { selected = source }
                    }
                }
                sourceScroll.SaveableStateProvider(selected.name) {
                    SourceList(selected, state, list, nav, Modifier.weight(1f))
                }
            }
        } else {
            Column(Modifier.fillMaxSize()) {
                header()
                Row(Modifier.padding(horizontal = 20.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    NeteaseSource.entries.forEach { source ->
                        FilterChip(selected = selected == source, onClick = { selected = source }, label = { Text(source.title) })
                    }
                }
                // Towards the chip that was picked.
                if (LocalMotion.current) AnimatedContent(
                    selected, Modifier.weight(1f), label = "source",
                    transitionSpec = {
                        val way = if (targetState > initialState) 1 else -1
                        (slideInHorizontally(swiftSpring(0.35f)) { way * it / 6 } + fadeIn(tween(200))) togetherWith fadeOut(tween(110))
                    },
                ) { source ->
                    sourceScroll.SaveableStateProvider(source.name) {
                        SourceList(source, sources[source] ?: NeteaseStore.SourceState(), lists.getValue(source), nav, Modifier.fillMaxSize())
                    }
                }
                else sourceScroll.SaveableStateProvider(selected.name) {
                    SourceList(selected, state, list, nav, Modifier.weight(1f))
                }
            }
        }
    }
}

private fun sourceIcon(source: NeteaseSource): ImageVector = when (source) {
    NeteaseSource.DAILY -> Icons.Rounded.CalendarToday
    NeteaseSource.RADAR -> Icons.Rounded.Radar
    NeteaseSource.LIKES -> Icons.Rounded.Favorite
}

private fun sourceSubtitle(source: NeteaseSource, count: Int): String = when (source) {
    NeteaseSource.DAILY -> "$count 首 · 每天 6:00 更新"
    NeteaseSource.RADAR -> "$count 首 · 按你的口味推荐"
    NeteaseSource.LIKES -> "$count 首"
}

@Composable
private fun SourceCard(
    source: NeteaseSource,
    list: NeteaseSongList,
    state: NeteaseStore.SourceState?,
    selected: Boolean,
    nav: AppNav,
    onClick: () -> Unit,
) {
    val bg = if (selected) MaterialTheme.colorScheme.primary.copy(alpha = 0.14f) else Color.Transparent
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 3.dp).clip(RoundedCornerShape(12.dp))
            .background(bg).clickable(onClick = onClick).padding(10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Artwork(nav.repo.imageUrl(list.songs.firstOrNull(), 160), Modifier.size(56.dp), placeholderIcon = sourceIcon(source), sizePx = 160)
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(source.title, style = MaterialTheme.typography.titleMedium,
                color = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface)
            val sub = when {
                state?.isLoading == true && list.songs.isEmpty() -> "正在加载…"
                state?.error != null && list.songs.isEmpty() -> "加载失败"
                else -> sourceSubtitle(source, list.songs.size)
            }
            Text(sub, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
        }
    }
}

@Composable
private fun SourceList(
    source: NeteaseSource,
    state: NeteaseStore.SourceState,
    list: NeteaseSongList,
    nav: AppNav,
    modifier: Modifier,
) {
    val currentId by remember(nav.player) { nav.player.state.map { it.current?.id }.distinctUntilChanged() }
        .collectAsStateWithLifecycle(initialValue = nav.player.state.value.current?.id)
    Column(modifier.fillMaxHeight()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(source.title, style = MaterialTheme.typography.titleLarge)
                Text(sourceSubtitle(source, list.songs.size), style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (state.isLoading && list.songs.isNotEmpty()) {
                CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                Spacer(Modifier.width(12.dp))
            }
            if (list.playableSongs.isNotEmpty()) {
                PlayShuffleButtons(
                    onPlay = { nav.player.play(list.playableSongs, 0) },
                    onShuffle = { nav.player.play(list.playableSongs, shuffle = true) },
                )
            }
        }
        when {
            list.songs.isEmpty() && (state.isLoading || !state.hasLoaded && state.error == null) ->
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
            list.songs.isEmpty() && state.error != null -> Column(
                Modifier.fillMaxSize().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.Center,
            ) {
                Text(state.error, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
                Spacer(Modifier.height(12.dp))
                OutlinedButton(onClick = { nav.netease.refresh(source) }) { Text("重新加载") }
            }
            list.songs.isEmpty() ->
                EmptyState(if (source == NeteaseSource.LIKES) "还没有红心歌曲。" else "云音乐这次没有返回歌曲。")
            else -> NeteaseTrackList(list, currentId, nav, Modifier.weight(1f).fillMaxWidth())
        }
    }
}

private fun greeting(): String {
    val hour = LocalTime.now(ZoneId.systemDefault()).hour
    return when (hour) {
        in 5..10 -> "早上好"
        in 11..12 -> "中午好"
        in 13..17 -> "下午好"
        else -> "晚上好"
    }
}

// ---- QR login ----

@Composable
private fun NeteaseLogin(store: NeteaseStore) {
    var code by remember { mutableStateOf<NeteaseStore.LoginQrCode?>(null) }
    var status by remember { mutableStateOf<NeteaseStore.LoginStatus?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var note by remember { mutableStateOf<String?>(null) }
    var attempt by remember { mutableIntStateOf(0) }

    // A fresh code each attempt, polled every 2 s until it's confirmed or expires.
    LaunchedEffect(attempt) {
        code = null; status = null; error = null; note = null
        try {
            val c = store.createLoginQrCode()
            code = c
            status = NeteaseStore.LoginStatus.WaitingForScan
            while (true) {
                delay(2_000)
                try {
                    val s = store.checkLoginQrCode(c)
                    note = null
                    status = s
                    if (s == NeteaseStore.LoginStatus.Expired || s == NeteaseStore.LoginStatus.SignedIn) break
                } catch (e: IOException) {
                    // The code stays valid through a dropped connection.
                    note = "网络连接中断，正在重试…"
                }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = NeteaseStore.message(e)
        }
    }

    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        Text("登录云音乐", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
        Spacer(Modifier.height(6.dp))
        Text("用手机上的网易云音乐「扫一扫」扫描二维码，登录后这里会显示你的每日推荐、私人雷达和「我喜欢的」。",
            style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
            textAlign = TextAlign.Center, modifier = Modifier.width(420.dp))
        Spacer(Modifier.height(18.dp))
        Box(
            Modifier.size(232.dp).clip(RoundedCornerShape(16.dp)).background(Color.White).padding(16.dp),
            contentAlignment = Alignment.Center,
        ) {
            val c = code
            when {
                c != null && status != NeteaseStore.LoginStatus.Expired -> QrCode(c.url, Modifier.fillMaxSize())
                error == null && status != NeteaseStore.LoginStatus.Expired -> CircularProgressIndicator()
                else -> Icon(Icons.Rounded.QrCode2, null, tint = Color.LightGray, modifier = Modifier.size(120.dp))
            }
        }
        Spacer(Modifier.height(14.dp))
        val message = error ?: when (val s = status) {
            null -> "正在生成二维码"
            NeteaseStore.LoginStatus.WaitingForScan -> "等待扫码"
            is NeteaseStore.LoginStatus.WaitingForConfirmation ->
                (s.nickname?.let { "$it 已扫码" } ?: "已扫码") + "，请在手机上确认登录"
            NeteaseStore.LoginStatus.Expired -> "二维码已过期，请刷新"
            NeteaseStore.LoginStatus.SignedIn -> "登录成功"
        }
        Text(message, style = MaterialTheme.typography.titleMedium,
            color = if (error != null) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurface,
            textAlign = TextAlign.Center, maxLines = 3, overflow = TextOverflow.Ellipsis)
        note?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
        Spacer(Modifier.height(12.dp))
        if (error != null || status == NeteaseStore.LoginStatus.Expired) {
            Button(onClick = { attempt++ }) { Icon(Icons.Rounded.Refresh, null); Spacer(Modifier.width(6.dp)); Text("刷新二维码") }
        } else {
            OutlinedButton(onClick = { attempt++ }) { Text("刷新二维码") }
        }
    }
}

/** The QR code drawn module by module, black on the white box around it. */
@Composable
private fun QrCode(content: String, modifier: Modifier) {
    val matrix: BitMatrix = remember(content) {
        QRCodeWriter().encode(
            content, BarcodeFormat.QR_CODE, 0, 0,
            mapOf(EncodeHintType.ERROR_CORRECTION to ErrorCorrectionLevel.M, EncodeHintType.MARGIN to 0),
        )
    }
    Canvas(modifier) {
        val cell = minOf(size.width / matrix.width, size.height / matrix.height)
        val left = (size.width - cell * matrix.width) / 2
        val top = (size.height - cell * matrix.height) / 2
        for (y in 0 until matrix.height) for (x in 0 until matrix.width) {
            if (matrix[x, y]) {
                drawRect(Color.Black, Offset(left + x * cell, top + y * cell), Size(cell + 0.5f, cell + 0.5f))
            }
        }
    }
}
