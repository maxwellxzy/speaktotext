package com.speaktotext.android.protocol

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder

class FrameCodecTest {

    @Test
    fun `encode and decode single frame with Big-Endian header`() {
        val payload = "{\"token\":\"abc\"}".toByteArray(Charsets.UTF_8)
        val encoded = FrameCodec.encode(MsgType.AUTH, payload)

        assertEquals(7 + payload.size, encoded.size)
        assertEquals(0x53.toByte(), encoded[0])
        assertEquals(0x54.toByte(), encoded[1])
        assertEquals(0x01.toByte(), encoded[2])

        val decodedLen = ByteBuffer.wrap(encoded, 3, 4).order(ByteOrder.BIG_ENDIAN).int
        assertEquals(payload.size, decodedLen)

        val decoder = FrameDecoder()
        val frames = decoder.feed(encoded)
        assertEquals(1, frames.size)
        assertEquals(MsgType.AUTH, frames[0].type)
        assertArrayEquals(payload, frames[0].payload)
    }

    @Test
    fun `decode sticky frames in single chunk`() {
        val f1 = FrameCodec.encode(MsgType.AUDIO_START, "{\"sampleRate\":16000}".toByteArray())
        val pcm = ByteArray(640) { (it % 127).toByte() }
        val f2 = FrameCodec.encode(MsgType.AUDIO_PCM, pcm)
        val f3 = FrameCodec.encode(MsgType.AUDIO_END)

        val combined = f1 + f2 + f3
        val decoder = FrameDecoder()
        val decoded = decoder.feed(combined)

        assertEquals(3, decoded.size)
        assertEquals(MsgType.AUDIO_START, decoded[0].type)
        assertEquals(MsgType.AUDIO_PCM, decoded[1].type)
        assertArrayEquals(pcm, decoded[1].payload)
        assertEquals(MsgType.AUDIO_END, decoded[2].type)
        assertEquals(0, decoded[2].payload.size)
    }

    @Test
    fun `decode fragmented byte-by-byte partial frames`() {
        val f1 = FrameCodec.encode(MsgType.TEXT_PARTIAL, "{\"volatile\":\"hello\"}".toByteArray())
        val f2 = FrameCodec.encode(MsgType.AUDIO_CANCEL)
        val stream = f1 + f2

        val decoder = FrameDecoder()
        val collected = mutableListOf<Frame>()
        for (b in stream) {
            collected.addAll(decoder.feed(byteArrayOf(b)))
        }

        assertEquals(2, collected.size)
        assertEquals(MsgType.TEXT_PARTIAL, collected[0].type)
        assertEquals("{\"volatile\":\"hello\"}", String(collected[0].payload, Charsets.UTF_8))
        assertEquals(MsgType.AUDIO_CANCEL, collected[1].type)
    }

    @Test
    fun `resync after garbage bytes and split magic`() {
        val noise = byteArrayOf(0x00, 0x11, 0x53, 0x00, 0xFF.toByte())
        val valid = FrameCodec.encode(MsgType.TEXT_FINAL, "{\"final\":\"ok\"}".toByteArray())

        val decoder = FrameDecoder()
        assertTrue(decoder.feed(noise).isEmpty())

        // Split magic across two feeds: 'S' then 'T' + rest
        assertTrue(decoder.feed(valid.copyOfRange(0, 1)).isEmpty())
        val out = decoder.feed(valid.copyOfRange(1, valid.size))
        assertEquals(1, out.size)
        assertEquals(MsgType.TEXT_FINAL, out[0].type)
        assertEquals("{\"final\":\"ok\"}", String(out[0].payload, Charsets.UTF_8))
    }

    @Test
    fun `reject oversized frame over 4MB`() {
        val badHeader = ByteBuffer.allocate(7).order(ByteOrder.BIG_ENDIAN)
            .put(FrameCodec.MAGIC_0)
            .put(FrameCodec.MAGIC_1)
            .put(MsgType.AUDIO_PCM.code)
            .putInt(FrameCodec.MAX_PAYLOAD_SIZE + 1)
            .array()

        val decoder = FrameDecoder()
        assertThrows(FrameCodecException::class.java) {
            decoder.feed(badHeader)
        }

        // Subsequent valid frame should still decode cleanly
        val valid = FrameCodec.encode(MsgType.HEARTBEAT, FrameCodec.encodeHeartbeatPayload(123456789L))
        val recovered = decoder.feed(valid)
        assertEquals(1, recovered.size)
        assertEquals(MsgType.HEARTBEAT, recovered[0].type)
        assertEquals(123456789L, FrameCodec.decodeHeartbeatPayload(recovered[0].payload))
    }

    @Test
    fun `encode rejects payload over 4MB`() {
        val tooBig = ByteArray(FrameCodec.MAX_PAYLOAD_SIZE + 1)
        assertThrows(IllegalArgumentException::class.java) {
            FrameCodec.encode(MsgType.AUDIO_PCM, tooBig)
        }
    }

    @Test
    fun `heartbeat payload roundtrip`() {
        val nanos = 987654321012345L
        val payload = FrameCodec.encodeHeartbeatPayload(nanos)
        assertEquals(8, payload.size)
        assertEquals(nanos, FrameCodec.decodeHeartbeatPayload(payload))
        assertNull(FrameCodec.decodeHeartbeatPayload(ByteArray(4)))
    }

    @Test
    fun `unknown msg type is skipped without breaking stream`() {
        val unknown = ByteBuffer.allocate(10).order(ByteOrder.BIG_ENDIAN)
            .put(FrameCodec.MAGIC_0)
            .put(FrameCodec.MAGIC_1)
            .put(0x55.toByte())
            .putInt(3)
            .put(byteArrayOf(1, 2, 3))
            .array()
        val next = FrameCodec.encode(MsgType.ERROR, "{\"code\":\"E1\"}".toByteArray())

        val decoder = FrameDecoder()
        val decoded = decoder.feed(unknown + next)
        assertEquals(1, decoded.size)
        assertEquals(MsgType.ERROR, decoded[0].type)
    }
}
