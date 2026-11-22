import CSherpaOnnx
import Foundation

/// On-device zero-Python streaming ASR powered by `sherpa-onnx` C-API:
/// `Silero VAD v4` -> `Streaming Paraformer Bilingual (zh/en) int8` -> `CT-Transformer int8` punctuation.
/// Keeps the 3 heavyweight ONNX models resident in memory after `warmUp()` while creating/destroying
/// lightweight `SherpaOnnxOnlineStream` instances per utterance (<1ms session startup).
public actor SherpaParaformerEngine: ASREngine {
    private final class NativeHandles: @unchecked Sendable {
        var vad: OpaquePointer?
        var recognizer: OpaquePointer?
        var punct: OpaquePointer?
        var activeStream: OpaquePointer?

        deinit {
            destroyActiveStream()
            if let punct {
                SherpaOnnxDestroyOfflinePunctuation(punct)
            }
            if let recognizer {
                SherpaOnnxDestroyOnlineRecognizer(recognizer)
            }
            if let vad {
                SherpaOnnxDestroyVoiceActivityDetector(vad)
            }
        }

        func destroyActiveStream() {
            if let activeStream {
                SherpaOnnxDestroyOnlineStream(activeStream)
                self.activeStream = nil
            }
        }
    }

    private let modelManager: SherpaModelManager
    private let handles = NativeHandles()

    private var vadWindowBuffer: [Float] = []
    private var preSpeechRing: [Float] = []
    private var speechDetectedInSession = false
    private var lastEmittedText = ""
    private var onPartialCallback: (@Sendable (ASRPartialResult) -> Void)?

    private static let sampleRate: Int32 = 16000
    private static let vadWindowSize: Int = 512
    private static let preSpeechMaxSamples: Int = 6400   // 0.4s lookback to preserve syllable onset
    private static let tailSilenceSamples: Int = 12_800  // 0.8s zero padding to flush lookahead tail

    public init(modelManager: SherpaModelManager = .shared) {
        self.modelManager = modelManager
    }

    public func warmUp(locale: Locale) async throws {
        try ensureResidentModelsLoaded()
    }

    public func startSession(
        locale: Locale,
        onPartial: @escaping @Sendable (ASRPartialResult) -> Void
    ) async throws {
        try ensureResidentModelsLoaded()

        handles.destroyActiveStream()
        if let vad = handles.vad {
            SherpaOnnxVoiceActivityDetectorReset(vad)
            SherpaOnnxVoiceActivityDetectorClear(vad)
        }

        guard let recognizer = handles.recognizer,
              let stream = SherpaOnnxCreateOnlineStream(recognizer) else {
            throw ASRError.engineFailure("SherpaOnnxCreateOnlineStream 返回空指针")
        }

        handles.activeStream = stream
        vadWindowBuffer.removeAll(keepingCapacity: true)
        preSpeechRing.removeAll(keepingCapacity: true)
        speechDetectedInSession = false
        lastEmittedText = ""
        onPartialCallback = onPartial
    }

    public func feedPCM16(_ data: Data) async {
        guard let stream = handles.activeStream,
              let recognizer = handles.recognizer,
              let vad = handles.vad,
              data.count >= 2 else {
            return
        }

        let floats = Self.pcm16LEToFloat(data)
        vadWindowBuffer.append(contentsOf: floats)

        while vadWindowBuffer.count >= Self.vadWindowSize {
            let window = Array(vadWindowBuffer.prefix(Self.vadWindowSize))
            vadWindowBuffer.removeFirst(Self.vadWindowSize)

            window.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                SherpaOnnxVoiceActivityDetectorAcceptWaveform(vad, base, Int32(Self.vadWindowSize))
            }

            // Drain VAD's internal segment queue so memory stays bounded.
            while SherpaOnnxVoiceActivityDetectorEmpty(vad) == 0 {
                if let seg = SherpaOnnxVoiceActivityDetectorFront(vad) {
                    SherpaOnnxDestroySpeechSegment(seg)
                }
                SherpaOnnxVoiceActivityDetectorPop(vad)
            }

            let detected = (SherpaOnnxVoiceActivityDetectorDetected(vad) != 0)
            if !speechDetectedInSession {
                if detected {
                    speechDetectedInSession = true
                    if !preSpeechRing.isEmpty {
                        acceptWaveform(preSpeechRing, on: stream)
                        preSpeechRing.removeAll(keepingCapacity: false)
                    }
                    acceptWaveform(window, on: stream)
                } else {
                    preSpeechRing.append(contentsOf: window)
                    if preSpeechRing.count > Self.preSpeechMaxSamples {
                        preSpeechRing.removeFirst(preSpeechRing.count - Self.preSpeechMaxSamples)
                    }
                }
            } else {
                acceptWaveform(window, on: stream)
            }
        }

        decodeAndEmitPartial(recognizer: recognizer, stream: stream)
    }

    public func finishSession() async throws -> String {
        guard let stream = handles.activeStream,
              let recognizer = handles.recognizer else {
            return ""
        }

        defer {
            handles.destroyActiveStream()
            if let vad = handles.vad {
                SherpaOnnxVoiceActivityDetectorReset(vad)
                SherpaOnnxVoiceActivityDetectorClear(vad)
            }
            vadWindowBuffer.removeAll(keepingCapacity: false)
            preSpeechRing.removeAll(keepingCapacity: false)
            onPartialCallback = nil
        }

        // Preserve ultra-short (<250ms) utterances even if Silero VAD hadn't triggered yet.
        if !speechDetectedInSession && !preSpeechRing.isEmpty {
            acceptWaveform(preSpeechRing, on: stream)
        }
        if !vadWindowBuffer.isEmpty {
            acceptWaveform(vadWindowBuffer, on: stream)
        }

        // Append 0.8s trailing zero silence before inputFinished so Paraformer never drops trailing words.
        let tailZeros = [Float](repeating: 0, count: Self.tailSilenceSamples)
        acceptWaveform(tailZeros, on: stream)

        SherpaOnnxOnlineStreamInputFinished(stream)
        while SherpaOnnxIsOnlineStreamReady(recognizer, stream) != 0 {
            SherpaOnnxDecodeOnlineStream(recognizer, stream)
        }

        let rawText = readStreamText(recognizer: recognizer, stream: stream)
        guard !rawText.isEmpty else { return "" }

        if let punct = handles.punct {
            return addPunctuation(rawText, using: punct)
        }
        return rawText
    }

    public func cancelSession() async {
        handles.destroyActiveStream()
        if let vad = handles.vad {
            SherpaOnnxVoiceActivityDetectorReset(vad)
            SherpaOnnxVoiceActivityDetectorClear(vad)
        }
        vadWindowBuffer.removeAll(keepingCapacity: false)
        preSpeechRing.removeAll(keepingCapacity: false)
        speechDetectedInSession = false
        lastEmittedText = ""
        onPartialCallback = nil
    }

    // MARK: - Private Helpers

    private func ensureResidentModelsLoaded() throws {
        if handles.vad != nil && handles.recognizer != nil && handles.punct != nil {
            return
        }

        if case .missing(let missing) = modelManager.status() {
            throw ASRError.assetDownloadFailed("缺少本地 Sherpa 模型文件: \(missing.joined(separator: ", "))")
        }

        let paths = modelManager.paths

        if handles.vad == nil {
            let vadPtr: OpaquePointer? = paths.sileroVadOnnx.path.withCString { modelPath in
                "cpu".withCString { provider in
                    var cfg = SherpaOnnxVadModelConfig()
                    cfg.silero_vad.model = modelPath
                    cfg.silero_vad.threshold = 0.35
                    cfg.silero_vad.min_silence_duration = 0.5
                    cfg.silero_vad.min_speech_duration = 0.25
                    cfg.silero_vad.window_size = Int32(Self.vadWindowSize)
                    cfg.silero_vad.max_speech_duration = 30.0
                    cfg.sample_rate = Self.sampleRate
                    cfg.num_threads = 1
                    cfg.provider = provider
                    cfg.debug = 0
                    return SherpaOnnxCreateVoiceActivityDetector(&cfg, 30.0)
                }
            }
            guard let vadPtr else {
                throw ASRError.engineFailure("初始化 Silero VAD 失败")
            }
            handles.vad = vadPtr
        }

        if handles.recognizer == nil {
            let recPtr: OpaquePointer? = paths.paraformerEncoderInt8.path.withCString { enc in
                paths.paraformerDecoderInt8.path.withCString { dec in
                    paths.paraformerTokens.path.withCString { tok in
                        "cpu".withCString { provider in
                            "greedy_search".withCString { decoding in
                                var cfg = SherpaOnnxOnlineRecognizerConfig()
                                cfg.feat_config.sample_rate = Self.sampleRate
                                cfg.feat_config.feature_dim = 80
                                cfg.model_config.paraformer.encoder = enc
                                cfg.model_config.paraformer.decoder = dec
                                cfg.model_config.tokens = tok
                                cfg.model_config.num_threads = 2
                                cfg.model_config.provider = provider
                                cfg.model_config.debug = 0
                                cfg.decoding_method = decoding
                                cfg.max_active_paths = 4
                                return SherpaOnnxCreateOnlineRecognizer(&cfg)
                            }
                        }
                    }
                }
            }
            guard let recPtr else {
                throw ASRError.engineFailure("初始化 Sherpa Paraformer 识别器失败")
            }
            handles.recognizer = recPtr
        }

        if handles.punct == nil {
            let punctPtr: OpaquePointer? = paths.punctModelInt8.path.withCString { modelPath in
                "cpu".withCString { provider in
                    var cfg = SherpaOnnxOfflinePunctuationConfig()
                    cfg.model.ct_transformer = modelPath
                    cfg.model.num_threads = 2
                    cfg.model.provider = provider
                    cfg.model.debug = 0
                    return SherpaOnnxCreateOfflinePunctuation(&cfg)
                }
            }
            guard let punctPtr else {
                throw ASRError.engineFailure("初始化 CT-Transformer 标点模型失败")
            }
            handles.punct = punctPtr
        }
    }

    private func acceptWaveform(_ samples: [Float], on stream: OpaquePointer) {
        guard !samples.isEmpty else { return }
        samples.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            SherpaOnnxOnlineStreamAcceptWaveform(stream, Self.sampleRate, base, Int32(samples.count))
        }
    }

    private func decodeAndEmitPartial(recognizer: OpaquePointer, stream: OpaquePointer) {
        while SherpaOnnxIsOnlineStreamReady(recognizer, stream) != 0 {
            SherpaOnnxDecodeOnlineStream(recognizer, stream)
        }
        let text = readStreamText(recognizer: recognizer, stream: stream)
        if !text.isEmpty && text != lastEmittedText {
            lastEmittedText = text
            onPartialCallback?(ASRPartialResult(committed: "", volatile: text))
        }
    }

    private func readStreamText(recognizer: OpaquePointer, stream: OpaquePointer) -> String {
        guard let resultPtr = SherpaOnnxGetOnlineStreamResult(recognizer, stream) else {
            return ""
        }
        defer { SherpaOnnxDestroyOnlineRecognizerResult(resultPtr) }
        guard let cText = resultPtr.pointee.text else {
            return ""
        }
        return String(cString: cText).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func addPunctuation(_ text: String, using punct: OpaquePointer) -> String {
        text.withCString { cStr in
            guard let outPtr = SherpaOfflinePunctuationAddPunct(punct, cStr) else {
                return text
            }
            defer { SherpaOfflinePunctuationFreeText(outPtr) }
            let formatted = String(cString: outPtr).trimmingCharacters(in: .whitespacesAndNewlines)
            return formatted.isEmpty ? text : formatted
        }
    }

    public static func pcm16LEToFloat(_ data: Data) -> [Float] {
        let count = data.count / 2
        guard count > 0 else { return [] }
        var out = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in 0..<count {
                let lo = UInt16(bytes[i * 2])
                let hi = UInt16(bytes[i * 2 + 1]) << 8
                let sample = Int16(bitPattern: lo | hi)
                out[i] = Float(sample) / 32768.0
            }
        }
        return out
    }
}
