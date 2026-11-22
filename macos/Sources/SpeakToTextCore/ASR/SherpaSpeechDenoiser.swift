import CSherpaOnnx
import Foundation

public enum SpeechDenoiserError: LocalizedError, Sendable {
    case modelMissing(String)
    case voiceprintNotEnrolled
    case failedToCreate(NoiseMode)
    case voiceprintLoadFailed(String)

    public var errorDescription: String? {
        switch self {
        case .modelMissing(let detail):
            return "降噪模型文件缺失：\(detail)"
        case .voiceprintNotEnrolled:
            return "「仅限本人」声纹锁定需要至少 3 秒本人声纹样本，请先在「控制台」或「连接与权限」录制声纹"
        case .failedToCreate(let mode):
            return "初始化降噪器失败（模式：\(mode.displayName)）"
        case .voiceprintLoadFailed(let reason):
            return "加载本人声纹失败：\(reason)"
        }
    }
}

public struct DenoisedChunkResult: Sendable {
    public let pcm16: Data
    public let rawRMS: Float
    public let denoisedRMS: Float
}

/// Real-time 16kHz PCM speech denoiser & speaker isolator backed by `sherpa-onnx` C-API.
///
/// - `.off`: zero overhead pass-through (no model loaded)
/// - `.general`: GTCRN (`num_threads = 1`)
/// - `.personal`: VoxLock (`num_threads = 4`, strict `>= 3.0s` pre-enrolled voiceprint required)
public actor SherpaSpeechDenoiser {
    /// Post-VoxLock silence gate threshold for engines without built-in VAD (Apple Speech / Cloud ASR).
    /// Benchmarks show VoxLock attenuates interferer speech by ~28 dB (RMS ~0.004 vs target ~0.04+).
    public static let personalEnergyGateThreshold: Float = 0.012
    private static let sampleRate: Int32 = 16_000

    private final class NativeHandle: @unchecked Sendable {
        let pointer: OpaquePointer
        init(pointer: OpaquePointer) {
            self.pointer = pointer
        }
        deinit {
            SherpaOnnxDestroyOnlineSpeechDenoiser(pointer)
        }
    }

    private let modelManager: SherpaModelManager
    private var loadedMode: NoiseMode = .off
    private var loadedVoiceprintMtime: Date?
    private var handle: NativeHandle?

    public init(modelManager: SherpaModelManager = .shared) {
        self.modelManager = modelManager
    }

    public func currentLoadedMode() -> NoiseMode {
        loadedMode
    }

    public func unload() {
        handle = nil
        loadedMode = .off
        loadedVoiceprintMtime = nil
    }

    /// Ensures the requested noise mode is loaded (or unloaded for `.off`) and resets streaming state for a new session.
    public func prepareForSession(mode: NoiseMode, voiceprintURL: URL? = nil) throws {
        if mode == .off {
            unload()
            return
        }

        if case .missing(let files) = modelManager.denoiserStatus(for: mode) {
            throw SpeechDenoiserError.modelMissing(files.joined(separator: ", "))
        }

        let resolvedVoiceprintURL = voiceprintURL ?? modelManager.voiceprintURL
        var targetMtime: Date?

        if mode == .personal {
            let validation = VoiceprintRecorder.validateVoiceprintWAV(at: resolvedVoiceprintURL)
            guard validation.valid else {
                throw SpeechDenoiserError.voiceprintNotEnrolled
            }
            if let attrs = try? FileManager.default.attributesOfItem(atPath: resolvedVoiceprintURL.path) {
                targetMtime = attrs[.modificationDate] as? Date
            }
        }

        let needsReload: Bool
        if loadedMode != mode || handle == nil {
            needsReload = true
        } else if mode == .personal && loadedVoiceprintMtime != targetMtime {
            needsReload = true
        } else {
            needsReload = false
        }

        if needsReload {
            try load(mode: mode, voiceprintURL: resolvedVoiceprintURL, voiceprintMtime: targetMtime)
        } else if let handle {
            SherpaOnnxOnlineSpeechDenoiserReset(handle.pointer)
        }
    }

    /// Processes a 16kHz / 16-bit Signed LE / Mono PCM chunk.
    /// Note: Both GTCRN and VoxLock buffer 512 samples (32ms), so initial 20ms frames may return empty `pcm16`.
    public func processPCM16(_ data: Data) -> DenoisedChunkResult {
        let rawRMS = Self.pcm16RMS(data)
        guard let handle, loadedMode != .off, !data.isEmpty else {
            return DenoisedChunkResult(pcm16: data, rawRMS: rawRMS, denoisedRMS: rawRMS)
        }

        let floats = Self.pcm16DataToFloats(data)
        guard !floats.isEmpty else {
            return DenoisedChunkResult(pcm16: Data(), rawRMS: rawRMS, denoisedRMS: 0)
        }

        let outPtr: UnsafePointer<SherpaOnnxDenoisedAudio>? = floats.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return nil }
            return SherpaOnnxOnlineSpeechDenoiserRun(
                handle.pointer,
                base,
                Int32(floats.count),
                Self.sampleRate
            )
        }

        defer {
            if let outPtr {
                SherpaOnnxDestroyDenoisedAudio(outPtr)
            }
        }

        guard let outPtr else {
            return DenoisedChunkResult(pcm16: Data(), rawRMS: rawRMS, denoisedRMS: 0)
        }

        let denoised = Self.floatsPointerToPCM16Data(
            samples: outPtr.pointee.samples,
            count: Int(outPtr.pointee.n)
        )
        let outRMS = Self.pcm16RMS(denoised)
        return DenoisedChunkResult(pcm16: denoised, rawRMS: rawRMS, denoisedRMS: outRMS)
    }

    /// Flushes buffered tail samples from the online denoiser and resets state for the next session.
    public func flush() -> Data {
        guard let handle, loadedMode != .off else {
            return Data()
        }

        let outPtr = SherpaOnnxOnlineSpeechDenoiserFlush(handle.pointer)
        defer {
            if let outPtr {
                SherpaOnnxDestroyDenoisedAudio(outPtr)
            }
            SherpaOnnxOnlineSpeechDenoiserReset(handle.pointer)
        }

        guard let outPtr else {
            return Data()
        }
        return Self.floatsPointerToPCM16Data(samples: outPtr.pointee.samples, count: Int(outPtr.pointee.n))
    }

    public func reset() {
        guard let handle else { return }
        SherpaOnnxOnlineSpeechDenoiserReset(handle.pointer)
    }

    // MARK: - Helpers

    public static func pcm16RMS(_ data: Data) -> Float {
        let sampleCount = data.count / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return 0 }
        return data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return 0 }
            let int16Ptr = base.assumingMemoryBound(to: Int16.self)
            var sumSq: Float = 0
            for i in 0..<sampleCount {
                let s = Float(Int16(littleEndian: int16Ptr[i])) / 32768.0
                sumSq += s * s
            }
            return sqrt(sumSq / Float(sampleCount))
        }
    }

    public static func silentPCM16(byteCount: Int) -> Data {
        Data(count: byteCount)
    }

    // MARK: - Native Loader

    private func load(mode: NoiseMode, voiceprintURL: URL, voiceprintMtime: Date?) throws {
        handle = nil
        loadedMode = .off
        loadedVoiceprintMtime = nil

        switch mode {
        case .off:
            return

        case .general:
            let modelPath = modelManager.paths.gtcrnOnnx.path
            let created: OpaquePointer? = modelPath.withCString { cModel in
                "cpu".withCString { cProvider in
                    var cfg = SherpaOnnxOnlineSpeechDenoiserConfig()
                    cfg.model.gtcrn.model = cModel
                    cfg.model.num_threads = 1
                    cfg.model.debug = 0
                    cfg.model.provider = cProvider
                    return SherpaOnnxCreateOnlineSpeechDenoiser(&cfg)
                }
            }
            guard let created else {
                throw SpeechDenoiserError.failedToCreate(.general)
            }
            self.handle = NativeHandle(pointer: created)
            self.loadedMode = .general
            self.loadedVoiceprintMtime = nil

        case .personal:
            let wavData: Data
            let parsed: (samples: [Float], sampleRate: Int, durationSeconds: Double)
            do {
                wavData = try Data(contentsOf: voiceprintURL)
                parsed = try VoiceprintRecorder.parsePCM16FromWAV(wavData)
                guard parsed.durationSeconds >= VoiceprintRecorder.minimumDurationSeconds else {
                    throw SpeechDenoiserError.voiceprintNotEnrolled
                }
            } catch let err as SpeechDenoiserError {
                throw err
            } catch {
                throw SpeechDenoiserError.voiceprintLoadFailed(error.localizedDescription)
            }

            let enrollPath = modelManager.paths.voxlockEnrollOnnx.path
            let chunkPath = modelManager.paths.voxlockChunkInt8Onnx.path

            let created: OpaquePointer? = enrollPath.withCString { cEnroll in
                chunkPath.withCString { cChunk in
                    "".withCString { cEmptySample in
                        "cpu".withCString { cProvider in
                            var cfg = SherpaOnnxOnlineSpeechDenoiserConfig()
                            cfg.model.voxlock.enroll_model = cEnroll
                            cfg.model.voxlock.chunk_model = cChunk
                            cfg.model.voxlock.voice_sample = cEmptySample
                            cfg.model.num_threads = 4
                            cfg.model.debug = 0
                            cfg.model.provider = cProvider
                            return SherpaOnnxCreateOnlineSpeechDenoiser(&cfg)
                        }
                    }
                }
            }
            guard let created else {
                throw SpeechDenoiserError.failedToCreate(.personal)
            }

            let native = NativeHandle(pointer: created)
            let rc: Int32 = parsed.samples.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return -1 }
                return SherpaOnnxOnlineSpeechDenoiserSetVoiceSample(
                    native.pointer,
                    base,
                    Int32(parsed.samples.count),
                    Int32(parsed.sampleRate)
                )
            }
            guard rc == 0 else {
                throw SpeechDenoiserError.voiceprintLoadFailed("VoxLock SetVoiceSample 返回错误码 \(rc)")
            }

            self.handle = native
            self.loadedMode = .personal
            self.loadedVoiceprintMtime = voiceprintMtime
        }
    }

    private static func pcm16DataToFloats(_ data: Data) -> [Float] {
        let count = data.count / MemoryLayout<Int16>.size
        guard count > 0 else { return [] }
        var floats = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            let int16Ptr = base.assumingMemoryBound(to: Int16.self)
            for i in 0..<count {
                floats[i] = Float(Int16(littleEndian: int16Ptr[i])) / 32768.0
            }
        }
        return floats
    }

    private static func floatsPointerToPCM16Data(samples: UnsafePointer<Float>?, count: Int) -> Data {
        guard let samples, count > 0 else { return Data() }
        var out = Data(count: count * MemoryLayout<Int16>.size)
        out.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            let int16Ptr = base.assumingMemoryBound(to: Int16.self)
            for i in 0..<count {
                let clamped = max(-1.0, min(1.0, samples[i]))
                let val = Int16((clamped * 32767.0).rounded())
                int16Ptr[i] = val.littleEndian
            }
        }
        return out
    }
}
