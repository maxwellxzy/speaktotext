@preconcurrency import AVFoundation
import Foundation

public enum VoiceprintError: LocalizedError, Sendable {
    case microphonePermissionDenied
    case audioFormatUnsupported
    case alreadyRecording
    case recordingTooShort(Double)
    case invalidWAV(String)
    case ioFailed(String)

    public var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            return "未获得麦克风权限，请在「系统设置 → 隐私与安全性 → 麦克风」允许 SpeakToText"
        case .audioFormatUnsupported:
            return "麦克风音频格式无法转换为 16kHz 单声道 PCM"
        case .alreadyRecording:
            return "正在录制声纹，请稍候完成"
        case .recordingTooShort(let sec):
            return String(format: "录制时长不足（%.1fs），请至少录制 3.0 秒本人朗读声音", sec)
        case .invalidWAV(let reason):
            return "声纹 WAV 无效：\(reason)"
        case .ioFailed(let reason):
            return "声纹保存失败：\(reason)"
        }
    }
}

/// Validates, writes, and records 16kHz / 16-bit Signed LE / Mono WAV voiceprints (>= 3.0s).
public final class VoiceprintRecorder: @unchecked Sendable {
    public static let targetSampleRate: Double = 16_000
    public static let minimumDurationSeconds: Double = 3.0
    public static let defaultRecordDurationSeconds: Double = 4.0

    private let stateLock = NSLock()
    private var engine: AVAudioEngine?
    private var isRecording = false

    public init() {}

    // MARK: - Shared WAV Codec Helpers

    /// Encodes raw 16-bit Signed LE PCM bytes into a standard 44-byte RIFF/WAVE payload.
    public static func wavData(
        fromPCM16 pcm: Data,
        sampleRate: Int = 16_000,
        channels: Int = 1,
        bitsPerSample: Int = 16
    ) -> Data {
        let byteRate = sampleRate * channels * (bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataSize = UInt32(pcm.count)
        let riffSize = UInt32(36) &+ dataSize

        var header = Data(capacity: 44 + pcm.count)
        header.append(contentsOf: "RIFF".utf8)
        header.appendUInt32LE(riffSize)
        header.append(contentsOf: "WAVE".utf8)
        header.append(contentsOf: "fmt ".utf8)
        header.appendUInt32LE(16) // PCM subchunk size
        header.appendUInt16LE(1)  // AudioFormat = 1 (PCM)
        header.appendUInt16LE(UInt16(channels))
        header.appendUInt32LE(UInt32(sampleRate))
        header.appendUInt32LE(UInt32(byteRate))
        header.appendUInt16LE(UInt16(blockAlign))
        header.appendUInt16LE(UInt16(bitsPerSample))
        header.append(contentsOf: "data".utf8)
        header.appendUInt32LE(dataSize)
        header.append(pcm)
        return header
    }

    /// Parses a PCM16 RIFF/WAVE buffer into normalized Float32 [-1, 1] mono samples (downmixing stereo if needed).
    public static func parsePCM16FromWAV(_ data: Data) throws -> (samples: [Float], sampleRate: Int, durationSeconds: Double) {
        guard data.count >= 44 else {
            throw VoiceprintError.invalidWAV("文件过小")
        }
        guard String(data: data.subdata(in: 0..<4), encoding: .ascii) == "RIFF",
              String(data: data.subdata(in: 8..<12), encoding: .ascii) == "WAVE" else {
            throw VoiceprintError.invalidWAV("缺少 RIFF/WAVE 文件头")
        }

        var offset = 12
        var sampleRate = 0
        var channels = 0
        var bitsPerSample = 0
        var audioFormat: UInt16 = 0
        var pcmRange: Range<Int>?

        while offset + 8 <= data.count {
            let chunkID = String(data: data.subdata(in: offset..<(offset + 4)), encoding: .ascii) ?? ""
            let chunkSize = Int(data.readUInt32LE(at: offset + 4))
            let bodyStart = offset + 8
            let bodyEnd = min(data.count, bodyStart + chunkSize)

            if chunkID == "fmt ", bodyEnd - bodyStart >= 16 {
                audioFormat = data.readUInt16LE(at: bodyStart)
                channels = Int(data.readUInt16LE(at: bodyStart + 2))
                sampleRate = Int(data.readUInt32LE(at: bodyStart + 4))
                bitsPerSample = Int(data.readUInt16LE(at: bodyStart + 14))
            } else if chunkID == "data" {
                pcmRange = bodyStart..<bodyEnd
                break
            }

            let paddedSize = chunkSize + (chunkSize % 2)
            offset = bodyStart + paddedSize
        }

        guard audioFormat == 1, bitsPerSample == 16, channels >= 1, sampleRate > 0 else {
            throw VoiceprintError.invalidWAV("仅支持 16-bit PCM WAV（当前 format=\(audioFormat), bits=\(bitsPerSample), ch=\(channels), sr=\(sampleRate)）")
        }
        guard let pcmRange else {
            throw VoiceprintError.invalidWAV("缺少 data 音频块")
        }

        let bytes = data[pcmRange]
        let frameStride = channels * 2
        let frameCount = bytes.count / frameStride
        guard frameCount > 0 else {
            throw VoiceprintError.invalidWAV("音频帧数为 0")
        }

        var samples = [Float]()
        samples.reserveCapacity(frameCount)
        bytes.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            let int16Ptr = base.assumingMemoryBound(to: Int16.self)
            for f in 0..<frameCount {
                if channels == 1 {
                    let s = Int16(littleEndian: int16Ptr[f])
                    samples.append(Float(s) / 32768.0)
                } else {
                    var sum: Float = 0
                    for c in 0..<channels {
                        let s = Int16(littleEndian: int16Ptr[f * channels + c])
                        sum += Float(s) / 32768.0
                    }
                    samples.append(sum / Float(channels))
                }
            }
        }

        let duration = Double(frameCount) / Double(sampleRate)
        return (samples, sampleRate, duration)
    }

    /// Validates whether `url` points to a readable PCM16 WAV with duration >= 3.0s.
    public static func validateVoiceprintWAV(at url: URL) -> (valid: Bool, durationSeconds: Double) {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let parsed = try? parsePCM16FromWAV(data) else {
            return (false, 0)
        }
        return (parsed.durationSeconds >= minimumDurationSeconds, parsed.durationSeconds)
    }

    @discardableResult
    public static func deleteVoiceprint(at url: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return true }
        do {
            try fm.removeItem(at: url)
            return true
        } catch {
            return false
        }
    }

    public static func ensureMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    // MARK: - Live 4s Microphone Recording

    private func tryBeginRecording() -> Bool {
        stateLock.withLock {
            if isRecording { return false }
            isRecording = true
            return true
        }
    }

    private func endRecordingState() {
        stateLock.withLock {
            isRecording = false
        }
    }

    private func setActiveEngine(_ audioEngine: AVAudioEngine?) {
        stateLock.withLock {
            self.engine = audioEngine
        }
    }

    /// Records `durationSeconds` (default 4.0s) of 16kHz/16-bit LE/Mono PCM and atomically replaces `destinationURL`.
    public func recordVoiceprint(
        to destinationURL: URL,
        durationSeconds: Double = VoiceprintRecorder.defaultRecordDurationSeconds,
        onProgress: @escaping @Sendable (_ progress: Double, _ level: Float) -> Void
    ) async throws -> Double {
        let authorized = await Self.ensureMicrophonePermission()
        guard authorized else {
            throw VoiceprintError.microphonePermissionDenied
        }

        guard tryBeginRecording() else {
            throw VoiceprintError.alreadyRecording
        }

        defer {
            stopEngine()
            endRecordingState()
        }

        let audioEngine = AVAudioEngine()
        let inputNode = audioEngine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: true
        ), let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw VoiceprintError.audioFormatUnsupported
        }

        let targetByteCount = Int(durationSeconds * Self.targetSampleRate) * 2
        let capture = CaptureAccumulator(targetByteCount: targetByteCount)

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, _ in
            let ratio = Self.targetSampleRate / inputFormat.sampleRate
            let capacity = AVAudioFrameCount(max(1, Double(buffer.frameLength) * ratio + 64))
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }

            var error: NSError?
            let oneShot = OneShotPCMInput(buffer: buffer)
            converter.convert(to: outBuf, error: &error) { _, outStatus in
                if let next = oneShot.take() {
                    outStatus.pointee = .haveData
                    return next
                }
                outStatus.pointee = .noDataNow
                return nil
            }

            guard error == nil, outBuf.frameLength > 0, let int16Ptr = outBuf.int16ChannelData?[0] else {
                return
            }

            let count = Int(outBuf.frameLength)
            let chunk = Data(bytes: int16Ptr, count: count * MemoryLayout<Int16>.size)
            let level = Self.computeLevel(int16Ptr: int16Ptr, count: count)
            let progress = capture.append(chunk)
            onProgress(progress, level)
        }

        setActiveEngine(audioEngine)

        audioEngine.prepare()
        try audioEngine.start()

        let deadline = Date().addingTimeInterval(durationSeconds + 1.2)
        while !capture.isComplete && Date() < deadline {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(40))
        }

        stopEngine()

        let pcm = capture.snapshotPCM()
        let actualDuration = Double(pcm.count / 2) / Self.targetSampleRate
        guard actualDuration >= Self.minimumDurationSeconds else {
            throw VoiceprintError.recordingTooShort(actualDuration)
        }

        let wav = Self.wavData(fromPCM16: pcm, sampleRate: Int(Self.targetSampleRate), channels: 1, bitsPerSample: 16)
        let dir = destinationURL.deletingLastPathComponent()
        let tmpURL = dir.appendingPathComponent(".voiceprint-\(UUID().uuidString).wav.tmp")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try wav.write(to: tmpURL, options: .atomic)
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: tmpURL, to: destinationURL)
        } catch {
            try? FileManager.default.removeItem(at: tmpURL)
            throw VoiceprintError.ioFailed(error.localizedDescription)
        }

        return actualDuration
    }

    private func stopEngine() {
        stateLock.lock()
        let activeEngine = engine
        engine = nil
        stateLock.unlock()

        if let activeEngine {
            activeEngine.inputNode.removeTap(onBus: 0)
            activeEngine.stop()
        }
    }

    private static func computeLevel(int16Ptr: UnsafePointer<Int16>, count: Int) -> Float {
        guard count > 0 else { return 0 }
        var sumSq: Float = 0
        for i in 0..<count {
            let s = Float(int16Ptr[i]) / 32768.0
            sumSq += s * s
        }
        let rms = sqrt(sumSq / Float(count))
        return min(1.0, rms * 5.0)
    }
}

private final class OneShotPCMInput: @unchecked Sendable {
    private let buffer: AVAudioPCMBuffer
    private var taken = false

    init(buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func take() -> AVAudioPCMBuffer? {
        guard !taken else { return nil }
        taken = true
        return buffer
    }
}

private final class CaptureAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private let targetByteCount: Int
    private var buffer = Data()

    init(targetByteCount: Int) {
        self.targetByteCount = targetByteCount
        self.buffer.reserveCapacity(targetByteCount)
    }

    func append(_ chunk: Data) -> Double {
        lock.lock()
        defer { lock.unlock() }
        if buffer.count < targetByteCount {
            let remaining = targetByteCount - buffer.count
            buffer.append(chunk.prefix(remaining))
        }
        return min(1.0, Double(buffer.count) / Double(max(1, targetByteCount)))
    }

    var isComplete: Bool {
        lock.lock()
        defer { lock.unlock() }
        return buffer.count >= targetByteCount
    }

    func snapshotPCM() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return buffer
    }
}

private extension Data {
    mutating func appendUInt16LE(_ v: UInt16) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendUInt32LE(_ v: UInt32) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    func readUInt16LE(at offset: Int) -> UInt16 {
        UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    func readUInt32LE(at offset: Int) -> UInt32 {
        UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }
}
