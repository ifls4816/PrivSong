package com.privsong.app.playback

import android.os.SystemClock
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** When playback is to pause by itself. */
sealed interface SleepAt {
    /** On the clock of [SystemClock.elapsedRealtime], which a changed time zone or date doesn't move. */
    data class Time(val elapsedMs: Long) : SleepAt {
        fun minutesLeft(now: Long = SystemClock.elapsedRealtime()): Int = ((elapsedMs - now + 59_999) / 60_000).toInt().coerceAtLeast(1)
    }
    data object SongEnd : SleepAt
}

/** Set from the player screen and acted on by PlaybackService, which goes on when the screen is gone. */
class SleepTimer {
    private val _at = MutableStateFlow<SleepAt?>(null)
    val at: StateFlow<SleepAt?> = _at.asStateFlow()

    fun start(minutes: Int) { _at.value = SleepAt.Time(SystemClock.elapsedRealtime() + minutes * 60_000L) }
    fun startAtSongEnd() { _at.value = SleepAt.SongEnd }
    fun cancel() { _at.value = null }

    val isDue: Boolean get() = (_at.value as? SleepAt.Time)?.let { SystemClock.elapsedRealtime() >= it.elapsedMs } == true

    companion object { val MINUTES = listOf(15, 30, 45, 60, 90) }
}
