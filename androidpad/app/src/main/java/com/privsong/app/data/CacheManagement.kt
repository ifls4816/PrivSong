package com.privsong.app.data

import java.io.File
import java.nio.file.Files

internal fun libraryFile(directory: File, accountId: String) = File(directory, "library-${accountId}.json")

internal fun manageSnapshot(directory: File, accountId: String, clear: Boolean, clearArtwork: () -> Unit): Long {
    val snapshot = libraryFile(directory, accountId)
    if (clear) {
        Files.deleteIfExists(snapshot.toPath())
        clearArtwork()
    }
    return snapshot.length()
}
