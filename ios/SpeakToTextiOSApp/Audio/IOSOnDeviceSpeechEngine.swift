@preconcurrency import AVFoundation
import Foundation
import SpeakToTextiOSCore
#if canImport(Speech)
@preconcurrency import Speech
#endif

public enum OnDeviceSpeechSource: String, Sendable {
    case speechAnalyzer = "ios_speech_analyzer"
    case sfSpeech = "ios_sf_speech"

    public var displayName: String {
        switch self {
        case .speechAnalyzer: return "iOS 端侧 SpeechAnalyzer"
        case .sfSpeech: return "iOS SFSpeechRecognizer"
        }
    }
}

public enum OnDeviceSpeechError: Error, LocalizedError {
    case microphonePermissionDenied
    case speechRecognitionPermissionDenied
    case speechFrameworkUnavailable
    case recognizerUnavailable(String)
    case localeUnsupported(String)
    case invalidHardwareFormat
    case audioConverterUnavailable
    case engineStartFailed(Error)

    public var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            return "未获得麦克风权限，请在系统设置中允许 SpeakToText 访问麦克风。"
        case .speechRecognitionPermissionDenied:
            return "未获得语音识别权限，请在系统设置中允许 SpeakToText 使用语音识别。"
        case .speechFrameworkUnavailable:
            return "当前设备不支持 Apple Speech 框架。"
        case .recognizerUnavailable(let localeId):
            return "端侧语音识别器当前不可用（\(localeId)）。"
        case .localeUnsupported(let localeId):
            return "当前设备未就绪所选语言（\(localeId)）的端侧模型。"
        case .invalidHardwareFormat:
            return "音频输入硬件格式不可用。"
        case .audioConverterUnavailable:
            return "无法初始化端侧语音识别音频转换器。"
        case .engineStartFailed(let err):
            return "本机语音识别启动失败：\(err.localizedDescription)"
        }
    }
}

private final class UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

private final class SpeechConvertState: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
    var consumed: Bool = false
    init(buffer: AVAudioPCMBuffer) { self.buffer = buffer }
}

/// On-device iOS speech-to-text engine with zero-lag pre-warming.
/// - On iOS 26.0+ (compiled with Swift 6.2+ / Xcode 26 SDK): pre-warms `AVAudioSession`,
///   caches locale/asset metadata, and pre-prepares the next `SpeechAnalyzer` so pressing
///   "按住说话" captures audio immediately without ~200ms cold-start lag.
/// - On iOS < 26.0 (or older Xcode SDKs): gracefully falls back to `SFSpeechRecognizer`.
public final class IOSOnDeviceSpeechEngine: @unchecked Sendable {
    public static var isIOS26OrLater: Bool {
        if #available(iOS 26.0, *) {
            return true
        }
        return ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26
    }

    public static var activeSource: OnDeviceSpeechSource {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            return .speechAnalyzer
        }
        #endif
        return .sfSpeech
    }

    private enum Backend {
        case none
        #if compiler(>=6.2)
        case speechAnalyzer(
            analyzer: AnyObject,
            continuation: Any,
            resultTask: Task<Void, Never>
        )
        #endif
        #if canImport(Speech)
        case sfSpeech(
            request: SFSpeechAudioBufferRecognitionRequest,
            task: SFSpeechRecognitionTask
        )
        #endif
    }

    #if canImport(Speech) && compiler(>=6.2)
    private struct PreparedSpeechAnalyzer {
        let speechMode: SpeechMode
        let module: AnyObject
        let analyzer: AnyObject
        let targetFormat: AVAudioFormat
    }
    #endif

    private let engine = AVAudioEngine()
    private let stateLock = NSLock()
    private var backend: Backend = .none
    private var isRunning: Bool = false
    private var tapInstalled: Bool = false
    private var sessionActive: Bool = false
    private var committedText: String = ""
    private var volatileText: String = ""
    private var lastLevelDispatchNs: UInt64 = 0
    private var finalContinuation: CheckedContinuation<String, Never>?
    private var onInterruptionHandler: (@Sendable (AudioInterruptionEvent) -> Void)?
    private var interruptionObserver: NSObjectProtocol?

    // Cached resolved locales and pre-warmed analyzer to eliminate ~200ms press-to-record delay.
    private var cachedLocaleByMode: [SpeechMode: Locale] = [:]
    private var cachedTargetFormatByMode: [SpeechMode: AVAudioFormat] = [:]
    #if canImport(Speech) && compiler(>=6.2)
    private var preparedAnalyzer: PreparedSpeechAnalyzer?
    private var isPrewarming: Bool = false
    #endif

    public init() {
        registerInterruptionObserver()
    }

    deinit {
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
    }

    /// Pre-warms `AVAudioSession`, resolves locale/assets, and prepares the next `SpeechAnalyzer`
    /// in the background so pressing "按住说话" starts immediately.
    public func prewarm(speechMode: SpeechMode, noiseMode: NoiseMode) async {
        let session = AVAudioSession.sharedInstance()
        guard session.recordPermission == .granted else { return }
        let busy = stateLock.withLock { isRunning }
        guard !busy else { return }

        try? configureAudioSessionIfNeeded(noiseMode: noiseMode, forceVoiceChat: true)

        #if canImport(Speech) && compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let shouldWarm = stateLock.withLock { () -> Bool in
                if isRunning || isPrewarming { return false }
                if let existing = preparedAnalyzer, existing.speechMode == speechMode {
                    return false
                }
                isPrewarming = true
                return true
            }
            guard shouldWarm else { return }
            defer {
                stateLock.withLock { isPrewarming = false }
            }

            do {
                let prepared = try await buildPreparedSpeechAnalyzer(for: speechMode)
                stateLock.withLock {
                    if !isRunning {
                        self.preparedAnalyzer = prepared
                    }
                }
            } catch {
                // Non-fatal: start() will retry and surface any actionable error when user speaks.
            }
        }
        #endif
    }

    /// Releases the shared audio session cleanly (e.g. when app enters background or switches to desktop audio).
    public func deactivateSession() async {
        await cancel(deactivateAudioSession: true)
        #if canImport(Speech) && compiler(>=6.2)
        stateLock.withLock {
            preparedAnalyzer = nil
        }
        #endif
    }

    public func start(
        speechMode: SpeechMode,
        noiseMode: NoiseMode,
        onPartial: @escaping @Sendable (String, String) -> Void,
        onAudioLevel: @escaping @Sendable (Float) -> Void,
        onInterruption: @escaping @Sendable (AudioInterruptionEvent) -> Void
    ) async throws -> OnDeviceSpeechSource {
        let micGranted = await requestMicrophonePermission()
        guard micGranted else {
            throw OnDeviceSpeechError.microphonePermissionDenied
        }

        // Only cancel if a previous session was somehow left open; never deactivate AVAudioSession here.
        let needsCleanup = stateLock.withLock { () -> Bool in
            switch backend {
            case .none: return isRunning || tapInstalled
            default: return true
            }
        }
        if needsCleanup {
            await cancel(deactivateAudioSession: false)
        }

        stateLock.withLock {
            committedText = ""
            volatileText = ""
            lastLevelDispatchNs = 0
            onInterruptionHandler = onInterruption
        }

        #if canImport(Speech)
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            try await startSpeechAnalyzerPath(
                speechMode: speechMode,
                noiseMode: noiseMode,
                onPartial: onPartial,
                onAudioLevel: onAudioLevel
            )
            return .speechAnalyzer
        }
        #endif
        try await startSFSpeechPath(
            speechMode: speechMode,
            noiseMode: noiseMode,
            onPartial: onPartial,
            onAudioLevel: onAudioLevel
        )
        return .sfSpeech
        #else
        throw OnDeviceSpeechError.speechFrameworkUnavailable
        #endif
    }

    public func finish() async throws -> String {
        let activeBackend = stateLock.withLock { () -> Backend in
            let current = backend
            isRunning = false
            return current
        }

        // Keep AVAudioSession warm so the next press starts instantaneously.
        stopAudioEngine(deactivateAudioSession: false)

        switch activeBackend {
        case .none:
            return stateLock.withLock { committedText + volatileText }

        #if compiler(>=6.2)
        case .speechAnalyzer(let analyzerObj, let contAny, let resultTask):
            if #available(iOS 26.0, *),
               let analyzer = analyzerObj as? SpeechAnalyzer,
               let continuation = contAny as? AsyncStream<AnalyzerInput>.Continuation {
                continuation.finish()
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                _ = await resultTask.value
            }
            let text = stateLock.withLock {
                backend = .none
                return (committedText + volatileText).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return text
        #endif

        #if canImport(Speech)
        case .sfSpeech(let request, _):
            request.endAudio()
            let finalText = await awaitSFSpeechFinal(timeoutSeconds: 2.0)
            stateLock.withLock { backend = .none }
            return finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        #endif
        }
    }

    public func cancel(deactivateAudioSession: Bool = false) async {
        let (activeBackend, pendingCont) = stateLock.withLock { () -> (Backend, CheckedContinuation<String, Never>?) in
            let current = backend
            let cont = finalContinuation
            backend = .none
            finalContinuation = nil
            onInterruptionHandler = nil
            isRunning = false
            return (current, cont)
        }

        pendingCont?.resume(returning: "")
        stopAudioEngine(deactivateAudioSession: deactivateAudioSession)

        switch activeBackend {
        case .none:
            break
        #if compiler(>=6.2)
        case .speechAnalyzer(let analyzerObj, let contAny, let resultTask):
            if #available(iOS 26.0, *),
               let analyzer = analyzerObj as? SpeechAnalyzer,
               let continuation = contAny as? AsyncStream<AnalyzerInput>.Continuation {
                continuation.finish()
                await analyzer.cancelAndFinishNow()
            }
            resultTask.cancel()
        #endif
        #if canImport(Speech)
        case .sfSpeech(let request, let task):
            request.endAudio()
            task.cancel()
        #endif
        }
    }

    // MARK: - iOS 26+ SpeechAnalyzer Path (Swift 6.2+)

    #if canImport(Speech) && compiler(>=6.2)
    @available(iOS 26.0, *)
    private func buildPreparedSpeechAnalyzer(for speechMode: SpeechMode) async throws -> PreparedSpeechAnalyzer {
        let resolvedLocale: Locale
        if let cached = stateLock.withLock({ cachedLocaleByMode[speechMode] }) {
            resolvedLocale = cached
        } else {
            let requestedLocale = speechMode.sourceLocale
            let supported = await SpeechTranscriber.supportedLocales
            let systemEquivalent = await SpeechTranscriber.supportedLocale(equivalentTo: requestedLocale)

            if let eq = systemEquivalent,
               RecognitionRouting.resolveBestChineseLocale(requested: requestedLocale, supported: [eq]) != nil {
                resolvedLocale = eq
            } else if let best = RecognitionRouting.resolveBestChineseLocale(requested: requestedLocale, supported: supported) {
                resolvedLocale = best
            } else {
                throw OnDeviceSpeechError.localeUnsupported(requestedLocale.identifier)
            }
            stateLock.withLock {
                cachedLocaleByMode[speechMode] = resolvedLocale
            }
        }

        let module = SpeechTranscriber(
            locale: resolvedLocale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults, .fastResults],
            attributeOptions: []
        )

        let targetFormat: AVAudioFormat
        if let cachedFmt = stateLock.withLock({ cachedTargetFormatByMode[speechMode] }) {
            targetFormat = cachedFmt
        } else {
            let status = await AssetInventory.status(forModules: [module])
            switch status {
            case .installed:
                break
            case .supported, .downloading:
                if let installRequest = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                    try await installRequest.downloadAndInstall()
                }
            case .unsupported:
                throw OnDeviceSpeechError.localeUnsupported(resolvedLocale.identifier)
            @unknown default:
                break
            }

            let source16kFormat = AVAudioFormat(
                commonFormat: .pcmFormatInt16,
                sampleRate: 16_000,
                channels: 1,
                interleaved: true
            )!
            guard let fmt = await SpeechAnalyzer.bestAvailableAudioFormat(
                compatibleWith: [module],
                considering: source16kFormat
            ) else {
                throw OnDeviceSpeechError.audioConverterUnavailable
            }
            targetFormat = fmt
            stateLock.withLock {
                cachedTargetFormatByMode[speechMode] = fmt
            }
        }

        let options = SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .processLifetime)
        let analyzer = SpeechAnalyzer(modules: [module], options: options)
        try await analyzer.prepareToAnalyze(in: targetFormat)

        return PreparedSpeechAnalyzer(
            speechMode: speechMode,
            module: module,
            analyzer: analyzer,
            targetFormat: targetFormat
        )
    }

    @available(iOS 26.0, *)
    private func startSpeechAnalyzerPath(
        speechMode: SpeechMode,
        noiseMode: NoiseMode,
        onPartial: @escaping @Sendable (String, String) -> Void,
        onAudioLevel: @escaping @Sendable (Float) -> Void
    ) async throws {
        try configureAudioSessionIfNeeded(noiseMode: noiseMode, forceVoiceChat: true)

        // Consume pre-warmed analyzer immediately if available; otherwise build on demand.
        let popped = stateLock.withLock { () -> PreparedSpeechAnalyzer? in
            if let existing = preparedAnalyzer, existing.speechMode == speechMode {
                preparedAnalyzer = nil
                return existing
            }
            preparedAnalyzer = nil
            return nil
        }

        let prepared: PreparedSpeechAnalyzer
        if let popped {
            prepared = popped
        } else {
            prepared = try await buildPreparedSpeechAnalyzer(for: speechMode)
        }

        guard let module = prepared.module as? SpeechTranscriber,
              let analyzer = prepared.analyzer as? SpeechAnalyzer else {
            throw OnDeviceSpeechError.speechFrameworkUnavailable
        }
        let targetFormat = prepared.targetFormat

        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)

        // Start microphone capture FIRST so opening syllables buffer into `AsyncStream` immediately with 0ms loss.
        engine.stop()
        engine.reset()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw OnDeviceSpeechError.invalidHardwareFormat
        }
        guard let initialConverter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw OnDeviceSpeechError.audioConverterUnavailable
        }

        let converterState = UncheckedBox((lock: NSLock(), converter: initialConverter, inFormat: inputFormat))
        let formatBox = UncheckedBox(targetFormat)
        let resultTask = Task { [weak self] in
            do {
                for try await result in module.results {
                    let segment = String(result.text.characters)
                    let isFinal = result.isFinal
                    guard let self else { break }
                    let pair: (String, String) = self.stateLock.withLock {
                        if isFinal {
                            self.committedText += segment
                            self.volatileText = ""
                        } else {
                            self.volatileText = segment
                        }
                        return (self.committedText, self.volatileText)
                    }
                    onPartial(pair.0, pair.1)
                }
            } catch {
                // Stream cancelled or completed cleanly
            }
        }

        stateLock.withLock {
            self.backend = .speechAnalyzer(analyzer: analyzer, continuation: continuation, resultTask: resultTask)
            self.isRunning = true
            self.tapInstalled = true
        }

        let bufferSize = AVAudioFrameCount(max(320, Int((inputFormat.sampleRate * 0.02).rounded())))
        inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: nil) { [weak self] buffer, _ in
            guard let self else { return }
            let active = self.stateLock.withLock { self.isRunning }
            guard active else { return }

            let activeConverter: AVAudioConverter? = converterState.value.lock.withLock {
                if buffer.format == converterState.value.inFormat {
                    return converterState.value.converter
                }
                return AVAudioConverter(from: buffer.format, to: formatBox.value)
            }
            if let activeConverter,
               let converted = Self.convertBuffer(buffer, using: activeConverter, to: formatBox.value) {
                continuation.yield(AnalyzerInput(buffer: converted))
            }
            self.emitThrottledLevel(for: buffer, handler: onAudioLevel)
        }

        engine.prepare()
        do {
            try engine.start()
            try await analyzer.start(inputSequence: stream)
        } catch {
            await cancel(deactivateAudioSession: false)
            throw OnDeviceSpeechError.engineStartFailed(error)
        }
    }
    #endif

    // MARK: - SFSpeechRecognizer Fallback (< iOS 26 or Xcode < 26 SDK)

    #if canImport(Speech)
    private func startSFSpeechPath(
        speechMode: SpeechMode,
        noiseMode: NoiseMode,
        onPartial: @escaping @Sendable (String, String) -> Void,
        onAudioLevel: @escaping @Sendable (Float) -> Void
    ) async throws {
        let authStatus = await requestSpeechAuthorization()
        guard authStatus == .authorized else {
            throw OnDeviceSpeechError.speechRecognitionPermissionDenied
        }

        try configureAudioSessionIfNeeded(noiseMode: noiseMode, forceVoiceChat: true)

        let supported = Array(SFSpeechRecognizer.supportedLocales())
        let resolvedLocale = RecognitionRouting.resolveBestChineseLocale(
            requested: speechMode.sourceLocale,
            supported: supported
        ) ?? speechMode.sourceLocale

        guard let recognizer = SFSpeechRecognizer(locale: resolvedLocale), recognizer.isAvailable else {
            throw OnDeviceSpeechError.recognizerUnavailable(resolvedLocale.identifier)
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        engine.stop()
        engine.reset()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw OnDeviceSpeechError.invalidHardwareFormat
        }

        let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            if let result {
                let text = result.bestTranscription.formattedString
                let contToResume: CheckedContinuation<String, Never>? = self.stateLock.withLock {
                    if result.isFinal {
                        self.committedText = text
                        self.volatileText = ""
                        let cont = self.finalContinuation
                        self.finalContinuation = nil
                        return cont
                    } else {
                        self.volatileText = text
                        return nil
                    }
                }
                if result.isFinal {
                    onPartial(text, "")
                    contToResume?.resume(returning: text)
                } else {
                    onPartial("", text)
                }
            } else if error != nil {
                let (fallbackText, contToResume) = self.stateLock.withLock { () -> (String, CheckedContinuation<String, Never>?) in
                    let cont = self.finalContinuation
                    self.finalContinuation = nil
                    return (self.committedText + self.volatileText, cont)
                }
                contToResume?.resume(returning: fallbackText)
            }
        }

        stateLock.withLock {
            self.backend = .sfSpeech(request: request, task: task)
            self.isRunning = true
            self.tapInstalled = true
        }

        let requestBox = UncheckedBox(request)
        let bufferSize = AVAudioFrameCount(max(320, Int((inputFormat.sampleRate * 0.02).rounded())))
        inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: nil) { [weak self] buffer, _ in
            guard let self else { return }
            let active = self.stateLock.withLock { self.isRunning }
            guard active else { return }
            requestBox.value.append(buffer)
            self.emitThrottledLevel(for: buffer, handler: onAudioLevel)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            await cancel(deactivateAudioSession: false)
            throw OnDeviceSpeechError.engineStartFailed(error)
        }
    }

    private func awaitSFSpeechFinal(timeoutSeconds: Double) async -> String {
        let alreadyFinal: String? = stateLock.withLock {
            committedText.isEmpty ? nil : committedText
        }
        if let alreadyFinal {
            return alreadyFinal
        }

        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
            guard let self else { return }
            let (fallback, cont) = self.stateLock.withLock { () -> (String, CheckedContinuation<String, Never>?) in
                let c = self.finalContinuation
                self.finalContinuation = nil
                return (self.committedText + self.volatileText, c)
            }
            cont?.resume(returning: fallback)
        }

        let result = await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
            let immediate: String? = stateLock.withLock {
                if !committedText.isEmpty {
                    return committedText
                }
                finalContinuation = continuation
                return nil
            }
            if let immediate {
                continuation.resume(returning: immediate)
            }
        }
        timeoutTask.cancel()
        return result
    }

    private func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current == .authorized {
            return .authorized
        }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }
    #endif

    // MARK: - Audio Session & Helpers

    private func requestMicrophonePermission() async -> Bool {
        let session = AVAudioSession.sharedInstance()
        if session.recordPermission == .granted {
            return true
        }
        return await withCheckedContinuation { continuation in
            session.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    private func configureAudioSessionIfNeeded(noiseMode: NoiseMode, forceVoiceChat: Bool) throws {
        let alreadyActive = stateLock.withLock { sessionActive }
        if alreadyActive {
            return
        }

        let session = AVAudioSession.sharedInstance()
        let useVoiceChat = forceVoiceChat || noiseMode.prefersVoiceChatAudioSession
        try session.setCategory(
            .playAndRecord,
            mode: useVoiceChat ? .voiceChat : .measurement,
            options: [.defaultToSpeaker, .allowBluetooth]
        )
        try? session.setPreferredSampleRate(Double(AudioPCMChunker.sampleRate))
        try? session.setPreferredIOBufferDuration(0.02)
        try session.setActive(true, options: [])

        stateLock.withLock {
            sessionActive = true
        }
    }

    private func stopAudioEngine(deactivateAudioSession: Bool) {
        let hadTap = stateLock.withLock { () -> Bool in
            let prev = tapInstalled
            tapInstalled = false
            return prev
        }
        if hadTap {
            engine.inputNode.removeTap(onBus: 0)
        }
        if engine.isRunning {
            engine.stop()
        }
        if deactivateAudioSession {
            let wasActive = stateLock.withLock { () -> Bool in
                let prev = sessionActive
                sessionActive = false
                return prev
            }
            if wasActive {
                try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
            }
        }
    }

    private static func convertBuffer(
        _ inputBuffer: AVAudioPCMBuffer,
        using converter: AVAudioConverter,
        to targetFormat: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        if inputBuffer.format == targetFormat {
            return inputBuffer
        }
        let ratio = targetFormat.sampleRate / max(1.0, inputBuffer.format.sampleRate)
        let outFrameCapacity = AVAudioFrameCount(max(1, Int(ceil(Double(inputBuffer.frameLength) * ratio)) + 32))
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outFrameCapacity) else {
            return nil
        }

        var error: NSError?
        let convertState = SpeechConvertState(buffer: inputBuffer)
        let status = converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if convertState.consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            convertState.consumed = true
            outStatus.pointee = .haveData
            return convertState.buffer
        }
        guard status != .error, error == nil, outputBuffer.frameLength > 0 else {
            return nil
        }
        return outputBuffer
    }

    private func emitThrottledLevel(for buffer: AVAudioPCMBuffer, handler: @Sendable (Float) -> Void) {
        let nowNs = DispatchTime.now().uptimeNanoseconds
        let shouldEmit = stateLock.withLock { () -> Bool in
            guard isRunning, nowNs - lastLevelDispatchNs >= 66_000_000 else { return false }
            lastLevelDispatchNs = nowNs
            return true
        }
        guard shouldEmit else { return }
        handler(Self.computeNormalizedRMS(from: buffer))
    }

    private static func computeNormalizedRMS(from buffer: AVAudioPCMBuffer) -> Float {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return 0 }

        var rawRMS: Double = 0
        if buffer.format.commonFormat == .pcmFormatFloat32, let ptr = buffer.floatChannelData?[0] {
            var sumSq: Double = 0
            for i in 0..<frameCount {
                let s = Double(ptr[i])
                sumSq += s * s
            }
            rawRMS = sqrt(sumSq / Double(frameCount))
        } else if buffer.format.commonFormat == .pcmFormatInt16, let ptr = buffer.int16ChannelData?[0] {
            var sumSq: Double = 0
            for i in 0..<frameCount {
                let s = Double(ptr[i]) / 32768.0
                sumSq += s * s
            }
            rawRMS = sqrt(sumSq / Double(frameCount))
        } else {
            return 0
        }

        guard rawRMS > 1e-6 else { return 0 }
        let db = 20.0 * log10(rawRMS)
        let scaled = (db + 55.0) / 49.0
        return Float(min(max(scaled, 0.0), 1.0))
    }

    private func registerInterruptionObserver() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] notification in
            guard let self,
                  let userInfo = notification.userInfo,
                  let rawType = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType) else {
                return
            }
            let handler = self.stateLock.withLock { () -> (@Sendable (AudioInterruptionEvent) -> Void)? in
                if type == .began {
                    self.sessionActive = false
                }
                return self.onInterruptionHandler
            }
            switch type {
            case .began:
                handler?(.began)
            case .ended:
                let rawOptions = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
                handler?(.ended(shouldResume: options.contains(.shouldResume)))
            @unknown default:
                break
            }
        }
    }
}
