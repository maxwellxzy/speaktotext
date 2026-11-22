import Foundation
import Testing
@testable import SpeakToTextiOSCore

@Suite("AudioPCMChunker Tests")
struct AudioPCMChunkerTests {
    @Test("Slices irregular PCM chunks into exact 640-byte frames with remainder buffering")
    func slicesExact640ByteFrames() {
        var chunker = AudioPCMChunker()

        let c1 = Data(repeating: 0x11, count: 100)
        #expect(chunker.append(c1).isEmpty)
        #expect(chunker.bufferedByteCount == 100)

        let c2 = Data(repeating: 0x22, count: 540)
        let frames2 = chunker.append(c2)
        #expect(frames2.count == 1)
        #expect(frames2[0].count == 640)
        #expect(frames2[0].prefix(100) == c1)
        #expect(frames2[0].suffix(540) == c2)
        #expect(chunker.bufferedByteCount == 0)

        let c3 = Data(repeating: 0x33, count: 1300) // 2 * 640 + 20
        let frames3 = chunker.append(c3)
        #expect(frames3.count == 2)
        #expect(frames3.allSatisfy { $0.count == 640 })
        #expect(chunker.bufferedByteCount == 20)

        let paddedTail = chunker.flush(padWithSilence: true)
        #expect(paddedTail?.count == 640)
        #expect(paddedTail?.prefix(20) == Data(repeating: 0x33, count: 20))
        #expect(paddedTail?.suffix(620) == Data(repeating: 0x00, count: 620))
        #expect(chunker.bufferedByteCount == 0)
        #expect(chunker.flush() == nil)
    }

    @Test("Flush unpadded and reset behavior")
    func flushUnpaddedAndReset() {
        var chunker = AudioPCMChunker()
        _ = chunker.append(Data(repeating: 0x44, count: 300))
        let tail = chunker.flush(padWithSilence: false)
        #expect(tail?.count == 300)
        #expect(chunker.bufferedByteCount == 0)

        _ = chunker.append(Data(repeating: 0x55, count: 200))
        chunker.reset()
        #expect(chunker.bufferedByteCount == 0)
        #expect(chunker.flush() == nil)
    }

    @Test("RMS calculation for silence and active PCM signal")
    func rmsCalculation() {
        let silence = Data(repeating: 0, count: 640)
        #expect(AudioPCMChunker.computeRawRMS(pcm16LE: silence) == 0)
        #expect(AudioPCMChunker.computeNormalizedRMS(pcm16LE: silence) == 0)

        // Construct constant +16384 (~0.5 full scale) 16-bit LE samples
        var halfScale = Data(capacity: 640)
        for _ in 0..<320 {
            let sample = Int16(16384).littleEndian
            withUnsafeBytes(of: sample) { halfScale.append(contentsOf: $0) }
        }
        let raw = AudioPCMChunker.computeRawRMS(pcm16LE: halfScale)
        let norm = AudioPCMChunker.computeNormalizedRMS(pcm16LE: halfScale)
        #expect(abs(raw - 0.5) < 0.001)
        #expect(norm > 0.9 && norm <= 1.0)
    }
}
