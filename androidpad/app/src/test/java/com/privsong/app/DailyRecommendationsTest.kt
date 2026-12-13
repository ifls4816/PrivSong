package com.privsong.app

import com.privsong.app.data.EmbyAudioItem
import com.privsong.app.data.LibrarySnapshot
import com.privsong.app.data.withDailyRecommendations
import java.time.Instant
import java.time.ZoneId
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test

class DailyRecommendationsTest {
    private val songs = (1..80).map { EmbyAudioItem(id = it.toString(), name = "Track $it") }
    private val snapshot = LibrarySnapshot(songs = songs)
    private val day = "2026-12-09"

    @Test
    fun refreshingSameDayPreservesOrderAndUsesCurrentTracks() {
        val previous = snapshot.withDailyRecommendations(LibrarySnapshot(), day, "account")
        val renamed = previous.randomSongs.first().copy(name = "Updated")
        val refreshed = snapshot.copy(songs = songs.map { if (it.id == renamed.id) renamed else it })
            .withDailyRecommendations(previous, day, "account")

        assertEquals(previous.randomSongs.map { it.id }, refreshed.randomSongs.map { it.id })
        assertEquals(renamed, refreshed.randomSongs.first())
    }

    @Test
    fun legacySnapshotKeepsTodaysPicksUsingLocalCalendarDay() {
        val legacy = snapshot.copy(
            randomSongs = songs.take(3).reversed(),
            savedAt = Instant.parse("2026-12-08T18:00:00Z").toEpochMilli(),
        )
        val migrated = legacy.withDailyRecommendations(legacy, day, "account", ZoneId.of("Asia/Shanghai"))

        assertEquals(day, migrated.recommendationDay)
        assertEquals(legacy.randomSongs, migrated.randomSongs)
    }

    @Test
    fun nextDayRotatesPicksAndKeepsFallbackDeterministic() {
        val today = snapshot.withDailyRecommendations(LibrarySnapshot(), day, "account")
        val tomorrow = snapshot.withDailyRecommendations(today, "2026-12-10", "account")

        assertEquals("2026-12-10", tomorrow.recommendationDay)
        assertEquals(50, tomorrow.randomSongs.size)
        assertNotEquals(today.randomSongs, tomorrow.randomSongs)
        assertEquals(tomorrow, snapshot.withDailyRecommendations(LibrarySnapshot(), "2026-12-10", "account"))
    }

    @Test
    fun deletedTracksAreDroppedWithoutReorderingTheRest() {
        val previous = snapshot.copy(randomSongs = songs.take(4).reversed(), recommendationDay = day)
        val deleted = songs[1]
        val refreshed = snapshot.copy(songs = songs - deleted).withDailyRecommendations(previous, day, "account")

        assertEquals(previous.randomSongs - deleted, refreshed.randomSongs)
    }
}
