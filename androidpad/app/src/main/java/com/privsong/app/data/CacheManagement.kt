package com.privsong.app.data

import java.io.File
import java.nio.file.Files

enum class CacheKind { ARTWORK, LIBRARY }

internal fun libraryFile(directory: File, accountId: String) = File(directory, "library-${accountId}.json")

internal fun manageSnapshot(directory: File, accountId: String, clear: CacheKind?, clearArtwork: () -> Unit): Long {
    val snapshot = libraryFile(directory, accountId)
    when (clear) {
        CacheKind.ARTWORK -> clearArtwork()
        CacheKind.LIBRARY -> Files.deleteIfExists(snapshot.toPath())
        null -> Unit
    }
    return snapshot.length()
}
