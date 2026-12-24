package com.privsong.app

import com.privsong.app.data.CacheKind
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
        fun run(kind: CacheKind?) = manageSnapshot(folder.root, "a", kind) { cleared++ }
        assertEquals(3L, run(null))
        assertEquals(3L, run(CacheKind.ARTWORK))
        assertEquals(0L, run(CacheKind.LIBRARY))
        assertEquals(0L, run(CacheKind.LIBRARY))
        assertEquals(1, cleared)
        assertEquals(keep.toSet(), folder.root.listFiles()!!.toSet())
    }
}
