import Foundation

/// Slices arbitrary 16kHz / 16-bit Signed LE / Mono PCM byte chunks into fixed 640-byte (20ms) frames
/// and computes normalized RMS amplitude for UI waveform visualization.
public struct AudioPCMChunker: Sendable {
    public static let sampleRate: Int = 16_000
    public static let channels: Int = 1
    public static let bitDepth: Int = 16
    public static let bytesPerSample: Int = 2
    public static let frameDurationMs: Int = 20
    public static let samplesPerFrame: Int = 320
    public static let frameByteCount: Int = 640

    private var remainder = Data()

    public init() {}

    /// Number of residual bytes currently buffered (always `< frameByteCount` after `append`).
    public var bufferedByteCount: Int {
        remainder.count
    }

    /// Resets any buffered remainder bytes.
    public mutating func reset() {
        remainder.removeAll(keepingCapacity: false)
    }

    /// Appends PCM bytes and returns zero or more exact 640-byte frames.
    public mutating func append(_ pcmChunk: Data) -> [Data] {
        guard !pcmChunk.isEmpty else { return [] }
        remainder.append(pcmChunk)

        var frames: [Data] = []
        let frameSize = Self.frameByteCount
        while remainder.count >= frameSize {
            let frame = Data(remainder.prefix(frameSize))
            remainder.removeFirst(frameSize)
            frames.append(frame)
        }
        return frames
    }

    /// Drains any leftover partial bytes at the end of a recording session.
    /// - Parameter padWithSilence: If `true` and remainder is non-empty, pads trailing bytes with zeros to 640 bytes.
    public mutating func flush(padWithSilence: Bool = false) -> Data? {
        guard !remainder.isEmpty else { return nil }
        var tail = remainder
        remainder.removeAll(keepingCapacity: false)
        if padWithSilence && tail.count < Self.frameByteCount {
            tail.append(Data(repeating: 0, count: Self.frameByteCount - tail.count))
        }
        return tail
    }

    /// Computes raw linear RMS in `[0.0, 1.0]` for 16-bit Signed Little-Endian PCM.
    public static func computeRawRMS(pcm16LE: Data) -> Float {
        let sampleCount = pcm16LE.count / bytesPerSample
        guard sampleCount > 0 else { return 0 }

        var sumSquares: Double = 0
        pcm16LE.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            for i in 0..<sampleCount {
                let lo = UInt16(bytes[i * 2])
                let hi = UInt16(bytes[i * 2 + 1]) << 8
                let sample = Int16(bitPattern: lo | hi)
                let normalized = Double(sample) / 32768.0
                sumSquares += normalized * normalized
            }
        }
        let rms = sqrt(sumSquares / Double(sampleCount))
        return Float(min(max(rms, 0.0), 1.0))
    }

    /// Computes a visually responsive normalized RMS level in `[0.0, 1.0]` for waveform UI.
    /// Uses dBFS mapping (-55 dBFS -> 0.0, -6 dBFS -> 1.0) so normal speech produces clear modulation.
    public static func computeNormalizedRMS(pcm16LE: Data) -> Float {
        let raw = computeRawRMS(pcm16LE: pcm16LE)
        guard raw > 1e-6 else { return 0 }
        let db = 20.0 * log10(Double(raw))
        let minDb = -55.0
        let maxDb = -6.0
        let scaled = (db - minDb) / (maxDb - minDb)
        return Float(min(max(scaled, 0.0), 1.0))
    }
}
