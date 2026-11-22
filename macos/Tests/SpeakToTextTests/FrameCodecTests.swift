import Foundation
import Testing
@testable import SpeakToTextCore

@Suite("FrameCodec Tests")
struct FrameCodecTests {
    @Test("Encode wire format uses Big-Endian ST header")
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

    @Test("Decode handles coalesced and byte-by-byte fragmented frames")
    func coalescedAndByteByByteFragmentedDecode() throws {
        let auth = AuthPayload(token: "abc", device: "Pixel 9", transport: "wifi")
        let f1 = try FrameCodec.encodeJSON(type: .auth, value: auth)
        let f2 = try FrameCodec.encode(type: .audioPCM, payload: Data(repeating: 0x2A, count: 640))
        let f3 = try FrameCodec.encode(type: .audioEnd, payload: Data())

        var combined = Data()
        combined.append(f1)
        combined.append(f2)
        combined.append(f3)

        var codecCoalesced = FrameCodec()
        let decodedAll = try codecCoalesced.append(combined)
        #expect(decodedAll.count == 3)
        #expect(decodedAll[0].type == .auth)
        #expect(decodedAll[1].type == .audioPCM)
        #expect(decodedAll[1].payload.count == 640)
        #expect(decodedAll[2].type == .audioEnd)
        #expect(decodedAll[2].payload.isEmpty)
        #expect(codecCoalesced.bufferedByteCount == 0)

        var codecStream = FrameCodec()
        var collected: [ProtocolFrame] = []
        for byte in combined {
            let out = try codecStream.append(Data([byte]))
            collected.append(contentsOf: out)
        }
        #expect(collected == decodedAll)
        #expect(codecStream.bufferedByteCount == 0)
    }

    @Test("Resyncs cleanly after corrupted prefix bytes")
    func resyncAfterCorruptedPrefixBytes() throws {
        let valid = try FrameCodec.encode(type: .heartbeat, payload: Data([1, 2, 3, 4, 5, 6, 7, 8]))
        var noisy = Data([0xFF, 0x00, 0x53, 0x99, 0x12])
        noisy.append(valid)

        var codec = FrameCodec()
        let frames = try codec.append(noisy)
        #expect(frames.count == 1)
        #expect(frames[0].type == .heartbeat)
        #expect(frames[0].payload == Data([1, 2, 3, 4, 5, 6, 7, 8]))
    }

    @Test("Rejects frames larger than 4MB on encode and decode")
    func rejectOversizedFrameOnEncodeAndDecode() {
        let oversized = Data(count: ProtocolConstants.maxPayloadSize + 1)
        #expect(throws: FrameCodecError.payloadTooLarge(ProtocolConstants.maxPayloadSize + 1)) {
            try FrameCodec.encode(type: .audioPCM, payload: oversized)
        }

        var header = Data([0x53, 0x54, MsgType.audioPCM.rawValue])
        var len = UInt32(5 * 1024 * 1024).bigEndian
        withUnsafeBytes(of: &len) { header.append(contentsOf: $0) }

        var codec = FrameCodec()
        #expect(throws: FrameCodecError.payloadTooLarge(5 * 1024 * 1024)) {
            try codec.append(header)
        }
    }

    @Test("Throws unknownMsgType and recovers for subsequent frames")
    func unknownMsgTypeThrows() throws {
        var raw = Data([0x53, 0x54, 0xEE, 0, 0, 0, 1, 0x41])
        var codec = FrameCodec()
        #expect(throws: FrameCodecError.unknownMsgType(0xEE)) {
            try codec.append(raw)
        }
        raw = try FrameCodec.encode(type: .audioCancel)
        let next = try codec.append(raw)
        #expect(next.map(\.type) == [.audioCancel])
    }

    @Test("Encodes and decodes CLIENT_TEXT_START / PARTIAL / FINAL frames (0x30/0x31/0x32)")
    func clientTextFramesRoundTrip() throws {
        let start = ClientTextStartPayload(
            speechMode: "zh_to_zh",
            liveInject: true,
            aiEnabled: false,
            presetId: "typo",
            source: "ios_speech_analyzer"
        )
        let partial = ClientTextPartialPayload(committed: "今天下午", volatile: "去开会")
        let final = ClientTextFinalPayload(text: "今天下午去开会。")

        var wire = Data()
        wire.append(try FrameCodec.encodeJSON(type: .clientTextStart, value: start))
        wire.append(try FrameCodec.encodeJSON(type: .clientTextPartial, value: partial))
        wire.append(try FrameCodec.encodeJSON(type: .clientTextFinal, value: final))

        var codec = FrameCodec()
        let frames = try codec.append(wire)
        #expect(frames.count == 3)
        #expect(frames[0].type == .clientTextStart)
        #expect(frames[1].type == .clientTextPartial)
        #expect(frames[2].type == .clientTextFinal)
        #expect(frames[0].type.rawValue == 0x30)
        #expect(frames[1].type.rawValue == 0x31)
        #expect(frames[2].type.rawValue == 0x32)

        let decodedStart = try JSONDecoder().decode(ClientTextStartPayload.self, from: frames[0].payload)
        let decodedPartial = try JSONDecoder().decode(ClientTextPartialPayload.self, from: frames[1].payload)
        let decodedFinal = try JSONDecoder().decode(ClientTextFinalPayload.self, from: frames[2].payload)
        #expect(decodedStart == start)
        #expect(decodedPartial == partial)
        #expect(decodedFinal == final)
    }
}
