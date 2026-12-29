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
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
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
import android.content.pm.PackageManager
import android.widget.Toast
import com.privsong.app.data.PlaybackQuality
import java.text.DateFormat
import java.util.Date

@Composable
fun SettingsScreen(nav: AppNav) {
    val session by nav.repo.session.collectAsStateWithLifecycle()
    val library by nav.repo.library.collectAsStateWithLifecycle()
    val quality by nav.repo.quality.collectAsStateWithLifecycle()
    val mobileQuality by nav.repo.mobileQuality.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val dark by nav.repo.darkTheme.collectAsStateWithLifecycle()
    var confirmSignOut by remember { mutableStateOf(false) }
    val neteaseSignedIn by nav.netease.isSignedIn.collectAsStateWithLifecycle()
    val neteaseProfile by nav.netease.profile.collectAsStateWithLifecycle()
    val vipFromLibrary by nav.netease.playsVipLikesFromLibrary.collectAsStateWithLifecycle()
    var confirmNeteaseSignOut by remember { mutableStateOf(false) }

    LaunchedEffect(neteaseSignedIn) {
        if (neteaseSignedIn && neteaseProfile == null) nav.netease.loadProfile()
    }

    Column(Modifier.fillMaxSize()) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(start = 8.dp, top = 4.dp, end = 16.dp)) {
            IconButton(onClick = nav.back) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, "返回") }
            Text("设置", style = MaterialTheme.typography.titleLarge)
        }
        Column(
            Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).padding(start = 24.dp, end = 24.dp, bottom = 16.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) { Column(Modifier.widthIn(max = 640.dp).fillMaxWidth()) {
            Group("连接信息") {
                InfoRow("类型", session?.kind?.title ?: "")
                InfoRow("服务器", session?.serverUrl ?: "")
                InfoRow("用户", session?.username ?: "")
                InfoRow("资料库", "${library.songs.size} 首歌曲 · ${library.albums.size} 张专辑 · ${library.snapshot.playlists.size} 个歌单")
                if (library.snapshot.savedAt > 0) {
                    InfoRow("上次刷新", DateFormat.getDateTimeInstance(DateFormat.SHORT, DateFormat.SHORT).format(Date(library.snapshot.savedAt)))
                }
                ActionRow(if (library.isRefreshing) "正在刷新资料库…" else "刷新资料库") { nav.repo.refresh() }
            }
            session?.let { account ->
                val scope = rememberCoroutineScope()
                var bytes by remember(account) { mutableStateOf<Long?>(null) }
                var confirming by remember(account) { mutableStateOf(false) }
                var busy by remember(account) { mutableStateOf(false) }
                fun update(clear: Boolean = false) {
                    if (busy) return
                    busy = true
                    scope.launch {
                        try {
                            bytes = nav.repo.manageCache(account, clear)
                        } catch (e: kotlinx.coroutines.CancellationException) {
                            throw e
                        } catch (_: Exception) {
                            bytes = null
                            if (clear) Toast.makeText(context, "清理失败，请稍后重试", Toast.LENGTH_SHORT).show()
                        } finally { busy = false }
                    }
                }
                LaunchedEffect(account, library.snapshot.savedAt) { update() }
                Group("存储空间") {
                    Row(Modifier.fillMaxWidth().clickable(enabled = !busy && bytes != 0L) { confirming = true }
                        .padding(horizontal = 16.dp, vertical = 12.dp)) {
                        Text("清理缓存", modifier = Modifier.weight(1f))
                        val detail = when {
                            busy -> "处理中…"
                            bytes == 0L -> "0 KB"
                            else -> bytes?.let { Formatter.formatFileSize(context, it) } ?: "—"
                        }
                        Text(detail, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                if (confirming) {
                    AlertDialog(
                        onDismissRequest = { confirming = false },
                        title = { Text("清理缓存？") },
                        text = { Text("封面和资料库缓存会按需重新下载。播放队列、历史记录和有声书进度会保留。") },
                        confirmButton = { TextButton(onClick = { confirming = false; update(true) }) { Text("清理") } },
                        dismissButton = { TextButton(onClick = { confirming = false }) { Text("取消") } },
                    )
                }
            }
            val hasMobileData = remember(context) { context.packageManager.hasSystemFeature(PackageManager.FEATURE_TELEPHONY) }
            Group(if (hasMobileData) "Wi-Fi 音质" else "播放音质") {
                PlaybackQuality.entries.forEach { q -> QualityRow(q.title, q == quality) { nav.repo.setQuality(q) } }
                Text("「无损」直接播放原始文件；本机不支持的格式（如 ALAC）会由服务器转码。新音质从下一首开始生效。",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(12.dp))
            }
            if (hasMobileData) Group("移动网络音质") {
                QualityRow("与 Wi-Fi 相同", mobileQuality == null) { nav.repo.setMobileQuality(null) }
                PlaybackQuality.entries.forEach { q -> QualityRow(q.title, q == mobileQuality) { nav.repo.setMobileQuality(q) } }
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
                    Row(Modifier.fillMaxWidth().clickable { nav.netease.setPlaysVipLikesFromLibrary(!vipFromLibrary) }
                        .padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text("VIP 歌曲用资料库音源", modifier = Modifier.weight(1f))
                        Switch(checked = vipFromLibrary, onCheckedChange = nav.netease::setPlaysVipLikesFromLibrary)
                    }
                    Text("「我喜欢的」里的 VIP 歌曲改为播放资料库中歌名和歌手相同的歌曲，并标上「资料库」；资料库里没有的会置灰，不能播放。非 VIP 歌曲不受影响。",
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
        } }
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
            text = { Text("将退出当前${session?.kind?.title.orEmpty()}账号并停止播放。") },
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
private fun QualityRow(title: String, selected: Boolean, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(onClick = onClick).padding(horizontal = 12.dp, vertical = 2.dp),
        verticalAlignment = Alignment.CenterVertically) {
        RadioButton(selected = selected, onClick = onClick)
        Text(title)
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
