package com.privsong.app.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.platform.LocalContext
import android.text.format.Formatter
import kotlinx.coroutines.launch
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.privsong.app.BuildConfig
import com.privsong.app.data.CacheKind
import com.privsong.app.data.PlaybackQuality
import java.text.DateFormat
import java.util.Date

@Composable
fun SettingsScreen(nav: AppNav) {
    val session by nav.repo.session.collectAsStateWithLifecycle()
    val library by nav.repo.library.collectAsStateWithLifecycle()
    val quality by nav.repo.quality.collectAsStateWithLifecycle()
    val dark by nav.repo.darkTheme.collectAsStateWithLifecycle()
    var confirmSignOut by remember { mutableStateOf(false) }
    val neteaseSignedIn by nav.netease.isSignedIn.collectAsStateWithLifecycle()
    val neteaseProfile by nav.netease.profile.collectAsStateWithLifecycle()
    val vipFromEmby by nav.netease.playsVipLikesFromEmby.collectAsStateWithLifecycle()
    var confirmNeteaseSignOut by remember { mutableStateOf(false) }

    LaunchedEffect(neteaseSignedIn) {
        if (neteaseSignedIn && neteaseProfile == null) nav.netease.loadProfile()
    }

    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 24.dp, vertical = 16.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Column(Modifier.widthIn(max = 640.dp).fillMaxWidth()) {
            Text("设置", style = MaterialTheme.typography.headlineMedium,
                modifier = Modifier.fillMaxWidth(), textAlign = TextAlign.Center)
            Group("连接信息") {
                InfoRow("服务器", session?.serverUrl ?: "")
                InfoRow("用户", session?.username ?: "")
                InfoRow("资料库", "${library.songs.size} 首歌曲 · ${library.albums.size} 张专辑 · ${library.snapshot.playlists.size} 个歌单")
                if (library.snapshot.savedAt > 0) {
                    InfoRow("上次刷新", DateFormat.getDateTimeInstance(DateFormat.SHORT, DateFormat.SHORT).format(Date(library.snapshot.savedAt)))
                }
                ActionRow(if (library.isRefreshing) "正在刷新资料库…" else "刷新资料库") { nav.repo.refresh() }
            }
            session?.let { account ->
                val context = LocalContext.current
                val scope = rememberCoroutineScope()
                var sizes by remember(account) { mutableStateOf<Pair<Long, Long>?>(null) }
                var pending by remember(account) { mutableStateOf<CacheKind?>(null) }
                var busy by remember(account) { mutableStateOf(false) }
                var status by remember(account) { mutableStateOf("") }
                fun update(clear: CacheKind? = null) {
                    if (busy) return
                    busy = true
                    scope.launch {
                        try {
                            sizes = nav.repo.manageCache(account, clear)
                            status = if (clear == null) "" else "清理完成"
                        } catch (e: kotlinx.coroutines.CancellationException) {
                            throw e
                        } catch (_: Exception) {
                            status = "缓存操作失败，请重试"
                        } finally { busy = false }
                    }
                }
                LaunchedEffect(account, library.snapshot.savedAt) { update() }
                Group("缓存管理") {
                    for (kind in CacheKind.entries) {
                        val art = kind == CacheKind.ARTWORK
                        val label = if (art) "封面缓存（所有账号）" else "资料库快照（当前账号）"
                        val bytes = if (art) sizes?.first else sizes?.second
                        InfoRow(label, bytes?.let { Formatter.formatFileSize(context, it) } ?: "—")
                        if (!busy && bytes != null && bytes > 0L) {
                            ActionRow(if (art) "清理封面缓存" else "清理资料库快照") { pending = kind }
                        }
                    }
                    ActionRow(if (busy) "处理中…" else "刷新缓存大小") { update() }
                    if (status.isNotEmpty()) Text(status, modifier = Modifier.padding(12.dp))
                }
                pending?.let { kind ->
                    val art = kind == CacheKind.ARTWORK
                    AlertDialog(
                        onDismissRequest = { pending = null },
                        title = { Text(if (art) "清理所有账号的封面缓存？" else "清理当前账号的资料库快照？") },
                        text = { Text("缓存会按需重新下载。登录、队列、播放记录和有声书进度会保留。") },
                        confirmButton = { TextButton(onClick = { pending = null; update(kind) }) { Text("清理") } },
                        dismissButton = { TextButton(onClick = { pending = null }) { Text("取消") } },
                    )
                }
            }
            Group("播放音质") {
                PlaybackQuality.entries.forEach { q ->
                    Row(Modifier.fillMaxWidth().clickable { nav.repo.setQuality(q) }.padding(horizontal = 12.dp, vertical = 2.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        RadioButton(selected = q == quality, onClick = { nav.repo.setQuality(q) })
                        Text(q.title)
                    }
                }
                Text("「无损」直接播放原始文件；本机不支持的格式（如 ALAC）会自动转码为 AAC。新音质从下一首开始生效。",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(12.dp))
            }
            Group("外观") {
                Row(Modifier.fillMaxWidth().clickable { nav.repo.setDarkTheme(!dark) }.padding(horizontal = 16.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    Text("深色模式", modifier = Modifier.weight(1f))
                    Switch(checked = dark, onCheckedChange = nav.repo::setDarkTheme)
                }
            }
            Group("云音乐") {
                if (neteaseSignedIn) {
                    InfoRow("账号", neteaseProfile?.let { "${it.nickname}（ID ${it.userId}）" } ?: "云音乐用户")
                    Row(Modifier.fillMaxWidth().clickable { nav.netease.setPlaysVipLikesFromEmby(!vipFromEmby) }
                        .padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text("VIP 歌曲用 Emby 音源", modifier = Modifier.weight(1f))
                        Switch(checked = vipFromEmby, onCheckedChange = nav.netease::setPlaysVipLikesFromEmby)
                    }
                    Text("「我喜欢的」里的 VIP 歌曲改为播放 Emby 资料库中歌名和歌手相同的歌曲，并标上「EMBY」；资料库里没有的会置灰，不能播放。非 VIP 歌曲不受影响。",
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp))
                    ActionRow("退出云音乐", color = MaterialTheme.colorScheme.error) { confirmNeteaseSignOut = true }
                } else {
                    Text("未登录。在「云音乐」页扫码登录。", color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp))
                }
            }
            Group("账号") {
                ActionRow("断开连接", color = MaterialTheme.colorScheme.error) { confirmSignOut = true }
            }
            Text("私音 Android ${BuildConfig.VERSION_NAME}", style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.fillMaxWidth().padding(top = 16.dp), textAlign = TextAlign.Center)
        }
    }

    if (confirmNeteaseSignOut) {
        AlertDialog(
            onDismissRequest = { confirmNeteaseSignOut = false },
            title = { Text("退出云音乐账号？") },
            text = { Text("会删除本机保存的云音乐登录信息。") },
            confirmButton = {
                TextButton(onClick = { confirmNeteaseSignOut = false; nav.netease.signOut() }) { Text("退出登录") }
            },
            dismissButton = { TextButton(onClick = { confirmNeteaseSignOut = false }) { Text("取消") } },
        )
    }

    if (confirmSignOut) {
        AlertDialog(
            onDismissRequest = { confirmSignOut = false },
            title = { Text("断开连接？") },
            text = { Text("将退出当前 Emby 账号并停止播放。") },
            confirmButton = {
                TextButton(onClick = { confirmSignOut = false; nav.player.stopAndClear(); nav.repo.signOut() }) { Text("断开连接") }
            },
            dismissButton = { TextButton(onClick = { confirmSignOut = false }) { Text("取消") } },
        )
    }
}

@Composable
private fun Group(title: String, content: @Composable () -> Unit) {
    Spacer(Modifier.height(20.dp))
    Text(title, style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(start = 4.dp, bottom = 6.dp))
    Surface(shape = RoundedCornerShape(12.dp), color = MaterialTheme.colorScheme.surfaceContainer) {
        Column(Modifier.fillMaxWidth().padding(vertical = 4.dp)) { content() }
    }
}

@Composable
private fun InfoRow(label: String, value: String) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp)) {
        Text(label, modifier = Modifier.widthIn(min = 96.dp))
        Text(value, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f))
    }
    HorizontalDivider(Modifier.padding(start = 16.dp), color = MaterialTheme.colorScheme.outlineVariant)
}

@Composable
private fun ActionRow(label: String, color: Color = MaterialTheme.colorScheme.primary, onClick: () -> Unit) {
    Text(label, color = color, modifier = Modifier.fillMaxWidth().clickable(onClick = onClick).padding(horizontal = 16.dp, vertical = 12.dp))
}
