package com.privsong.app.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.Folder
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.privsong.app.data.AudioItem
import kotlinx.coroutines.CancellationException

/** One folder as it is on the server, or the music libraries for a null [folder]. */
@Composable
fun FolderScreen(folder: AudioItem?, nav: AppNav) {
    val playerState by nav.player.state.collectAsStateWithLifecycle()
    var children by remember(folder?.id) { mutableStateOf<List<AudioItem>?>(null) }
    var error by remember(folder?.id) { mutableStateOf<String?>(null) }
    var attempt by remember { mutableIntStateOf(0) }
    LaunchedEffect(folder?.id, attempt) {
        error = null
        try {
            children = nav.repo.folderChildren(folder?.id)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = e.message ?: "无法载入文件夹"
        }
    }
    val folders = children.orEmpty().filter { it.isFolder == true }
    val songs = remember(children) { children.orEmpty().filter { it.isFolder != true } }

    Column(Modifier.fillMaxSize()) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(start = 8.dp, top = 4.dp, end = 16.dp)) {
            IconButton(onClick = nav.back) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, "返回") }
            Text(folder?.name ?: "文件夹", style = MaterialTheme.typography.titleLarge, modifier = Modifier.weight(1f),
                maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (songs.isNotEmpty()) PlayShuffleButtons(
                onPlay = { nav.player.play(songs, 0) }, onShuffle = { nav.player.play(songs, shuffle = true) }, compact = true)
        }
        when {
            error != null -> Column(Modifier.padding(horizontal = 24.dp)) {
                Text(error.orEmpty(), color = MaterialTheme.colorScheme.error)
                TextButton(onClick = { attempt++ }) { Text("重试") }
            }
            children == null -> Box(Modifier.fillMaxSize(), Alignment.Center) { CircularProgressIndicator() }
            children.orEmpty().isEmpty() -> EmptyState("这个目录里没有歌曲或子文件夹")
            else -> SongList(songs, nav, playerState.current?.id, header = {
                items(folders, key = { "folder-${it.id}" }) { child ->
                    Row(Modifier.fillMaxWidth().heightIn(min = 56.dp).clickable { nav.push(Route.Folder(child)) }.padding(horizontal = 24.dp),
                        horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Rounded.Folder, null, tint = MaterialTheme.colorScheme.primary)
                        Text(child.name, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            })
        }
    }
}
