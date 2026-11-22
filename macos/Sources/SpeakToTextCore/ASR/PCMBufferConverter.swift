@preconcurrency import AVFoundation
import Foundation

/// Converts incoming 16kHz / 16-bit Signed Little-Endian / Mono PCM frames
/// into the `AVAudioFormat` preferred by `SpeechAnalyzer`.
public final class PCMBufferConverter: @unchecked Sendable {
    public let sourceFormat: AVAudioFormat
    public let targetFormat: AVAudioFormat
    private let converter: AVAudioConverter?

    public init(targetFormat: AVAudioFormat) throws {
        guard let src = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16000,
            channels: 1,
            interleaved: true
        ) else {
            throw ASRError.audioFormatError("无法创建 16kHz Int16 源音频格式")
        }
        self.sourceFormat = src
        self.targetFormat = targetFormat

        if src == targetFormat {
            self.converter = nil
        } else {
            guard let conv = AVAudioConverter(from: src, to: targetFormat) else {
                throw ASRError.audioFormatError("无法创建 AVAudioConverter -> \(targetFormat)")
            }
            self.converter = conv
        }
    }

    public func convert(_ pcm16Data: Data) -> AVAudioPCMBuffer? {
        let bytesPerSample = 2
        let frameCount = AVAudioFrameCount(pcm16Data.count / bytesPerSample)
        guard frameCount > 0 else { return nil }

        guard let sourceBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: frameCount) else {
            return nil
        }
        sourceBuffer.frameLength = frameCount

        if let int16Ptr = sourceBuffer.int16ChannelData?[0] {
            pcm16Data.withUnsafeBytes { rawBytes in
                if let srcBase = rawBytes.baseAddress {
                    memcpy(int16Ptr, srcBase, Int(frameCount) * bytesPerSample)
                }
            }
        } else {
            return nil
        }

        guard let converter else {
            return sourceBuffer
        }

        let ratio = targetFormat.sampleRate / sourceFormat.sampleRate
        let outCapacity = AVAudioFrameCount(ceil(Double(frameCount) * ratio)) + 32
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
            return nil
        }

        nonisolated(unsafe) var consumed = false
        nonisolated(unsafe) let src = sourceBuffer
        var error: NSError?
        let status = converter.convert(to: outBuffer, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return src
        }

        if status == .error || error != nil || outBuffer.frameLength == 0 {
            return nil
        }
        return outBuffer
    }
}
