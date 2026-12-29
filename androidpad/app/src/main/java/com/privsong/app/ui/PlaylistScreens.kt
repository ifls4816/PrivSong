package com.privsong.app.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.QueueMusic
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.ArrowDownward
import androidx.compose.material.icons.rounded.ArrowUpward
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Folder
import androidx.compose.material.icons.rounded.MoreVert
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.privsong.app.data.AudioItem
import com.privsong.app.data.MusicPlaylist
import com.privsong.app.data.orderedPlaylists
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

@Composable
internal fun PlaylistManagerPage(nav: AppNav) {
    Column(Modifier.fillMaxSize()) {
        PlaylistPageHeader("我的歌单", nav.back)
        PlaylistManager(nav)
    }
}

@Composable
internal fun PlaylistManager(nav: AppNav) {
    val library by nav.repo.library.collectAsStateWithLifecycle()
    val order by nav.repo.activity.playlistOrder.collectAsStateWithLifecycle()
    val playlists = remember(library.snapshot.playlists, order) { orderedPlaylists(library.snapshot.playlists, order) }
    var create by remember { mutableStateOf(false) }
    var rename by remember { mutableStateOf<MusicPlaylist?>(null) }
    var delete by remember { mutableStateOf<MusicPlaylist?>(null) }
    var ordering by remember { mutableStateOf(false) }

    Column(Modifier.fillMaxSize()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 4.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End), verticalAlignment = Alignment.CenterVertically) {
            Text("${playlists.size} 个歌单", modifier = Modifier.weight(1f), color = MaterialTheme.colorScheme.onSurfaceVariant,
                style = MaterialTheme.typography.bodyMedium, maxLines = 1)
            if (playlists.size > 1) TextButton(onClick = { ordering = !ordering }) {
                Text(if (ordering) "完成排序" else "调整顺序")
            }
            Button(onClick = { create = true }) { Text("新建歌单") }
        }
        if (playlists.isEmpty()) EmptyState(if (library.isRefreshing) "正在载入歌单…" else "还没有歌单")
        else LazyColumn(contentPadding = PaddingValues(horizontal = 24.dp, vertical = 4.dp)) {
            itemsIndexed(playlists, key = { _, p -> p.id }) { index, p ->
                Row(Modifier.fillMaxWidth().heightIn(min = 66.dp), verticalAlignment = Alignment.CenterVertically) {
                    Row(Modifier.weight(1f).heightIn(min = 64.dp)
                        .clickable(enabled = !ordering) { nav.push(Route.Playlist(p)) },
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Artwork(nav.repo.playlistImageUrl(p, 120), Modifier.size(44.dp), shape = RoundedCornerShape(6.dp),
                            placeholderIcon = Icons.AutoMirrored.Rounded.QueueMusic, sizePx = 120)
                        Column(Modifier.weight(1f)) {
                            Text(p.name, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            p.songCount?.let { Text("$it 首", color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall) }
                        }
                    }
                    if (ordering) {
                        OrderButtons(index, playlists.lastIndex) { target ->
                            val moved = playlists.map { it.id }.toMutableList()
                            moved.add(target, moved.removeAt(index))
                            nav.repo.activity.setPlaylistOrder(moved)
                        }
                    } else {
                        var open by remember { mutableStateOf(false) }
                        Box {
                            IconButton(onClick = { open = true }) { Icon(Icons.Rounded.MoreVert, "歌单操作：${p.name}") }
                            DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
                                DropdownMenuItem(text = { Text("编辑曲目") }, onClick = { open = false; nav.push(Route.EditPlaylist(p)) })
                                DropdownMenuItem(text = { Text("重命名") }, onClick = { open = false; rename = p })
                                DropdownMenuItem(text = { Text("删除歌单", color = MaterialTheme.colorScheme.error) },
                                    onClick = { open = false; delete = p })
                            }
                        }
                    }
                }
                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
            }
        }
    }

    val nameLimit = nav.repo.features?.playlistNameLimit ?: 120
    if (create) PlaylistNameDialog("新建歌单", "", nameLimit, onDismiss = { create = false }) { name ->
        val p = nav.repo.createPlaylist(name)
        create = false
        nav.push(Route.Playlist(p))
        nav.push(Route.EditPlaylist(p))
    }
    rename?.let { p ->
        PlaylistNameDialog("重命名歌单", p.name, nameLimit, onDismiss = { rename = null }) { name ->
            nav.repo.renamePlaylist(p.id, name)
            rename = null
        }
    }
    delete?.let { p ->
        PlaylistDeleteDialog(p, nav.repo.session.value?.kind?.title.orEmpty(), onDismiss = { delete = null }) {
            nav.repo.deletePlaylist(p.id)
            delete = null
        }
    }
}

@Composable
private fun PlaylistNameDialog(title: String, initial: String, limit: Int, onDismiss: () -> Unit, onSave: suspend (String) -> Unit) {
    var name by rememberSaveable(initial) { mutableStateOf(initial) }
    var working by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    val focus = LocalFocusManager.current
    val keyboard = LocalSoftwareKeyboardController.current
    val allowed = !working && name.isNotBlank() && name.trim() != initial
    fun save() {
        if (!allowed) return
        focus.clearFocus()
        keyboard?.hide()
        working = true
        scope.launch {
            try { onSave(name.trim()) } catch (e: CancellationException) { throw e }
            catch (e: Exception) { error = e.message ?: "保存失败" } finally { working = false }
        }
    }
    AlertDialog(
        onDismissRequest = { if (!working) onDismiss() },
        title = { Text(title) },
        text = {
            OutlinedTextField(value = name, onValueChange = { name = it.take(limit); error = null }, singleLine = true,
                enabled = !working, label = { Text("名称") }, isError = error != null,
                supportingText = error?.let { message -> { Text(message) } },
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done), keyboardActions = KeyboardActions(onDone = { save() }),
                modifier = Modifier.fillMaxWidth())
        },
        confirmButton = { TextButton(onClick = ::save, enabled = allowed) { Text(if (working) "保存中…" else "保存") } },
        dismissButton = { TextButton(onClick = onDismiss, enabled = !working) { Text("取消") } },
    )
}

@Composable
private fun PlaylistDeleteDialog(playlist: MusicPlaylist, server: String, onDismiss: () -> Unit, onDelete: suspend () -> Unit) {
    var working by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    AlertDialog(
        onDismissRequest = { if (!working) onDismiss() },
        title = { Text("删除歌单？") },
        text = { Text(error ?: "将从${server}删除「${playlist.name}」。歌单中的音频文件会保留。") },
        confirmButton = {
            TextButton(enabled = !working, onClick = {
                working = true
                scope.launch {
                    try { onDelete() } catch (e: CancellationException) { throw e }
                    catch (e: Exception) { error = e.message ?: "删除失败" } finally { working = false }
                }
            }) { Text(if (working) "删除中…" else "删除", color = MaterialTheme.colorScheme.error) }
        },
        dismissButton = { TextButton(onClick = onDismiss, enabled = !working) { Text("取消") } },
    )
}

private enum class PlaylistEditTab(val title: String) { CONTENTS("歌单曲目"), LIBRARY("从曲库添加"), FOLDERS("从文件夹添加") }
private data class DraftTrack(val key: Int, val song: AudioItem)

@Composable
internal fun PlaylistEditor(playlist: MusicPlaylist, nav: AppNav) {
    val library by nav.repo.library.collectAsStateWithLifecycle()
    var original by remember { mutableStateOf<List<String>?>(null) }
    var draft by remember { mutableStateOf(emptyList<DraftTrack>()) }
    var nextKey by remember { mutableStateOf(0) }
    var tab by rememberSaveable { mutableStateOf(PlaylistEditTab.CONTENTS) }
    var saving by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var confirmLeave by remember { mutableStateOf(false) }
    var loadAttempt by remember { mutableStateOf(0) }
    val canOrder = nav.repo.features?.ordersPlaylists != false
    val scope = rememberCoroutineScope()
    val focus = LocalFocusManager.current
    val keyboard = LocalSoftwareKeyboardController.current
    val ids = remember(draft) { draft.mapTo(HashSet()) { it.song.id } }
    val changed = remember(draft, original) { original != null && draft.map { it.song.id } != original }

    LaunchedEffect(playlist.id, loadAttempt) {
        error = null
        try {
            val songs = nav.repo.editablePlaylistSongs(playlist.id)
            original = songs.map { it.id }
            draft = songs.map { DraftTrack(nextKey++, it) }
            if (songs.isEmpty()) tab = PlaylistEditTab.LIBRARY
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = e.message ?: "无法载入曲目"
        }
    }

    fun back() {
        if (saving) return
        if (changed) confirmLeave = true else nav.back()
    }
    fun add(songs: List<AudioItem>) {
        val additions = songs.distinctBy { it.id }.filterNot { it.id in ids }
        draft = draft + additions.map { DraftTrack(nextKey++, it) }
    }
    fun save() {
        val expected = original ?: return
        focus.clearFocus()
        keyboard?.hide()
        saving = true
        error = null
        scope.launch {
            try {
                nav.repo.replacePlaylistSongs(playlist.id, expected, draft.map { it.song })
                nav.back()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = e.message ?: "无法保存曲目"
            } finally {
                saving = false
            }
        }
    }
    BackHandler(enabled = changed || saving, onBack = ::back)
    Column(Modifier.fillMaxSize()) {
        PlaylistPageHeader(playlist.name, ::back) {
            Text("${draft.size} 首", color = MaterialTheme.colorScheme.onSurfaceVariant)
            TextButton(onClick = ::save, enabled = changed && !saving) { Text(if (saving) "保存中…" else "保存曲目") }
        }
        error?.let { Text(it, modifier = Modifier.padding(horizontal = 24.dp, vertical = 4.dp), color = MaterialTheme.colorScheme.error) }
        if (original == null) {
            if (error == null) LoadingPlaylist()
            else TextButton(onClick = { loadAttempt++ }, modifier = Modifier.padding(horizontal = 24.dp)) { Text("重试") }
            return@Column
        }

        Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 24.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            PlaylistEditTab.entries.filter { it != PlaylistEditTab.FOLDERS || library.snapshot.hasFolders }.forEach { option ->
                FilterChip(selected = tab == option, enabled = !saving, onClick = {
                    focus.clearFocus()
                    keyboard?.hide()
                    tab = option
                }, label = { Text(option.title, maxLines = 1) })
            }
        }
        when (tab) {
            PlaylistEditTab.CONTENTS -> if (draft.isEmpty()) EmptyState("歌单还没有曲目") else LazyColumn(contentPadding = PaddingValues(horizontal = 24.dp)) {
                itemsIndexed(draft, key = { _, track -> track.key }) { index, track ->
                    Row(Modifier.fillMaxWidth().heightIn(min = 55.dp), verticalAlignment = Alignment.CenterVertically) {
                        TrackLabel(track.song, Modifier.weight(1f))
                        if (canOrder) OrderButtons(index, draft.lastIndex, enabled = !saving) { target ->
                            val moved = draft.toMutableList()
                            moved.add(target, moved.removeAt(index))
                            draft = moved
                        }
                        IconButton(enabled = !saving, onClick = { draft = draft.filterNot { it.key == track.key } }) {
                            Icon(Icons.Rounded.Close, "移除曲目")
                        }
                    }
                    HorizontalDivider()
                }
            }
            PlaylistEditTab.LIBRARY -> PlaylistLibraryPicker(library.songs, ids, !saving) { add(listOf(it)) }
            PlaylistEditTab.FOLDERS -> PlaylistFolderPicker(nav, ids, !saving, ::add)
        }
    }
    if (confirmLeave) AlertDialog(
        onDismissRequest = { confirmLeave = false },
        title = { Text("放弃未保存的曲目更改？") },
        confirmButton = { TextButton(onClick = nav.back) { Text("放弃") } },
        dismissButton = { TextButton(onClick = { confirmLeave = false }) { Text("继续编辑") } },
    )
}

@Composable
private fun PlaylistLibraryPicker(songs: List<AudioItem>, ids: Set<String>, enabled: Boolean, add: (AudioItem) -> Unit) {
    var search by rememberSaveable { mutableStateOf("") }
    val display = remember(search, songs) {
        val term = search.trim()
        if (term.isBlank()) songs else songs.filter { it.matchesSearch(term) }
    }
    Column(Modifier.fillMaxSize()) {
        OutlinedTextField(value = search, onValueChange = { search = it }, label = { Text("筛选歌曲") }, singleLine = true,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 6.dp))
        if (display.isEmpty()) EmptyState("没有匹配的歌曲")
        else LazyColumn(contentPadding = PaddingValues(horizontal = 24.dp)) {
            items(display, key = { it.id }) { song -> PickTrack(song, song.id in ids, enabled) { add(song) } }
        }
    }
}

@Composable
private fun PlaylistFolderPicker(nav: AppNav, ids: Set<String>, enabled: Boolean, add: (List<AudioItem>) -> Unit) {
    var path by remember { mutableStateOf(emptyList<AudioItem>()) }
    var children by remember { mutableStateOf<List<AudioItem>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var retry by remember { mutableStateOf(0) }
    val parent = path.lastOrNull()
    LaunchedEffect(parent?.id, retry) {
        children = null
        error = null
        try { children = nav.repo.folderChildren(parent?.id) }
        catch (e: CancellationException) { throw e }
        catch (e: Exception) { error = e.message ?: "无法载入文件夹" }
    }
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 24.dp), verticalAlignment = Alignment.CenterVertically) {
            if (parent != null) IconButton(onClick = { path = path.dropLast(1) }) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, "上一级文件夹") }
            Text(parent?.name ?: "音乐资料库", modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
            val available = children.orEmpty().filter { it.isFolder != true && it.id !in ids }
            if (available.isNotEmpty()) TextButton(onClick = { add(available) }, enabled = enabled) { Text("加入本目录 ${available.size} 首") }
        }
        val folders = children
        when {
            error != null -> Column(Modifier.padding(horizontal = 24.dp)) {
                Text(error.orEmpty(), color = MaterialTheme.colorScheme.error)
                TextButton(onClick = { retry++ }) { Text("重试") }
            }
            folders == null -> LoadingPlaylist()
            folders.isEmpty() -> EmptyState("这个目录里没有歌曲或子文件夹")
            else -> LazyColumn(contentPadding = PaddingValues(horizontal = 24.dp)) {
                items(folders, key = { it.id }) { item ->
                    if (item.isFolder == true) Row(Modifier.fillMaxWidth().heightIn(min = 54.dp).clickable { path = path + item },
                        horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Rounded.Folder, null)
                        Text(item.name, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    } else PickTrack(item, item.id in ids, enabled) { add(listOf(item)) }
                }
            }
        }
    }
}

@Composable
internal fun AddSongToPlaylist(song: AudioItem, nav: AppNav) {
    val library by nav.repo.library.collectAsStateWithLifecycle()
    val order by nav.repo.activity.playlistOrder.collectAsStateWithLifecycle()
    val playlists = remember(library.snapshot.playlists, order) { orderedPlaylists(library.snapshot.playlists, order) }
    var working by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var create by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()

    fun add(playlist: MusicPlaylist) {
        working = true
        scope.launch {
            try { nav.repo.appendToPlaylist(playlist.id, song); nav.back() }
            catch (e: CancellationException) { throw e }
            catch (e: Exception) { error = e.message ?: "无法加入歌单" }
            finally { working = false }
        }
    }

    BackHandler(enabled = working) {}
    Column(Modifier.fillMaxSize()) {
        PlaylistPageHeader("加入歌单", { if (!working) nav.back() }) {
            TextButton(onClick = { create = true }, enabled = !working) { Text("新建歌单") }
        }
        Text(song.name, modifier = Modifier.padding(horizontal = 24.dp, vertical = 4.dp),
            color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
        error?.let { Text(it, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(horizontal = 24.dp)) }
        if (playlists.isEmpty()) EmptyState("还没有歌单")
        else LazyColumn(contentPadding = PaddingValues(horizontal = 24.dp, vertical = 8.dp)) {
            items(playlists, key = { it.id }) { playlist ->
                Row(Modifier.fillMaxWidth().heightIn(min = 52.dp).clickable(enabled = !working) { add(playlist) },
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Icon(Icons.AutoMirrored.Rounded.QueueMusic, null)
                    Text(playlist.name, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                HorizontalDivider()
            }
        }
    }
    if (create) PlaylistNameDialog("新建歌单", "", nav.repo.features?.playlistNameLimit ?: 120, onDismiss = { create = false }) { name ->
        val playlist = nav.repo.createPlaylist(name)
        create = false
        add(playlist)
    }
}

@Composable
private fun PlaylistPageHeader(title: String, back: () -> Unit, actions: @Composable () -> Unit = {}) {
    Row(Modifier.fillMaxWidth().padding(start = 8.dp, end = 20.dp, top = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        IconButton(onClick = back) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, "返回") }
        Text(title, style = MaterialTheme.typography.titleLarge, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
        actions()
    }
}

@Composable
private fun TrackLabel(song: AudioItem, modifier: Modifier) {
    Column(modifier.padding(vertical = 5.dp)) {
        Text(song.name, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text(song.artistLine, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun PickTrack(song: AudioItem, added: Boolean, enabled: Boolean, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = 54.dp).clickable(enabled = enabled && !added, onClick = onClick),
        verticalAlignment = Alignment.CenterVertically) {
        TrackLabel(song, Modifier.weight(1f))
        Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) {
            Icon(if (added) Icons.Rounded.Check else Icons.Rounded.Add, if (added) "已加入" else "加入曲目 ${song.name}",
                tint = if (added) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.primary)
        }
    }
    HorizontalDivider()
}

@Composable
private fun OrderButtons(index: Int, lastIndex: Int, enabled: Boolean = true, move: (Int) -> Unit) {
    IconButton(onClick = { move(index - 1) }, enabled = enabled && index > 0) { Icon(Icons.Rounded.ArrowUpward, "上移") }
    IconButton(onClick = { move(index + 1) }, enabled = enabled && index < lastIndex) { Icon(Icons.Rounded.ArrowDownward, "下移") }
}

@Composable
private fun LoadingPlaylist() {
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
}
