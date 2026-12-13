package com.privsong.app.lyrics

data class LyricLine(val index: Int, val timeMs: Long?, val text: String)

/**
 * Reads LRC lyrics: `[mm:ss.xx]` timestamps (a line sung more than once carries several), an
 * `[offset:±ms]` tag, and plain lines when nothing is timed. Same rules as the iOS LRCParser.
 */
object LrcParser {
    private val timestamp = Regex("""\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?]""")
    private val offsetTag = Regex("""\[offset:\s*([+-]?\d+)\s*]""", RegexOption.IGNORE_CASE)
    private val anyTag = Regex("""^\[[a-zA-Z#]+:[^\]]*]$""")

    /** The `[offset:…]` value in milliseconds; positive values make lyrics appear earlier. */
    fun offsetMs(raw: String): Long = offsetTag.find(raw)?.groupValues?.get(1)?.toLongOrNull() ?: 0

    fun parse(raw: String): List<LyricLine> {
        val offset = offsetMs(raw)
        val timed = ArrayList<Pair<Long, String>>()
        val plain = ArrayList<String>()
        for (line in raw.lineSequence()) {
            val trimmed = line.trim()
            if (trimmed.isEmpty()) continue
            val matches = timestamp.findAll(trimmed).toList()
            val text = timestamp.replace(trimmed, "").trim()
            if (text.isEmpty()) continue
            if (matches.isEmpty()) {
                // ID tags ([ar:…], [ti:…], [offset:…]) aren't lyrics.
                if (!anyTag.matches(text)) plain += text
                continue
            }
            for (m in matches) {
                val minutes = m.groupValues[1].toLong()
                val seconds = m.groupValues[2].toLong()
                val fraction = m.groupValues[3]
                val fractionMs = if (fraction.isEmpty()) 0L else fraction.toLong() * 1000 / pow10(fraction.length)
                timed += maxOf(minutes * 60_000 + seconds * 1000 + fractionMs - offset, 0L) to text
            }
        }
        if (timed.isNotEmpty()) {
            return timed.sortedBy { it.first }.mapIndexed { i, (t, text) -> LyricLine(i, t, text) }
        }
        return plain.mapIndexed { i, text -> LyricLine(i, null, text) }
    }

    /** The line being sung at [positionMs]: the last one whose time has come, or -1 before the first. */
    fun currentIndex(lines: List<LyricLine>, positionMs: Long): Int {
        if (lines.isEmpty() || lines[0].timeMs == null) return -1
        var lo = 0
        var hi = lines.lastIndex
        var found = -1
        while (lo <= hi) {
            val mid = (lo + hi) ushr 1
            if ((lines[mid].timeMs ?: 0) <= positionMs) { found = mid; lo = mid + 1 } else hi = mid - 1
        }
        return found
    }

    private fun pow10(n: Int): Long { var r = 1L; repeat(n) { r *= 10 }; return r }
}
