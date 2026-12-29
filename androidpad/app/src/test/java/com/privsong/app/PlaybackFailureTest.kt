package com.privsong.app

import androidx.media3.common.Player
import com.privsong.app.playback.beginsNewPlay
import com.privsong.app.playback.skipsPastFailure
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PlaybackFailureTest {
    @Test fun aSongThatFailsIsSkippedWhileOthersMayStillPlay() {
        assertTrue(skipsPastFailure(skippedInARow = 1, queueSize = 3))
        assertTrue(skipsPastFailure(skippedInARow = 2, queueSize = 3))
        assertTrue(skipsPastFailure(skippedInARow = 9, queueSize = 500))
    }

    @Test fun aQueueWhereEverySongFailedStops() {
        // On repeat a single song is its own next one, and a short queue comes round again.
        assertFalse(skipsPastFailure(skippedInARow = 1, queueSize = 1))
        assertFalse(skipsPastFailure(skippedInARow = 3, queueSize = 3))
    }

    @Test fun aSongThatGoesOnFromAnotherStreamIsTheSamePlay() {
        assertFalse(beginsNewPlay(Player.MEDIA_ITEM_TRANSITION_REASON_PLAYLIST_CHANGED, heard = "a", playSessionId = "a"))
        assertTrue(beginsNewPlay(Player.MEDIA_ITEM_TRANSITION_REASON_PLAYLIST_CHANGED, heard = "a", playSessionId = "b"))
        // The same song again: on repeat, or because the queue holds it twice.
        assertTrue(beginsNewPlay(Player.MEDIA_ITEM_TRANSITION_REASON_REPEAT, heard = "a", playSessionId = "a"))
        assertTrue(beginsNewPlay(Player.MEDIA_ITEM_TRANSITION_REASON_AUTO, heard = "a", playSessionId = "a"))
    }

    @Test fun tenFailuresInARowStopALongQueue() {
        assertFalse(skipsPastFailure(skippedInARow = 10, queueSize = 500))
        assertFalse(skipsPastFailure(skippedInARow = 11, queueSize = 500))
    }
}
