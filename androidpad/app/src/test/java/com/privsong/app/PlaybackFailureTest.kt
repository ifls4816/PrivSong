package com.privsong.app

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

    @Test fun tenFailuresInARowStopALongQueue() {
        assertFalse(skipsPastFailure(skippedInARow = 10, queueSize = 500))
        assertFalse(skipsPastFailure(skippedInARow = 11, queueSize = 500))
    }
}
