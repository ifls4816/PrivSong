package com.privsong.app

import com.privsong.app.playback.shuffledOrder
import com.privsong.app.playback.unshuffledOrder
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test
import kotlin.random.Random

class QueueOrderTest {
    private fun ids(text: String) = text.map(Char::toString)
    private fun List<Int>.of(queue: String) = joinToString("") { queue[it].toString() }

    @Test fun shufflingKeepsEverySongAndTheOnePlayingInFront() {
        val order = shuffledOrder(100, first = 40, random = Random(1))
        assertEquals(40, order.first())
        assertEquals((0 until 100).toList(), order.sorted())
        assertNotEquals("The rest is in another order", order.drop(1).sorted(), order.drop(1))
        assertEquals((0 until 100).toList(), shuffledOrder(100, random = Random(1)).sorted())
        assertEquals(listOf(0), shuffledOrder(1, first = 0))
    }

    @Test fun theOrderFromBeforeComesBack() {
        assertEquals("abcd", unshuffledOrder(ids("cadb"), ids("abcd")).of("cadb"))
        // c was taken out, x and y came to it.
        assertEquals("abdxy", unshuffledOrder(ids("dxbya"), ids("abcd")).of("dxbya"))
        assertEquals("A song that's listed twice stays so", listOf(1, 0, 2), unshuffledOrder(ids("baa"), ids("aba")))
    }
}
