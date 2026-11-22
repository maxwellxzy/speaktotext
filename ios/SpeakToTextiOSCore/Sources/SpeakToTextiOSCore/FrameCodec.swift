import Foundation

public enum FrameCodecError: Error, Sendable, Equatable {
    case payloadTooLarge(Int)
    case unknownMsgType(UInt8)
    case badMagic
}

/// Stateful incremental binary frame encoder/decoder.
/// Wire format (Big-Endian): Magic(2B: 0x53, 0x54) + Type(1B) + Length(4B UInt32) + Payload(N B).
public struct FrameCodec: Sendable {
    private var buffer = Data()

    public init() {}

    /// Resets the internal accumulation buffer.
    public mutating func reset() {
        buffer.removeAll(keepingCapacity: false)
    }

    /// Number of buffered bytes awaiting completion.
    public var bufferedByteCount: Int {
        buffer.count
    }

    /// Encodes a frame into wire bytes.
    public static func encode(type: MsgType, payload: Data = Data()) throws -> Data {
        guard payload.count <= ProtocolConstants.maxPayloadSize else {
            throw FrameCodecError.payloadTooLarge(payload.count)
        }
        var data = Data(capacity: ProtocolConstants.headerSize + payload.count)
        data.append(ProtocolConstants.magic0)
        data.append(ProtocolConstants.magic1)
        data.append(type.rawValue)

        var bigEndianLength = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &bigEndianLength) { data.append(contentsOf: $0) }
        if !payload.isEmpty {
            data.append(payload)
        }
        return data
    }

    /// Encodes a `Codable` JSON payload frame.
    public static func encodeJSON<T: Encodable>(type: MsgType, value: T) throws -> Data {
        let jsonData = try JSONEncoder().encode(value)
        return try encode(type: type, payload: jsonData)
    }

    /// Encodes an 8-byte Big-Endian timestamp payload for `0x7F HEARTBEAT`.
    public static func encodeHeartbeatTimestamp(_ nanoseconds: UInt64) -> Data {
        var bigEndian = nanoseconds.bigEndian
        return withUnsafeBytes(of: &bigEndian) { Data($0) }
    }

    /// Decodes an 8-byte Big-Endian timestamp payload from `0x7F HEARTBEAT`, or `nil` if size != 8.
    public static func decodeHeartbeatTimestamp(_ payload: Data) -> UInt64? {
        guard payload.count == MemoryLayout<UInt64>.size else {
            return nil
        }
        var value: UInt64 = 0
        for byte in payload {
            value = (value << 8) | UInt64(byte)
        }
        return value
    }

    /// Computes round-trip latency in milliseconds (clamped to >= 1ms when positive or equal).
    public static func computeHeartbeatRTTMs(sentNanoseconds: UInt64, nowNanoseconds: UInt64) -> Int {
        guard nowNanoseconds >= sentNanoseconds else {
            return 1
        }
        let elapsedNs = nowNanoseconds - sentNanoseconds
        let ms = Int(elapsedNs / 1_000_000)
        return max(1, ms)
    }

    /// Appends incoming stream bytes and extracts all complete frames.
    /// Re-synchronizes on bad magic bytes and rejects oversized frames (> 4 MB).
    public mutating func append(_ chunk: Data) throws -> [ProtocolFrame] {
        if !chunk.isEmpty {
            buffer.append(chunk)
        }
        var frames: [ProtocolFrame] = []

        while true {
            if !resyncToMagic() {
                break
            }

            guard buffer.count >= ProtocolConstants.headerSize else {
                break
            }

            let base = buffer.startIndex
            let typeRaw = buffer[base + 2]
            let b0 = UInt32(buffer[base + 3])
            let b1 = UInt32(buffer[base + 4])
            let b2 = UInt32(buffer[base + 5])
            let b3 = UInt32(buffer[base + 6])
            let length = (b0 << 24) | (b1 << 16) | (b2 << 8) | b3

            if length > UInt32(ProtocolConstants.maxPayloadSize) {
                buffer.removeFirst(ProtocolConstants.headerSize)
                throw FrameCodecError.payloadTooLarge(Int(length))
            }

            let totalSize = ProtocolConstants.headerSize + Int(length)
            guard buffer.count >= totalSize else {
                break
            }

            let payloadStart = base + ProtocolConstants.headerSize
            let payloadEnd = base + totalSize
            let payload = length == 0 ? Data() : Data(buffer[payloadStart..<payloadEnd])
            buffer.removeFirst(totalSize)

            guard let msgType = MsgType(rawValue: typeRaw) else {
                throw FrameCodecError.unknownMsgType(typeRaw)
            }
            frames.append(ProtocolFrame(type: msgType, payload: payload))
        }

        return frames
    }

    /// Advances buffer until `0x53 0x54` is at index 0 (or at most 1 trailing `0x53` remains).
    private mutating func resyncToMagic() -> Bool {
        while buffer.count >= 2 {
            let start = buffer.startIndex
            if buffer[start] == ProtocolConstants.magic0 && buffer[start + 1] == ProtocolConstants.magic1 {
                return true
            }
            if let nextS = buffer.dropFirst().firstIndex(of: ProtocolConstants.magic0) {
                let offset = buffer.distance(from: start, to: nextS)
                buffer.removeFirst(offset)
            } else {
                buffer.removeAll(keepingCapacity: true)
                return false
            }
        }
        return false
    }
}
