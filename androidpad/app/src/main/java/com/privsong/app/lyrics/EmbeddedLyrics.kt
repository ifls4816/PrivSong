package com.privsong.app.lyrics

import java.io.IOException
import java.nio.charset.Charset
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction

/** Random access to a file, e.g. over HTTP range requests. Returns fewer bytes at the end of the file. */
fun interface ByteSource {
    @Throws(IOException::class)
    fun read(offset: Long, length: Int): ByteArray
}

/**
 * Finds lyrics in an audio file's tags, reading only the parts it needs: ID3v2 `USLT` (and
 * `TXXX:LYRICS`), FLAC Vorbis comments (`LYRICS`, `UNSYNCEDLYRICS`) and MP4 `©lyr`. Android's
 * MediaMetadataRetriever doesn't expose these, which the iOS app reads through AVFoundation.
 */
object EmbeddedLyrics {
    /** Tags or `moov` boxes bigger than this (huge embedded covers) aren't read. */
    private const val MAX_BLOCK = 12 * 1024 * 1024

    /** The lyrics text, or null when the file has none. Throws when the file can't be read. */
    @Throws(IOException::class)
    fun read(source: ByteSource): String? {
        val head = source.read(0, 12)
        if (head.size < 4) return null
        var audioStart = 0L
        if (head.startsWith("ID3")) {
            val (lyrics, tagEnd) = readId3(source, head)
            if (lyrics != null) return lyrics
            audioStart = tagEnd
        }
        val marker = if (audioStart == 0L) head else source.read(audioStart, 12)
        return when {
            marker.startsWith("fLaC") -> readFlac(source, audioStart + 4)
            marker.size >= 8 && String(marker, 4, 4, Charsets.ISO_8859_1) == "ftyp" -> readMp4(source)
            else -> null
        }
    }

    // ---- ID3v2 ----

    private fun readId3(source: ByteSource, head: ByteArray): Pair<String?, Long> {
        val major = head[3].toInt()
        val flags = head[5].toInt()
        val size = syncsafe(head, 6)
        val tagEnd = 10L + size + if (flags and 0x10 != 0) 10 else 0
        if (size <= 0 || size > MAX_BLOCK || major !in 2..4) return null to tagEnd
        var tag = source.read(10, size)
        if (major < 4 && flags and 0x80 != 0) tag = unsynchronise(tag)
        var pos = 0
        if (flags and 0x40 != 0 && major >= 3) {
            pos = if (major == 4) syncsafe(tag, 0) else 4 + be32(tag, 0)
        }
        val headerSize = if (major == 2) 6 else 10
        while (pos + headerSize <= tag.size) {
            val id = String(tag, pos, if (major == 2) 3 else 4, Charsets.ISO_8859_1)
            if (id[0] == '\u0000') break
            val frameSize = when (major) {
                2 -> ((tag[pos + 3].u() shl 16) or (tag[pos + 4].u() shl 8) or tag[pos + 5].u())
                3 -> be32(tag, pos + 4)
                else -> syncsafe(tag, pos + 4)
            }
            val formatFlags = if (major == 4) tag[pos + 9].toInt() else 0
            val start = pos + headerSize
            if (frameSize <= 0 || start + frameSize > tag.size) break
            var frame = tag.copyOfRange(start, start + frameSize)
            if (major == 4) {
                if (formatFlags and 0x01 != 0) frame = frame.copyOfRange(minOf(4, frame.size), frame.size) // data length indicator
                if (formatFlags and 0x02 != 0) frame = unsynchronise(frame)
            }
            val text = when (id) {
                "USLT", "ULT" -> lyricsFrame(frame)
                "TXXX", "TXX" -> userTextFrame(frame)
                else -> null
            }
            if (!text.isNullOrBlank()) return text to tagEnd
            pos = start + frameSize
        }
        return null to tagEnd
    }

    /** USLT: encoding, language, a terminated description, then the text. */
    private fun lyricsFrame(frame: ByteArray): String? {
        if (frame.size < 5) return null
        val encoding = frame[0].toInt()
        val descEnd = terminator(frame, 4, encoding) ?: return null
        return decode(frame, descEnd, frame.size, encoding)
    }

    /** TXXX whose description is LYRICS or UNSYNCEDLYRICS. */
    private fun userTextFrame(frame: ByteArray): String? {
        if (frame.size < 2) return null
        val encoding = frame[0].toInt()
        val descEnd = terminator(frame, 1, encoding) ?: return null
        val width = if (encoding == 1 || encoding == 2) 2 else 1
        val description = decode(frame, 1, descEnd - width, encoding).trim().uppercase()
        if (description !in LYRIC_KEYS) return null
        return decode(frame, descEnd, frame.size, encoding)
    }

    /** The index just past the description's terminator, starting at [from]. */
    private fun terminator(frame: ByteArray, from: Int, encoding: Int): Int? {
        if (encoding == 1 || encoding == 2) {
            var i = from
            while (i + 1 < frame.size) {
                if (frame[i].toInt() == 0 && frame[i + 1].toInt() == 0) return i + 2
                i += 2
            }
            return null
        }
        for (i in from until frame.size) if (frame[i].toInt() == 0) return i + 1
        return null
    }

    private fun decode(bytes: ByteArray, from: Int, to: Int, encoding: Int): String {
        if (to <= from) return ""
        val text = when (encoding) {
            1 -> utf16WithBom(bytes, from, to)
            2 -> String(bytes, from, to - from, Charsets.UTF_16BE)
            3 -> String(bytes, from, to - from, Charsets.UTF_8)
            // Latin-1 by the spec, but Chinese taggers often write UTF-8 or GBK there.
            else -> strictUtf8(bytes, from, to) ?: if (bytes.copyOfRange(from, to).any { it < 0 }) {
                String(bytes, from, to - from, Charset.forName("GB18030"))
            } else String(bytes, from, to - from, Charsets.ISO_8859_1)
        }
        return text.trimEnd('\u0000')
    }

    private fun utf16WithBom(bytes: ByteArray, from: Int, to: Int): String {
        if (to - from >= 2) {
            val b0 = bytes[from].u(); val b1 = bytes[from + 1].u()
            if (b0 == 0xFF && b1 == 0xFE) return String(bytes, from + 2, to - from - 2, Charsets.UTF_16LE)
            if (b0 == 0xFE && b1 == 0xFF) return String(bytes, from + 2, to - from - 2, Charsets.UTF_16BE)
        }
        return String(bytes, from, to - from, Charsets.UTF_16LE)
    }

    private fun strictUtf8(bytes: ByteArray, from: Int, to: Int): String? = try {
        Charsets.UTF_8.newDecoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
            .decode(java.nio.ByteBuffer.wrap(bytes, from, to - from)).toString()
    } catch (e: CharacterCodingException) {
        null
    }

    private fun unsynchronise(data: ByteArray): ByteArray {
        val out = java.io.ByteArrayOutputStream(data.size)
        var i = 0
        while (i < data.size) {
            out.write(data[i].toInt())
            if (data[i].u() == 0xFF && i + 1 < data.size && data[i + 1].toInt() == 0) i++
            i++
        }
        return out.toByteArray()
    }

    // ---- FLAC ----

    private fun readFlac(source: ByteSource, firstBlock: Long): String? {
        var pos = firstBlock
        repeat(64) {
            val header = source.read(pos, 4)
            if (header.size < 4) return null
            val last = header[0].u() and 0x80 != 0
            val type = header[0].u() and 0x7F
            val length = (header[1].u() shl 16) or (header[2].u() shl 8) or header[3].u()
            if (type == 4 && length in 8..MAX_BLOCK) return vorbisLyrics(source.read(pos + 4, length))
            if (last) return null
            pos += 4 + length
        }
        return null
    }

    private fun vorbisLyrics(block: ByteArray): String? {
        var p = 0
        fun le32(): Int {
            if (p + 4 > block.size) return -1
            val v = block[p].u() or (block[p + 1].u() shl 8) or (block[p + 2].u() shl 16) or (block[p + 3].u() shl 24)
            p += 4
            return v
        }
        val vendor = le32(); if (vendor < 0 || p + vendor > block.size) return null
        p += vendor
        val count = le32()
        repeat(maxOf(count, 0)) {
            val len = le32(); if (len < 0 || p + len > block.size) return null
            val comment = String(block, p, len, Charsets.UTF_8)
            p += len
            val eq = comment.indexOf('=')
            if (eq > 0 && comment.substring(0, eq).uppercase() in LYRIC_KEYS) {
                comment.substring(eq + 1).takeIf { it.isNotBlank() }?.let { return it }
            }
        }
        return null
    }

    // ---- MP4 ----

    private fun readMp4(source: ByteSource): String? {
        var pos = 0L
        repeat(32) {
            val header = source.read(pos, 16)
            if (header.size < 8) return null
            var size = be32(header, 0).toLong() and 0xFFFFFFFFL
            val type = String(header, 4, 4, Charsets.ISO_8859_1)
            var headerSize = 8
            if (size == 1L && header.size >= 16) { size = be64(header, 8); headerSize = 16 }
            if (size == 0L) return null
            if (size < headerSize) return null
            if (type == "moov") {
                if (size > MAX_BLOCK) return null
                val moov = source.read(pos + headerSize, (size - headerSize).toInt())
                return findPath(moov, 0, moov.size, listOf("udta", "meta", "ilst", "©lyr", "data"))
                    ?.let { (from, to) -> if (to - from > 8) String(moov, from + 8, to - from - 8, Charsets.UTF_8) else null }
                    ?.takeIf { it.isNotBlank() }
            }
            pos += size
        }
        return null
    }

    /** The payload range of the box at [path] within [from, to). `meta` is a full box with 4 extra bytes. */
    private fun findPath(data: ByteArray, from: Int, to: Int, path: List<String>): Pair<Int, Int>? {
        var p = from
        while (p + 8 <= to) {
            val size = be32(data, p)
            val type = String(data, p + 4, 4, Charsets.ISO_8859_1)
            if (size < 8 || p + size > to) return null
            if (type == path[0]) {
                val start = p + 8 + if (type == "meta") 4 else 0
                return if (path.size == 1) start to p + size else findPath(data, start, p + size, path.drop(1))
            }
            p += size
        }
        return null
    }

    // ---- Bytes ----

    private val LYRIC_KEYS = setOf("LYRICS", "UNSYNCEDLYRICS", "UNSYNCED LYRICS", "LYRIC")

    private fun ByteArray.startsWith(s: String) = size >= s.length && s.indices.all { this[it] == s[it].code.toByte() }
    private fun Byte.u() = toInt() and 0xFF
    private fun syncsafe(b: ByteArray, o: Int) =
        ((b[o].u() and 0x7F) shl 21) or ((b[o + 1].u() and 0x7F) shl 14) or ((b[o + 2].u() and 0x7F) shl 7) or (b[o + 3].u() and 0x7F)
    private fun be32(b: ByteArray, o: Int) = (b[o].u() shl 24) or (b[o + 1].u() shl 16) or (b[o + 2].u() shl 8) or b[o + 3].u()
    private fun be64(b: ByteArray, o: Int) = (be32(b, o).toLong() shl 32) or (be32(b, o + 4).toLong() and 0xFFFFFFFFL)
}
