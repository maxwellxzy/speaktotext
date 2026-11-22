package com.speaktotext.android.protocol

import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Unified binary frame codec aligned byte-for-byte with macOS SpeakToText:
 *
 * Big-Endian 7-byte header:
 *   Magic (2B): 0x53, 0x54 ("ST")
 *   Type  (1B): UInt8 MsgType
 *   Length(4B): UInt32 payload length (max 4 MB)
 *   Payload(N B)
 */
enum class MsgType(val code: Byte) {
    AUTH(0x01),
    AUTH_OK(0x02),
    AUDIO_START(0x03),
    AUDIO_PCM(0x04),
    AUDIO_END(0x05),
    AUDIO_CANCEL(0x06),
    TEXT_PARTIAL(0x10),
    TEXT_AI_DELTA(0x11),
    TEXT_FINAL(0x12),
    ERROR(0x13),
    SYNC_CONFIG(0x20),
    HEARTBEAT(0x7F);

    companion object {
        private val byCode = entries.associateBy { it.code.toInt() and 0xFF }

        fun fromByte(byte: Byte): MsgType? = byCode[byte.toInt() and 0xFF]
    }
}

data class Frame(
    val type: MsgType,
    val payload: ByteArray = ByteArray(0)
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is Frame) return false
        return type == other.type && payload.contentEquals(other.payload)
    }

    override fun hashCode(): Int {
        var result = type.hashCode()
        result = 31 * result + payload.contentHashCode()
        return result
    }
}

class FrameCodecException(message: String) : Exception(message)

object FrameCodec {
    const val MAGIC_0: Byte = 0x53 // 'S'
    const val MAGIC_1: Byte = 0x54 // 'T'
    const val HEADER_SIZE: Int = 7
    const val MAX_PAYLOAD_SIZE: Int = 4 * 1024 * 1024 // 4 MB OOM guard

    /**
     * Encode a message into a Big-Endian binary frame.
     */
    fun encode(type: MsgType, payload: ByteArray = ByteArray(0)): ByteArray {
        require(payload.size <= MAX_PAYLOAD_SIZE) {
            "Payload size ${payload.size} exceeds max $MAX_PAYLOAD_SIZE bytes"
        }
        val buffer = ByteBuffer.allocate(HEADER_SIZE + payload.size).order(ByteOrder.BIG_ENDIAN)
        buffer.put(MAGIC_0)
        buffer.put(MAGIC_1)
        buffer.put(type.code)
        buffer.putInt(payload.size)
        if (payload.isNotEmpty()) {
            buffer.put(payload)
        }
        return buffer.array()
    }

    /**
     * Encode an 8-byte Big-Endian timestamp payload for HEARTBEAT (0x7F).
     */
    fun encodeHeartbeatPayload(nanos: Long): ByteArray {
        return ByteBuffer.allocate(8).order(ByteOrder.BIG_ENDIAN).putLong(nanos).array()
    }

    /**
     * Decode an 8-byte Big-Endian timestamp payload from HEARTBEAT (0x7F), or null if invalid size.
     */
    fun decodeHeartbeatPayload(payload: ByteArray): Long? {
        if (payload.size != 8) return null
        return ByteBuffer.wrap(payload).order(ByteOrder.BIG_ENDIAN).long
    }
}

/**
 * Stateful streaming decoder handling sticky frames, fragmented/partial frames,
 * magic resynchronization after stream noise, and max frame size protection.
 *
 * Not thread-safe; call from the single socket reader thread/coroutine or synchronize externally.
 */
class FrameDecoder {
    private var buffer = ByteArray(8192)
    private var length = 0

    fun reset() {
        length = 0
    }

    /**
     * Feed incoming bytes and return all complete decoded frames in order.
     * Throws [FrameCodecException] if a frame declares a payload exceeding [FrameCodec.MAX_PAYLOAD_SIZE].
     */
    fun feed(chunk: ByteArray, offset: Int = 0, count: Int = chunk.size): List<Frame> {
        if (count <= 0) return emptyList()
        append(chunk, offset, count)

        val frames = mutableListOf<Frame>()
        var cursor = 0

        while (true) {
            val available = length - cursor
            if (available < 2) break

            // Resync until we find MAGIC ("ST")
            if (buffer[cursor] != FrameCodec.MAGIC_0 || buffer[cursor + 1] != FrameCodec.MAGIC_1) {
                val nextMagic = findMagic(cursor + 1)
                if (nextMagic == -1) {
                    // Keep trailing byte if it matches MAGIC_0 so split magic across reads still works
                    cursor = if (buffer[length - 1] == FrameCodec.MAGIC_0) length - 1 else length
                    break
                } else {
                    cursor = nextMagic
                }
            }

            if (length - cursor < FrameCodec.HEADER_SIZE) {
                break
            }

            val typeByte = buffer[cursor + 2]
            val payloadLen = readUInt32BigEndian(buffer, cursor + 3)

            if (payloadLen > FrameCodec.MAX_PAYLOAD_SIZE.toLong()) {
                // Drop corrupted header so subsequent recovery is clean
                compact(cursor + 2)
                throw FrameCodecException(
                    "Frame payload length $payloadLen exceeds maximum ${FrameCodec.MAX_PAYLOAD_SIZE}"
                )
            }

            val totalFrameBytes = FrameCodec.HEADER_SIZE + payloadLen.toInt()
            if (length - cursor < totalFrameBytes) {
                break
            }

            val msgType = MsgType.fromByte(typeByte)
            if (msgType != null) {
                val payload = if (payloadLen > 0L) {
                    buffer.copyOfRange(
                        cursor + FrameCodec.HEADER_SIZE,
                        cursor + totalFrameBytes
                    )
                } else {
                    ByteArray(0)
                }
                frames.add(Frame(msgType, payload))
            }
            // Advance past complete frame (unknown MsgTypes are safely skipped for forward compatibility)
            cursor += totalFrameBytes
        }

        if (cursor > 0) {
            compact(cursor)
        }
        return frames
    }

    private fun append(chunk: ByteArray, offset: Int, count: Int) {
        val needed = length + count
        if (needed > buffer.size) {
            var newCap = buffer.size * 2
            while (newCap < needed) {
                newCap *= 2
            }
            buffer = buffer.copyOf(newCap)
        }
        System.arraycopy(chunk, offset, buffer, length, count)
        length = needed
    }

    private fun compact(consumed: Int) {
        val remaining = length - consumed
        if (remaining > 0) {
            System.arraycopy(buffer, consumed, buffer, 0, remaining)
        }
        length = remaining
        // Shrink excessively large temporary buffer after huge frames
        if (buffer.size > 65536 && length < 4096) {
            buffer = buffer.copyOf(8192)
        }
    }

    private fun findMagic(startFrom: Int): Int {
        var i = startFrom
        val limit = length - 1
        while (i < limit) {
            if (buffer[i] == FrameCodec.MAGIC_0 && buffer[i + 1] == FrameCodec.MAGIC_1) {
                return i
            }
            i++
        }
        return -1
    }

    private fun readUInt32BigEndian(buf: ByteArray, pos: Int): Long {
        val b0 = (buf[pos].toLong() and 0xFFL) shl 24
        val b1 = (buf[pos + 1].toLong() and 0xFFL) shl 16
        val b2 = (buf[pos + 2].toLong() and 0xFFL) shl 8
        val b3 = buf[pos + 3].toLong() and 0xFFL
        return b0 or b1 or b2 or b3
    }
}
