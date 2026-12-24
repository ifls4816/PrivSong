package com.privsong.app

import com.privsong.app.data.manageSnapshot
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class CacheManagementTest {
    @get:Rule val folder = TemporaryFolder()

    @Test fun cleanupKeepsOtherAccountsAndPlayback() {
        val keep = listOf("queue-a.json", "library-b.json", "progress.json").map { folder.newFile(it) }
        folder.newFile("library-a.json").writeText("abc")
        var cleared = 0
        fun run(clear: Boolean) = manageSnapshot(folder.root, "a", clear) { cleared++ }
        assertEquals(3L, run(false))
        assertEquals(0, cleared)
        assertEquals(0L, run(true))
        assertEquals(0L, run(true))
        assertEquals(2, cleared)
        assertEquals(keep.toSet(), folder.root.listFiles()!!.toSet())
    }
}
