import Foundation
import Testing
@testable import SpeakToTextCore

private final class CloudMockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    private static let lock = NSLock()

    static func setHandler(_ block: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) {
        lock.lock()
        handler = block
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let activeHandler = Self.handler
        Self.lock.unlock()

        guard let activeHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }

        do {
            let (response, data) = try activeHandler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func readBodyStream(_ request: URLRequest) -> Data {
    if let body = request.httpBody {
        return body
    }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count > 0 {
            data.append(buffer, count: count)
        } else {
            break
        }
    }
    return data
}

@Suite("CloudASREngine & Protocol Extension Tests", .serialized)
struct CloudASREngineTests {
    @Test("Normalizes Base URL to /v1/audio/transcriptions")
    func urlNormalization() {
        #expect(
            CloudASREngine.normalizeAudioTranscriptionsURL("https://api.example.com/v1/")?.absoluteString
            == "https://api.example.com/v1/audio/transcriptions"
        )
        #expect(
            CloudASREngine.normalizeAudioTranscriptionsURL("http://127.0.0.1:8080")?.absoluteString
            == "http://127.0.0.1:8080/v1/audio/transcriptions"
        )
        #expect(
            CloudASREngine.normalizeAudioTranscriptionsURL("https://api.example.com/custom/v1/audio/transcriptions")?.absoluteString
            == "https://api.example.com/custom/v1/audio/transcriptions"
        )
        #expect(CloudASREngine.normalizeAudioTranscriptionsURL("not-a-url") == nil)
        #expect(CloudASREngine.normalizeAudioTranscriptionsURL("ftp://example.com/v1") == nil)
        #expect(CloudASREngine.normalizeAudioTranscriptionsURL("") == nil)
    }

    @Test("Multipart body includes model, optional language/prompt, and WAV file")
    func multipartBodyFormat() {
        let pcm = Data(repeating: 0x01, count: 640)
        let wav = VoiceprintRecorder.wavData(fromPCM16: pcm)
        let body = CloudASREngine.buildMultipartBody(
            boundary: "TestBound123",
            wavData: wav,
            model: "whisper-large-v3",
            language: "zh",
            prompt: "SpeakToText"
        )
        let text = String(decoding: body, as: UTF8.self)
        #expect(text.contains("--TestBound123"))
        #expect(text.contains("name=\"model\"\r\n\r\nwhisper-large-v3"))
        #expect(text.contains("name=\"language\"\r\n\r\nzh"))
        #expect(text.contains("name=\"prompt\"\r\n\r\nSpeakToText"))
        #expect(text.contains("filename=\"audio.wav\""))
        #expect(text.contains("RIFF"))
        #expect(text.contains("WAVE"))
    }

    @Test("On-release mode uploads full WAV with Bearer key and parses transcript JSON")
    func onReleaseUploadEndToEnd() async throws {
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [CloudMockURLProtocol.self]
        let mockSession = URLSession(configuration: sessionConfig)

        var capturedAuth: String?
        var capturedURL: String?
        var capturedBodySize = 0
        CloudMockURLProtocol.setHandler { req in
            capturedAuth = req.value(forHTTPHeaderField: "Authorization")
            capturedURL = req.url?.absoluteString
            capturedBodySize = readBodyStream(req).count
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = Data("{\"text\":\"你好，云端测试成功。\"}".utf8)
            return (resp, json)
        }

        let engine = CloudASREngine(session: mockSession)
        let cfg = CloudASRConfig(
            baseURL: "https://asr.example.com/v1",
            model: "whisper-1",
            language: "zh",
            prompt: "",
            timeoutSeconds: 10,
            triggerMode: .onRelease
        )
        await engine.updateCredentials(config: cfg, apiKey: "sk-asr-secret")
        try await engine.startSession(locale: Locale(identifier: "zh-CN")) { _ in }
        await engine.feedPCM16(Data(repeating: 0x12, count: 6400))
        let result = try await engine.finishSession()

        #expect(capturedURL == "https://asr.example.com/v1/audio/transcriptions")
        #expect(capturedAuth == "Bearer sk-asr-secret")
        #expect(capturedBodySize > 6400)
        #expect(result == "你好，云端测试成功。")
    }

    @Test("VAD-segmented mode flushes chunk after 350ms silence and concatenates segments")
    func vadSegmentedChunkUpload() async throws {
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [CloudMockURLProtocol.self]
        let mockSession = URLSession(configuration: sessionConfig)

        let counterLock = NSLock()
        nonisolated(unsafe) var callCount = 0
        CloudMockURLProtocol.setHandler { req in
            counterLock.lock()
            callCount += 1
            let idx = callCount
            counterLock.unlock()
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let text = idx == 1 ? "第一句。" : "第二句。"
            return (resp, Data("{\"text\":\"\(text)\"}".utf8))
        }

        let engine = CloudASREngine(session: mockSession)
        let cfg = CloudASRConfig(
            baseURL: "https://asr.example.com/v1",
            model: "whisper-1",
            triggerMode: .vadSegmented
        )
        await engine.updateCredentials(config: cfg, apiKey: "")

        let partialsLock = NSLock()
        nonisolated(unsafe) var partials: [String] = []
        try await engine.startSession(locale: Locale(identifier: "zh-CN")) { partial in
            partialsLock.lock()
            partials.append(partial.fullText)
            partialsLock.unlock()
        }

        // Loud 20ms frame (amplitude ~10000 => RMS ~0.30 >> 0.015)
        var loudFrame = Data(count: 640)
        loudFrame.withUnsafeMutableBytes { raw in
            let ptr = raw.baseAddress!.assumingMemoryBound(to: Int16.self)
            for i in 0..<320 {
                ptr[i] = (i % 2 == 0 ? Int16(10_000) : Int16(-10_000)).littleEndian
            }
        }
        let silentFrame = Data(count: 640)

        // Segment 1: 1.1s loud + 0.4s silence -> triggers upload 1
        for _ in 0..<55 { await engine.feedPCM16(loudFrame) }
        for _ in 0..<20 { await engine.feedPCM16(silentFrame) }
        // Segment 2: 0.6s loud tail -> flushed on finishSession()
        for _ in 0..<30 { await engine.feedPCM16(loudFrame) }

        let finalResult = try await engine.finishSession()
        #expect(callCount == 2)
        #expect(finalResult == "第一句。 第二句。")
        #expect(partials.contains("第一句。"))
    }

    @Test("Protocol payloads remain backward-compatible with optional noiseMode and voiceprintEnrolled")
    func protocolBackwardCompatibility() throws {
        // Legacy client payload missing noiseMode & voiceprintEnrolled
        let legacyStartJSON = Data("""
        {"sampleRate":16000,"channels":1,"bitDepth":16,"speechMode":"zh_to_zh","liveInject":true,"aiEnabled":false,"presetId":"typo"}
        """.utf8)
        let legacyStart = try JSONDecoder().decode(AudioStartPayload.self, from: legacyStartJSON)
        #expect(legacyStart.noiseMode == nil)

        // New payload carrying noiseMode & voiceprintEnrolled
        let sync = SyncConfigPayload(
            speechMode: "zh_to_en",
            liveInject: true,
            aiEnabled: true,
            activePresetId: "polish",
            presets: nil,
            noiseMode: "personal",
            voiceprintEnrolled: true
        )
        let encoded = try JSONEncoder().encode(sync)
        let decoded = try JSONDecoder().decode(SyncConfigPayload.self, from: encoded)
        #expect(decoded.noiseMode == "personal")
        #expect(decoded.voiceprintEnrolled == true)
    }
}
