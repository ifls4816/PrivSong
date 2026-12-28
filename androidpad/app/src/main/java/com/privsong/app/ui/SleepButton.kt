package com.privsong.app.ui

import androidx.compose.foundation.layout.Box
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Bedtime
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.privsong.app.playback.SleepAt
import com.privsong.app.playback.SleepTimer

/** 睡眠定时: pauses playback after a while, or once the current song ends. */
@Composable
fun SleepButton(timer: SleepTimer, tint: Color, modifier: Modifier = Modifier) {
    val at by timer.at.collectAsStateWithLifecycle()
    var open by remember { mutableStateOf(false) }
    Box(modifier) {
        IconButton(onClick = { open = true }) {
            Icon(Icons.Rounded.Bedtime, "睡眠定时", tint = if (at != null) MaterialTheme.colorScheme.primary else tint)
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            when (val now = at) {
                is SleepAt.Time -> DropdownMenuItem(text = { Text("剩余 ${now.minutesLeft()} 分钟") }, onClick = {}, enabled = false)
                SleepAt.SongEnd -> DropdownMenuItem(text = { Text("播完当前歌曲后暂停") }, onClick = {}, enabled = false)
                null -> Unit
            }
            SleepTimer.MINUTES.forEach { minutes ->
                DropdownMenuItem(text = { Text("$minutes 分钟") }, onClick = { open = false; timer.start(minutes) })
            }
            DropdownMenuItem(text = { Text("播完当前歌曲") }, onClick = { open = false; timer.startAtSongEnd() })
            if (at != null) {
                HorizontalDivider()
                DropdownMenuItem(text = { Text("关闭睡眠定时") }, onClick = { open = false; timer.cancel() })
            }
        }
    }
}
