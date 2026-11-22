import AVFoundation
import Foundation
@preconcurrency import Speech

/// macOS 26+ on-device streaming ASR powered by `SpeechAnalyzer`.
/// Supports ultra-low-latency `SpeechTranscriber(.fastResults)` (default) and `DictationTranscriber`,
/// maintains a pre-warmed **Standby Session** for <5ms session takeover, and requests 16kHz audio
/// via `considering: source16kFormat` to eliminate redundant 48kHz resampling.
public actor AppleSpeechEngine: ASREngine {
    private struct PreparedLocaleInfo {
        let resolvedLocale: Locale
        let audioFormat: AVAudioFormat
    }

    private struct StandbySession {
        let localeKey: String
        let kind: AppleTranscriberKind
        let analyzer: AnyObject
        let module: AnyObject
        let inputContinuation: Any
        let converter: PCMBufferConverter
    }

    private struct ActiveSession {
        let localeKey: String
        let kind: AppleTranscriberKind
        let analyzer: AnyObject
        let inputContinuation: Any
        let converter: PCMBufferConverter
        let resultTask: Task<Void, Never>
        var committed: String
        var volatile: String
    }

    private var transcriberKind: AppleTranscriberKind
    private var preparedCache: [String: PreparedLocaleInfo] = [:]
    private var standbySession: StandbySession?
    private var standbyBuildTask: Task<Void, Never>?
    private var currentSession: ActiveSession?
    private var lastLocale: Locale = Locale(identifier: "zh-Hans-CN")

    public init(transcriberKind: AppleTranscriberKind = .fastStreaming) {
        self.transcriberKind = transcriberKind
    }

    public static func authorizationStatus() -> SFSpeechRecognizerAuthorizationStatus {
        SFSpeechRecognizer.authorizationStatus()
    }

    public static func requestAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    public func currentTranscriberKind() -> AppleTranscriberKind {
        transcriberKind
    }

    public func setTranscriberKind(_ kind: AppleTranscriberKind, warmLocale: Locale) async {
        guard kind != transcriberKind else { return }
        transcriberKind = kind
        lastLocale = warmLocale
        await invalidateStandby()
        try? await warmUp(locale: warmLocale)
    }

    public func warmUp(locale: Locale) async throws {
        guard #available(macOS 26.0, *) else {
            throw ASRError.unsupportedOS
        }
        lastLocale = locale
        if let standby = standbySession,
           standby.localeKey == locale.identifier && standby.kind == transcriberKind {
            return
        }
        await invalidateStandby()
        let standby = try await createStandbySession(for: locale, kind: transcriberKind)
        // Guard against races during await: cancellation, started session, or changed locale/kind.
        guard !Task.isCancelled,
              currentSession == nil,
              transcriberKind == standby.kind,
              lastLocale.identifier == standby.localeKey else {
            await teardownStandby(standby)
            return
        }
        if let existing = standbySession {
            standbySession = nil
            await teardownStandby(existing)
        }
        standbySession = standby
    }

    public func startSession(
        locale: Locale,
        onPartial: @escaping @Sendable (ASRPartialResult) -> Void
    ) async throws {
        guard #available(macOS 26.0, *) else {
            throw ASRError.unsupportedOS
        }

        lastLocale = locale
        await cancelSessionOnly()

        let activeStandby: StandbySession
        if let ready = standbySession,
           ready.localeKey == locale.identifier && ready.kind == transcriberKind {
            standbySession = nil
            activeStandby = ready
        } else {
            await invalidateStandby()
            activeStandby = try await createStandbySession(for: locale, kind: transcriberKind)
        }

        let resultTask = startResultStreamTask(module: activeStandby.module, kind: activeStandby.kind, onPartial: onPartial)
        currentSession = ActiveSession(
            localeKey: activeStandby.localeKey,
            kind: activeStandby.kind,
            analyzer: activeStandby.analyzer,
            inputContinuation: activeStandby.inputContinuation,
            converter: activeStandby.converter,
            resultTask: resultTask,
            committed: "",
            volatile: ""
        )
    }

    public func feedPCM16(_ data: Data) async {
        guard #available(macOS 26.0, *),
              let session = currentSession,
              let continuation = session.inputContinuation as? AsyncStream<AnalyzerInput>.Continuation,
              let buffer = session.converter.convert(data) else {
            return
        }
        continuation.yield(AnalyzerInput(buffer: buffer))
    }

    public func finishSession() async throws -> String {
        guard #available(macOS 26.0, *),
              let session = currentSession,
              let analyzer = session.analyzer as? SpeechAnalyzer,
              let continuation = session.inputContinuation as? AsyncStream<AnalyzerInput>.Continuation else {
            return ""
        }

        continuation.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        _ = await session.resultTask.value

        let finalText = (currentSession?.committed ?? "") + (currentSession?.volatile ?? "")
        let localeToReplenish = lastLocale
        currentSession = nil

        scheduleStandbyReplenish(for: localeToReplenish)
        return finalText
    }

    public func cancelSession() async {
        await cancelSessionOnly()
        scheduleStandbyReplenish(for: lastLocale)
    }

    private func cancelSessionOnly() async {
        guard #available(macOS 26.0, *),
              let session = currentSession else {
            return
        }
        if let continuation = session.inputContinuation as? AsyncStream<AnalyzerInput>.Continuation {
            continuation.finish()
        }
        if let analyzer = session.analyzer as? SpeechAnalyzer {
            await analyzer.cancelAndFinishNow()
        }
        session.resultTask.cancel()
        currentSession = nil
    }

    private func scheduleStandbyReplenish(for locale: Locale) {
        guard #available(macOS 26.0, *) else { return }
        standbyBuildTask?.cancel()
        standbyBuildTask = Task { [weak self] in
            try? await self?.warmUp(locale: locale)
        }
    }

    private func invalidateStandby() async {
        standbyBuildTask?.cancel()
        standbyBuildTask = nil
        if let standby = standbySession {
            standbySession = nil
            await teardownStandby(standby)
        }
    }

    private func teardownStandby(_ standby: StandbySession) async {
        if #available(macOS 26.0, *) {
            if let continuation = standby.inputContinuation as? AsyncStream<AnalyzerInput>.Continuation {
                continuation.finish()
            }
            if let analyzer = standby.analyzer as? SpeechAnalyzer {
                await analyzer.cancelAndFinishNow()
            }
        }
    }

    private func recordResult(segment: String, isFinal: Bool) -> ASRPartialResult? {
        guard var session = currentSession else { return nil }
        if isFinal {
            session.committed += segment
            session.volatile = ""
        } else {
            session.volatile = segment
        }
        currentSession = session
        return ASRPartialResult(committed: session.committed, volatile: session.volatile)
    }

    @available(macOS 26.0, *)
    private func startResultStreamTask(
        module: AnyObject,
        kind: AppleTranscriberKind,
        onPartial: @escaping @Sendable (ASRPartialResult) -> Void
    ) -> Task<Void, Never> {
        let speechTranscriber = (kind == .fastStreaming) ? (module as? SpeechTranscriber) : nil
        let dictation = (speechTranscriber == nil) ? (module as? DictationTranscriber) : nil

        return Task { [weak self] in
            do {
                if let speechTranscriber {
                    for try await result in speechTranscriber.results {
                        let segment = String(result.text.characters)
                        let isFinal = result.isFinal
                        if let partial = await self?.recordResult(segment: segment, isFinal: isFinal) {
                            onPartial(partial)
                        }
                    }
                } else if let dictation {
                    for try await result in dictation.results {
                        let segment = String(result.text.characters)
                        let isFinal = result.isFinal
                        if let partial = await self?.recordResult(segment: segment, isFinal: isFinal) {
                            onPartial(partial)
                        }
                    }
                }
            } catch {
                // Cancellation or teardown closes result stream cleanly.
            }
        }
    }

    @available(macOS 26.0, *)
    private func createStandbySession(for locale: Locale, kind: AppleTranscriberKind) async throws -> StandbySession {
        let info = try await ensureLocalePrepared(for: locale, kind: kind)
        let module = makeModule(locale: info.resolvedLocale, kind: kind)
        let converter = try PCMBufferConverter(targetFormat: info.audioFormat)

        let options = SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .processLifetime)
        let analyzer = SpeechAnalyzer(modules: [module], options: options)
        try await analyzer.prepareToAnalyze(in: info.audioFormat)

        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        try await analyzer.start(inputSequence: stream)

        return StandbySession(
            localeKey: locale.identifier,
            kind: kind,
            analyzer: analyzer,
            module: module,
            inputContinuation: continuation,
            converter: converter
        )
    }

    @available(macOS 26.0, *)
    private func makeModule(locale: Locale, kind: AppleTranscriberKind) -> any SpeechModule {
        switch kind {
        case .fastStreaming:
            return SpeechTranscriber(
                locale: locale,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults, .fastResults],
                attributeOptions: []
            )
        case .dictation:
            return DictationTranscriber(
                locale: locale,
                contentHints: [],
                transcriptionOptions: [.punctuation],
                reportingOptions: [.volatileResults, .frequentFinalization],
                attributeOptions: []
            )
        }
    }

    /// Resolves the best matching locale from `supported`, prioritizing Simplified Chinese (`Hans` / `CN`)
    /// and never allowing a Simplified Chinese request (`zh-CN` / `zh-Hans-CN`) to fall back to `zh_TW` / `zh_HK` / `Hant`.
    public static func resolveBestLocale(requested: Locale, supported: [Locale]) -> Locale? {
        let reqLang = requested.language.languageCode?.identifier.lowercased()
        let reqRegion = requested.language.region?.identifier.lowercased()
        let rawReqScript = requested.language.script?.identifier.lowercased()

        let wantsSimplifiedZh = (reqLang == "zh") && (rawReqScript == "hans" || (rawReqScript == nil && reqRegion == "cn"))
        let effectiveReqScript = rawReqScript ?? (wantsSimplifiedZh ? "hans" : nil)

        let traditionalRegions: Set<String> = ["tw", "hk", "mo"]

        func isTraditionalChinese(_ loc: Locale) -> Bool {
            let lang = loc.language.languageCode?.identifier.lowercased()
            guard lang == "zh" else { return false }
            let script = loc.language.script?.identifier.lowercased()
            let region = loc.language.region?.identifier.lowercased()
            if script == "hant" { return true }
            if let region, traditionalRegions.contains(region) { return true }
            return false
        }

        let sameLanguage = supported.filter {
            $0.language.languageCode?.identifier.lowercased() == reqLang
        }
        guard !sameLanguage.isEmpty else { return nil }

        let candidates = wantsSimplifiedZh
            ? sameLanguage.filter { !isTraditionalChinese($0) }
            : sameLanguage

        guard !candidates.isEmpty else { return nil }

        let normalizedRequested = requested.identifier.replacingOccurrences(of: "_", with: "-").lowercased()

        if let exact = candidates.first(where: {
            $0.identifier.replacingOccurrences(of: "_", with: "-").lowercased() == normalizedRequested
        }) {
            return exact
        }

        if let effectiveReqScript, let reqRegion,
           let matchAll = candidates.first(where: {
               let candScript = $0.language.script?.identifier.lowercased()
               let candRegion = $0.language.region?.identifier.lowercased()
               return candRegion == reqRegion && (candScript == effectiveReqScript || candScript == nil)
           }) {
            return matchAll
        }

        if let effectiveReqScript,
           let matchScript = candidates.first(where: {
               $0.language.script?.identifier.lowercased() == effectiveReqScript
           }) {
            return matchScript
        }

        if let reqRegion,
           let matchRegion = candidates.first(where: {
               $0.language.region?.identifier.lowercased() == reqRegion
           }) {
            return matchRegion
        }

        return candidates.first
    }

    @available(macOS 26.0, *)
    private func ensureLocalePrepared(for locale: Locale, kind: AppleTranscriberKind) async throws -> PreparedLocaleInfo {
        let cacheKey = "\(kind.rawValue)|\(locale.identifier)"
        if let cached = preparedCache[cacheKey] {
            return cached
        }

        let systemEquivalent: Locale?
        let supported: [Locale]
        switch kind {
        case .fastStreaming:
            systemEquivalent = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
            supported = await SpeechTranscriber.supportedLocales
        case .dictation:
            systemEquivalent = await DictationTranscriber.supportedLocale(equivalentTo: locale)
            supported = await DictationTranscriber.supportedLocales
        }

        let wantsSimplifiedZh = locale.language.languageCode?.identifier.lowercased() == "zh"
            && (locale.language.script?.identifier.lowercased() == "hans"
                || locale.language.region?.identifier.lowercased() == "cn")

        let resolvedLocale: Locale
        if let eq = systemEquivalent,
           !(wantsSimplifiedZh && (eq.language.script?.identifier.lowercased() == "hant"
                || ["tw", "hk", "mo"].contains(eq.language.region?.identifier.lowercased() ?? ""))) {
            resolvedLocale = eq
        } else if let best = Self.resolveBestLocale(requested: locale, supported: supported) {
            resolvedLocale = best
        } else {
            throw ASRError.localeUnsupported(locale.identifier)
        }

        let module = makeModule(locale: resolvedLocale, kind: kind)
        let status = await AssetInventory.status(forModules: [module])
        switch status {
        case .installed:
            break
        case .supported, .downloading:
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                try await request.downloadAndInstall()
            }
        case .unsupported:
            throw ASRError.localeUnsupported(resolvedLocale.identifier)
        @unknown default:
            break
        }

        let source16kFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16000,
            channels: 1,
            interleaved: true
        )
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [module],
            considering: source16kFormat
        ) else {
            throw ASRError.audioFormatError("SpeechAnalyzer 未返回兼容音频格式")
        }

        let info = PreparedLocaleInfo(resolvedLocale: resolvedLocale, audioFormat: format)
        preparedCache[cacheKey] = info
        return info
    }
}
