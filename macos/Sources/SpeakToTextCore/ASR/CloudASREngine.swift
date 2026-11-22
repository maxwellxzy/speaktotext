import Foundation

public enum CloudASRTriggerMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case onRelease = "on_release"
    case vadSegmented = "vad_segmented"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .onRelease: return "松手整段上传"
        case .vadSegmented: return "端侧 VAD 停顿分段"
        }
    }
}

/// Pure manual configuration for any OpenAI-compatible `/v1/audio/transcriptions` endpoint.
public struct CloudASRConfig: Codable, Sendable, Equatable {
    public var baseURL: String
    public var model: String
    public var language: String
    public var prompt: String
    public var timeoutSeconds: Int
    public var triggerMode: CloudASRTriggerMode

    public init(
        baseURL: String = "",
        model: String = "whisper-1",
        language: String = "",
        prompt: String = "",
        timeoutSeconds: Int = 15,
        triggerMode: CloudASRTriggerMode = .onRelease
    ) {
        self.baseURL = baseURL
        self.model = model
        self.language = language
        self.prompt = prompt
        self.timeoutSeconds = timeoutSeconds
        self.triggerMode = triggerMode
    }

    public static let `default` = CloudASRConfig()
}

public enum CloudASRError: LocalizedError, Sendable {
    case missingBaseURL
    case missingModel
    case invalidResponse
    case httpError(status: Int, body: String)
    case emptyTranscript

    public var errorDescription: String? {
        switch self {
        case .missingBaseURL:
            return "未配置云端 ASR 接口地址 (Base URL)"
        case .missingModel:
            return "未填写云端 ASR Model 名称"
        case .invalidResponse:
            return "云端 ASR 返回格式无法解析"
        case .httpError(let status, let body):
            let hint: String
            switch status {
            case 401, 403: hint = "认证失败，请检查 ASR API Key"
            case 404: hint = "接口路径不存在，请检查 Base URL"
            case 429: hint = "请求过于频繁或额度不足 (429)"
            default: hint = "HTTP \(status)"
            }
            return body.isEmpty ? hint : "\(hint): \(body.prefix(160))"
        case .emptyTranscript:
            return "云端 ASR 未返回有效识别文本"
        }
    }
}

/// OpenAI-compatible `/v1/audio/transcriptions` ASR engine supporting whole-segment upload and local RMS pause segmentation.
public actor CloudASREngine: ASREngine {
    public static let vadSpeechRMSThreshold: Float = 0.015
    public static let vadPauseSilenceMs: Int = 350
    public static let vadMinChunkMs: Int = 1000
    public static let vadMaxChunkMs: Int = 6000

    private let session: URLSession
    private var config: CloudASRConfig = .default
    private var apiKey: String = ""

    private var activeLocale: Locale = Locale(identifier: "zh-CN")
    private var onPartialCallback: (@Sendable (ASRPartialResult) -> Void)?

    private var sessionPCM = Data()
    private var chunkPCM = Data()
    private var chunkHasSpeech = false
    private var chunkSpeechMs = 0
    private var chunkTotalMs = 0
    private var trailingSilenceMs = 0

    private var committedChunks: [String] = []
    private var uploadQueueTask: Task<Void, Never>?
    private var lastUploadError: Error?

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func updateCredentials(config: CloudASRConfig, apiKey: String) {
        self.config = config
        self.apiKey = apiKey
    }

    // MARK: - URL & Multipart Helpers

    public static func normalizeAudioTranscriptionsURL(_ rawBaseURL: String) -> URL? {
        var trimmed = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        let lower = trimmed.lowercased()
        let full: String
        if lower.hasSuffix("/audio/transcriptions") {
            full = trimmed
        } else if lower.hasSuffix("/v1") {
            full = trimmed + "/audio/transcriptions"
        } else {
            full = trimmed + "/v1/audio/transcriptions"
        }
        guard let url = URL(string: full),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host?.isEmpty == false else {
            return nil
        }
        return url
    }

    public static func buildMultipartBody(
        boundary: String,
        wavData: Data,
        model: String,
        language: String?,
        prompt: String?
    ) -> Data {
        var body = Data()

        func appendField(name: String, value: String) {
            body.append(contentsOf: "--\(boundary)\r\n".utf8)
            body.append(contentsOf: "Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8)
            body.append(contentsOf: "\(value)\r\n".utf8)
        }

        appendField(name: "model", value: model)
        appendField(name: "response_format", value: "json")
        if let language = language?.trimmingCharacters(in: .whitespacesAndNewlines), !language.isEmpty {
            appendField(name: "language", value: language)
        }
        if let prompt = prompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty {
            appendField(name: "prompt", value: prompt)
        }

        body.append(contentsOf: "--\(boundary)\r\n".utf8)
        body.append(contentsOf: "Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".utf8)
        body.append(contentsOf: "Content-Type: audio/wav\r\n\r\n".utf8)
        body.append(wavData)
        body.append(contentsOf: "\r\n--\(boundary)--\r\n".utf8)
        return body
    }

    // MARK: - ASREngine Conformance

    public func warmUp(locale: Locale) async throws {
        activeLocale = locale
    }

    public func startSession(
        locale: Locale,
        onPartial: @escaping @Sendable (ASRPartialResult) -> Void
    ) async throws {
        activeLocale = locale
        onPartialCallback = onPartial
        resetBuffers()
    }

    public func feedPCM16(_ data: Data) async {
        guard !data.isEmpty else { return }

        if config.triggerMode == .onRelease {
            // Cap to 5 minutes (~9.6 MB @ 16kHz mono 16-bit) to guard memory.
            if sessionPCM.count + data.count <= 9_600_000 {
                sessionPCM.append(data)
            }
            return
        }

        // .vadSegmented mode: accumulate current segment and enqueue chunk upload on pause or max duration.
        chunkPCM.append(data)
        let frameMs = max(1, (data.count / 2) * 1000 / 16_000)
        chunkTotalMs += frameMs

        let rms = SherpaSpeechDenoiser.pcm16RMS(data)
        if rms >= Self.vadSpeechRMSThreshold {
            chunkHasSpeech = true
            chunkSpeechMs += frameMs
            trailingSilenceMs = 0
        } else if chunkHasSpeech {
            trailingSilenceMs += frameMs
        }

        let shouldFlushPause = chunkHasSpeech && chunkSpeechMs >= Self.vadMinChunkMs && trailingSilenceMs >= Self.vadPauseSilenceMs
        let shouldFlushMax = chunkHasSpeech && chunkTotalMs >= Self.vadMaxChunkMs

        if shouldFlushPause || shouldFlushMax {
            let segment = chunkPCM
            chunkPCM.removeAll(keepingCapacity: true)
            chunkHasSpeech = false
            chunkSpeechMs = 0
            chunkTotalMs = 0
            trailingSilenceMs = 0
            enqueueSegmentUpload(segment)
        }
    }

    public func finishSession() async throws -> String {
        if config.triggerMode == .onRelease {
            let audio = sessionPCM
            resetBuffers()
            guard !audio.isEmpty else { return "" }
            return try await transcribePCM16(audio, config: config, apiKey: apiKey)
        }

        // Flush any remaining tail segment that had speech (or at least 100ms).
        if !chunkPCM.isEmpty && (chunkHasSpeech || chunkTotalMs >= 250) {
            let tail = chunkPCM
            chunkPCM.removeAll(keepingCapacity: false)
            enqueueSegmentUpload(tail)
        }

        await uploadQueueTask?.value
        if let err = lastUploadError, committedChunks.isEmpty {
            let captured = err
            resetBuffers()
            throw captured
        }
        let result = committedChunks.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        resetBuffers()
        return result
    }

    public func cancelSession() async {
        uploadQueueTask?.cancel()
        uploadQueueTask = nil
        resetBuffers()
        onPartialCallback = nil
    }

    // MARK: - Test Connection & Direct Transcription

    public static func testConnection(
        config: CloudASRConfig,
        apiKey: String,
        session: URLSession = .shared
    ) async throws -> (endpointURL: String, latencyMs: Int, previewText: String) {
        guard let url = normalizeAudioTranscriptionsURL(config.baseURL) else {
            throw CloudASRError.missingBaseURL
        }
        let startNs = DispatchTime.now().uptimeNanoseconds
        // 0.8s silent 16kHz PCM16 frame
        let silentPCM = Data(count: 16_000 * 2 * 8 / 10)
        let text = try await performTranscriptionRequest(
            pcm16: silentPCM,
            config: config,
            apiKey: apiKey,
            defaultLanguage: nil,
            session: session
        )
        let latencyMs = LatencyMetrics.elapsedMs(from: startNs, to: DispatchTime.now().uptimeNanoseconds)
        let preview = text.isEmpty ? "(静音测试通过)" : text
        return (url.absoluteString, latencyMs, preview)
    }

    // MARK: - Internal Upload Pipeline

    private func resetBuffers() {
        sessionPCM.removeAll(keepingCapacity: false)
        chunkPCM.removeAll(keepingCapacity: false)
        chunkHasSpeech = false
        chunkSpeechMs = 0
        chunkTotalMs = 0
        trailingSilenceMs = 0
        committedChunks.removeAll(keepingCapacity: false)
        lastUploadError = nil
        uploadQueueTask = nil
    }

    private func enqueueSegmentUpload(_ pcm: Data) {
        let cfg = config
        let key = apiKey
        let prevTask = uploadQueueTask
        uploadQueueTask = Task { [weak self] in
            await prevTask?.value
            guard !Task.isCancelled, let self else { return }
            do {
                let text = try await self.transcribePCM16(pcm, config: cfg, apiKey: key)
                guard !Task.isCancelled else { return }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    await self.appendCommittedChunk(trimmed)
                }
            } catch is CancellationError {
                // ignore
            } catch {
                await self.recordChunkError(error)
            }
        }
    }

    private func appendCommittedChunk(_ text: String) {
        committedChunks.append(text)
        let joined = committedChunks.joined(separator: " ")
        onPartialCallback?(ASRPartialResult(committed: joined, volatile: ""))
    }

    private func recordChunkError(_ error: Error) {
        if lastUploadError == nil {
            lastUploadError = error
        }
    }

    private func transcribePCM16(_ pcm: Data, config: CloudASRConfig, apiKey: String) async throws -> String {
        let fallbackLang = activeLocale.identifier.lowercased().hasPrefix("en") ? "en" : "zh"
        return try await Self.performTranscriptionRequest(
            pcm16: pcm,
            config: config,
            apiKey: apiKey,
            defaultLanguage: fallbackLang,
            session: session
        )
    }

    private static func performTranscriptionRequest(
        pcm16: Data,
        config: CloudASRConfig,
        apiKey: String,
        defaultLanguage: String?,
        session: URLSession
    ) async throws -> String {
        guard let url = normalizeAudioTranscriptionsURL(config.baseURL) else {
            throw CloudASRError.missingBaseURL
        }
        let model = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            throw CloudASRError.missingModel
        }

        let boundary = "Boundary-\(UUID().uuidString)"
        let wav = VoiceprintRecorder.wavData(fromPCM16: pcm16, sampleRate: 16_000, channels: 1, bitsPerSample: 16)
        let manualLang = config.language.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedLang = manualLang.isEmpty ? defaultLanguage : manualLang

        let body = buildMultipartBody(
            boundary: boundary,
            wavData: wav,
            model: model,
            language: resolvedLang,
            prompt: config.prompt
        )

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = TimeInterval(max(3, config.timeoutSeconds))
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            req.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = body

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw CloudASRError.invalidResponse
        }

        guard (200...299).contains(http.statusCode) else {
            let errText = String(data: data, encoding: .utf8) ?? ""
            throw CloudASRError.httpError(status: http.statusCode, body: errText)
        }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let text = json["text"] as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let plain = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !plain.isEmpty,
           !plain.hasPrefix("{") {
            return plain
        }
        throw CloudASRError.invalidResponse
    }
}
