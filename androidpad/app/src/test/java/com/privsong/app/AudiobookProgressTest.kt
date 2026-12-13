package com.privsong.app

import com.privsong.app.data.AppJson
import com.privsong.app.data.Audiobook
import com.privsong.app.data.AudiobookListeningState
import com.privsong.app.data.EmbyAudioItem
import com.privsong.app.data.EmbyUserData
import com.privsong.app.data.EpisodeProgress
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AudiobookProgressTest {
    private val first = EmbyAudioItem(id = "first", runTimeTicks = 6_000_000_000L)
    private val second = first.copy(id = "second")
    private val book = Audiobook("book", "Book", "Author", listOf(first, second))

    @Test
    fun resumesLastListenedUnfinishedChapterAfterReadingSavedProgress() {
        val checkpoint = EpisodeProgress.fromPlayback(81_000, first.durationMs, false, 200)
        val restored = AppJson.decodeFromString(
            EpisodeProgress.serializer(), AppJson.encodeToString(EpisodeProgress.serializer(), checkpoint),
        )
        val state = AudiobookListeningState(book, mapOf(
            first.id to EpisodeProgress(180_000, first.durationMs, 100, false),
            second.id to restored,
        ))
        assertEquals(1, state.resumeIndex)
        assertEquals(81_000L, state.resumePosition(1))
        assertEquals("上次 1:21", state.label(1))
    }

    @Test
    fun completedChapterAdvancesAndCompletedBookStartsOver() {
        val complete = EpisodeProgress.fromPlayback(first.durationMs - 5_000, first.durationMs, false, 100)
        val state = AudiobookListeningState(book, mapOf(first.id to complete))
        assertEquals("已听完", state.label(0))
        assertEquals(1, state.resumeIndex)
        assertEquals(0L, state.resumePosition(1))
        val done = AudiobookListeningState(book, mapOf(first.id to complete, second.id to complete))
        assertTrue(done.finished)
        assertEquals(0, done.resumeIndex)
        assertEquals(0L, done.resumePosition(0))
    }

    @Test
    fun newerEmbyPositionWinsUnlessTheChapterIsPlayingLocally() {
        val saved = EpisodeProgress(45_000, first.durationMs, 1_000, false)
        val serverItem = first.copy(userData = EmbyUserData(
            playbackPositionTicks = 730_000_000,
            lastPlayedDate = "2026-12-08T10:11:12.7654321",
        ))
        val local = mapOf(first.id to saved)
        val refreshed = mapOf(first.id to serverItem)
        assertEquals(73_000L, AudiobookListeningState(book, local, refreshed).resumePosition(0))
        assertEquals(45_000L, AudiobookListeningState(book, local, refreshed, first.id).resumePosition(0))
        assertEquals(45_000L, AudiobookListeningState(book, local, mapOf(
            first.id to serverItem.copy(userData = serverItem.userData?.copy(lastPlayedDate = null)),
        )).resumePosition(0))
    }

    @Test
    fun beginningAndNearEndPositionsDoNotResume() {
        val beginning = EpisodeProgress.fromPlayback(5_000, first.durationMs, false, 100)
        val nearEnd = EpisodeProgress.fromPlayback(first.durationMs - 11_000, first.durationMs, false, 200)
        assertFalse(nearEnd.finished)
        assertEquals(0L, beginning.resumePosition(first))
        assertEquals(0L, nearEnd.resumePosition(first))
        assertTrue(EpisodeProgress.fromPlayback(100_000, 0, true, 100).finished)
    }
}
