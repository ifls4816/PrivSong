package com.privsong.app

import com.privsong.app.lyrics.ByteSource
import com.privsong.app.lyrics.EmbeddedLyrics
import com.privsong.app.lyrics.LrcParser
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.io.ByteArrayOutputStream

class LyricsTest {
    @Test fun parsesTimestampsFractionsAndRepeats() {
        val lines = LrcParser.parse(
            """
            [ti:晴天]
            [00:01.5]第一句
            [00:12.34][01:02.345]副歌
            [00:05:20]冒号分隔
            [00:30]

            """.trimIndent()
        )
        assertEquals(listOf(1_500L, 5_200L, 12_340L, 62_345L), lines.map { it.timeMs })
        assertEquals(listOf("第一句", "冒号分隔", "副歌", "副歌"), lines.map { it.text })
        assertEquals(listOf(0, 1, 2, 3), lines.map { it.index })
    }

    @Test fun offsetShiftsEarlierAndClampsAtZero() {
        val lines = LrcParser.parse("[offset:+500]\n[00:00.20]a\n[00:02.00]b")
        assertEquals(listOf(0L, 1_500L), lines.map { it.timeMs })
        assertEquals(listOf(2_300L), LrcParser.parse("[offset:-300]\n[00:02.00]b").map { it.timeMs })
    }

    @Test fun untimedLyricsArePlainLines() {
        val lines = LrcParser.parse("[ar:someone]\n第一行\n\n第二行")
        assertEquals(listOf("第一行", "第二行"), lines.map { it.text })
        assertEquals(listOf(null, null), lines.map { it.timeMs })
    }

    @Test fun currentIndexFollowsPosition() {
        val lines = LrcParser.parse("[00:01.00]a\n[00:03.00]b\n[00:05.00]c")
        assertEquals(-1, LrcParser.currentIndex(lines, 500))
        assertEquals(0, LrcParser.currentIndex(lines, 1_000))
        assertEquals(1, LrcParser.currentIndex(lines, 4_999))
        assertEquals(2, LrcParser.currentIndex(lines, 60_000))
        assertEquals(-1, LrcParser.currentIndex(LrcParser.parse("plain"), 1_000))
    }

    private class Bytes(private val data: ByteArray) : ByteSource {
        var reads = 0
        override fun read(offset: Long, length: Int): ByteArray {
            reads++
            if (offset >= data.size) return ByteArray(0)
            return data.copyOfRange(offset.toInt(), minOf(data.size, (offset + length).toInt()))
        }
    }

    private fun syncsafe(n: Int) = byteArrayOf(((n shr 21) and 0x7F).toByte(), ((n shr 14) and 0x7F).toByte(), ((n shr 7) and 0x7F).toByte(), (n and 0x7F).toByte())
    private fun be32(n: Int) = byteArrayOf((n shr 24).toByte(), (n shr 16).toByte(), (n shr 8).toByte(), n.toByte())
    private fun le32(n: Int) = byteArrayOf(n.toByte(), (n shr 8).toByte(), (n shr 16).toByte(), (n shr 24).toByte())
    private fun bytes(vararg parts: ByteArray) = ByteArrayOutputStream().apply { parts.forEach { write(it) } }.toByteArray()

    private fun id3v24(vararg frames: ByteArray): ByteArray {
        val body = bytes(*frames)
        return bytes("ID3".toByteArray(), byteArrayOf(4, 0, 0), syncsafe(body.size), body, ByteArray(64))
    }

    private fun frame24(id: String, payload: ByteArray) = bytes(id.toByteArray(), syncsafe(payload.size), byteArrayOf(0, 0), payload)

    @Test fun readsId3UsltInUtf8AndUtf16() {
        val text = "[00:01.00]你好"
        val utf8 = frame24("USLT", bytes(byteArrayOf(3), "chi".toByteArray(), byteArrayOf(0), text.toByteArray()))
        val cover = frame24("APIC", ByteArray(5000))
        assertEquals(text, EmbeddedLyrics.read(Bytes(id3v24(cover, utf8))))

        val utf16 = frame24("USLT", bytes(byteArrayOf(1), "eng".toByteArray(), byteArrayOf(0xFF.toByte(), 0xFE.toByte(), 0, 0),
            byteArrayOf(0xFF.toByte(), 0xFE.toByte()), text.toByteArray(Charsets.UTF_16LE)))
        assertEquals(text, EmbeddedLyrics.read(Bytes(id3v24(utf16))))
    }

    @Test fun readsId3v23TxxxLyrics() {
        val payload = bytes(byteArrayOf(3), "LYRICS".toByteArray(), byteArrayOf(0), "歌词".toByteArray())
        val frame = bytes("TXXX".toByteArray(), be32(payload.size), byteArrayOf(0, 0), payload)
        val tag = bytes("ID3".toByteArray(), byteArrayOf(3, 0, 0), syncsafe(frame.size), frame)
        assertEquals("歌词", EmbeddedLyrics.read(Bytes(tag)))
    }

    @Test fun readsFlacVorbisCommentAfterAPicture() {
        val comments = listOf("TITLE=晴天", "lyrics=[00:01.00]故事的小黄花").map { it.toByteArray() }
        val vendor = "ref".toByteArray()
        val vorbis = bytes(le32(vendor.size), vendor, le32(comments.size), *comments.map { bytes(le32(it.size), it) }.toTypedArray())
        val streamInfo = bytes(byteArrayOf(0, 0, 0, 34), ByteArray(34))
        val picture = bytes(byteArrayOf(6, 0x01, 0x86.toByte(), 0xA0.toByte()), ByteArray(100_000))
        val comment = bytes(byteArrayOf((0x80 or 4).toByte(), 0, (vorbis.size shr 8).toByte(), vorbis.size.toByte()), vorbis)
        val source = Bytes(bytes("fLaC".toByteArray(), streamInfo, picture, comment, ByteArray(10)))
        assertEquals("[00:01.00]故事的小黄花", EmbeddedLyrics.read(source))
    }

    @Test fun readsMp4LyrAtom() {
        fun box(type: String, vararg children: ByteArray): ByteArray {
            val body = bytes(*children)
            return bytes(be32(body.size + 8), type.toByteArray(Charsets.ISO_8859_1), body)
        }
        val data = box("data", be32(1), be32(0), "mp4 lyrics".toByteArray())
        val ilst = box("ilst", box("©nam", box("data", be32(1), be32(0), "t".toByteArray())), box("©lyr", data))
        val meta = bytes(be32(8 + 4 + ilst.size), "meta".toByteArray(), ByteArray(4), ilst)
        val moov = box("moov", box("mvhd", ByteArray(20)), box("udta", meta))
        val file = bytes(box("ftyp", "M4A ".toByteArray()), box("mdat", ByteArray(2000)), moov)
        assertEquals("mp4 lyrics", EmbeddedLyrics.read(Bytes(file)))
    }

    @Test fun fileWithoutLyricsGivesNull() {
        assertNull(EmbeddedLyrics.read(Bytes(id3v24(frame24("TIT2", bytes(byteArrayOf(3), "t".toByteArray()))))))
        assertNull(EmbeddedLyrics.read(Bytes(ByteArray(100))))
    }
}
