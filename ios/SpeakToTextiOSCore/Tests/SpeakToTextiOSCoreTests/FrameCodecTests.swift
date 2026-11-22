import Foundation
import Testing
@testable import SpeakToTextiOSCore

@Suite("FrameCodec Tests")
struct FrameCodecTests {
    @Test("Encode wire format uses 7-byte Big-Endian ST header")
    func encodeWireFormatBigEndian() throws {
        let pcm = Data([0x01, 0x02, 0x03, 0x04])
        let encoded = try FrameCodec.encode(type: .audioPCM, payload: pcm)

        #expect(encoded.count == 7 + 4)
        #expect(encoded[0] == 0x53) // 'S'
        #expect(encoded[1] == 0x54) // 'T'
        #expect(encoded[2] == MsgType.audioPCM.rawValue)
        #expect(encoded[3] == 0x00)
        #expect(encoded[4] == 0x00)
        #expect(encoded[5] == 0x00)
        #expect(encoded[6] == 0x04)
        #expect(Data(encoded.dropFirst(7)) == pcm)
    }

    @Test("Zero-length payload frames encode and decode cleanly")
    func emptyPayloadFrames() throws {
        let endFrame = try FrameCodec.encode(type: .audioEnd)
        let cancelFrame = try FrameCodec.encode(type: .audioCancel)
        #expect(endFrame == Data([0x53, 0x54, 0x05, 0x00, 0x00, 0x00, 0x00]))
        #expect(cancelFrame == Data([0x53, 0x54, 0x06, 0x00, 0x00, 0x00, 0x00]))

        var codec = FrameCodec()
        let decoded = try codec.append(endFrame + cancelFrame)
        #expect(decoded.count == 2)
        #expect(decoded[0] == ProtocolFrame(type: .audioEnd, payload: Data()))
        #expect(decoded[1] == ProtocolFrame(type: .audioCancel, payload: Data()))
    }

    @Test("Coalesced and byte-by-byte fragmented decode")
    func coalescedAndByteByByteFragmentedDecode() throws {
        let auth = AuthPayload(token: "pair-1234", device: "iPhone 13 Pro", transport: "wifi")
        let f1 = try FrameCodec.encodeJSON(type: .auth, value: auth)
        let f2 = try FrameCodec.encode(type: .audioPCM, payload: Data(repeating: 0x2A, count: 640))
        let f3 = try FrameCodec.encode(type: .audioEnd)

        var combined = Data()
        combined.append(f1)
        combined.append(f2)
        combined.append(f3)

        var coalescedCodec = FrameCodec()
        let all = try coalescedCodec.append(combined)
        #expect(all.count == 3)
        #expect(all[0].type == .auth)
        #expect(all[1].type == .audioPCM)
        #expect(all[1].payload.count == 640)
        #expect(all[2].type == .audioEnd)
        #expect(coalescedCodec.bufferedByteCount == 0)

        var byteCodec = FrameCodec()
        var collected: [ProtocolFrame] = []
        for byte in combined {
            let emitted = try byteCodec.append(Data([byte]))
            collected.append(contentsOf: emitted)
        }
        #expect(collected == all)
        #expect(byteCodec.bufferedByteCount == 0)
    }

    @Test("Bad magic bytes resynchronize to next ST frame")
    func badMagicResynchronizes() throws {
        let validFrame = try FrameCodec.encode(type: .audioEnd)
        var corrupted = Data([0x00, 0xFF, 0x53, 0x01, 0x53]) // includes stray 'S' before real "ST"
        corrupted.append(validFrame)

        var codec = FrameCodec()
        let frames = try codec.append(corrupted)
        #expect(frames.count == 1)
        #expect(frames[0].type == .audioEnd)
    }

    @Test("Rejects frames exceeding 4 MB max payload size")
    func rejectsOversizedFrame() throws {
        let oversized = UInt32(ProtocolConstants.maxPayloadSize + 1).bigEndian
        var header = Data([0x53, 0x54, MsgType.audioPCM.rawValue])
        withUnsafeBytes(of: oversized) { header.append(contentsOf: $0) }

        var codec = FrameCodec()
        #expect(throws: FrameCodecError.payloadTooLarge(ProtocolConstants.maxPayloadSize + 1)) {
            _ = try codec.append(header)
        }

        let tooLargePayload = Data(count: ProtocolConstants.maxPayloadSize + 1)
        #expect(throws: FrameCodecError.payloadTooLarge(ProtocolConstants.maxPayloadSize + 1)) {
            _ = try FrameCodec.encode(type: .audioPCM, payload: tooLargePayload)
        }
    }

    @Test("Heartbeat 8-byte Big-Endian timestamp encode/decode and RTT computation")
    func heartbeatRoundTripAndRTT() throws {
        let sentNs: UInt64 = 0x0102_0304_0506_0708
        let payload = FrameCodec.encodeHeartbeatTimestamp(sentNs)
        #expect(payload == Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08]))
        #expect(FrameCodec.decodeHeartbeatTimestamp(payload) == sentNs)
        #expect(FrameCodec.decodeHeartbeatTimestamp(Data([0x01, 0x02])) == nil)

        let encoded = try FrameCodec.encode(type: .heartbeat, payload: payload)
        var codec = FrameCodec()
        let decoded = try codec.append(encoded)
        #expect(decoded.count == 1)
        #expect(decoded[0].type == .heartbeat)
        #expect(FrameCodec.decodeHeartbeatTimestamp(decoded[0].payload) == sentNs)

        #expect(FrameCodec.computeHeartbeatRTTMs(sentNanoseconds: sentNs, nowNanoseconds: sentNs + 3_500_000) == 3)
        #expect(FrameCodec.computeHeartbeatRTTMs(sentNanoseconds: sentNs, nowNanoseconds: sentNs + 200_000) == 1)
    }

    @Test("All MsgType raw values match protocol specification")
    func allMsgTypesMatchProtocol() {
        #expect(MsgType.auth.rawValue == 0x01)
        #expect(MsgType.authOK.rawValue == 0x02)
        #expect(MsgType.audioStart.rawValue == 0x03)
        #expect(MsgType.audioPCM.rawValue == 0x04)
        #expect(MsgType.audioEnd.rawValue == 0x05)
        #expect(MsgType.audioCancel.rawValue == 0x06)
        #expect(MsgType.textPartial.rawValue == 0x10)
        #expect(MsgType.textAIDelta.rawValue == 0x11)
        #expect(MsgType.textFinal.rawValue == 0x12)
        #expect(MsgType.error.rawValue == 0x13)
        #expect(MsgType.syncConfig.rawValue == 0x20)
        #expect(MsgType.clientTextStart.rawValue == 0x30)
        #expect(MsgType.clientTextPartial.rawValue == 0x31)
        #expect(MsgType.clientTextFinal.rawValue == 0x32)
        #expect(MsgType.heartbeat.rawValue == 0x7F)
    }
}
