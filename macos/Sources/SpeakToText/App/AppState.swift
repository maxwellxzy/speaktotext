import AppKit
import Combine
import Foundation
import OSLog
import SpeakToTextCore
import SwiftUI

public enum MainTab: String, CaseIterable, Identifiable {
    case console = "控制台"
    case connection = "连接与权限"
    case ai = "AI 接口"
    case prompts = "Prompt 预设"

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .console: return "gauge.with.dots.needle.33percent"
        case .connection: return "shield.checkered"
        case .ai: return "sparkles"
        case .prompts: return "doc.text"
        }
    }
}

public enum FloatingHUDState: Equatable {
    case hidden
    case listeningCompact
    case listeningPreview(sourceText: String)
    case listeningBilingual(sourceText: String, translatedText: String)
    case aiProcessing(presetName: String, rawText: String, streamedText: String)
    case done(title: String, subtitle: String)
    case aiError(message: String, rawText: String, presetId: String?)
}

@MainActor
public final class AppState: ObservableObject {
    private static let logger = Logger(subsystem: "com.speaktotext.mac", category: "Latency")

    // MARK: - Published UI & Synced Config
    @Published public var speechMode: SpeechMode {
        didSet {
            defaults.set(speechMode.rawValue, forKey: Keys.speechMode)
            if !isApplyingRemoteSync { pushSyncConfig() }
            Task { try? await activeASREngine.warmUp(locale: speechMode.sourceLocale) }
        }
    }
    @Published public var liveInject: Bool {
        didSet {
            defaults.set(liveInject, forKey: Keys.liveInject)
            if !isApplyingRemoteSync { pushSyncConfig() }
        }
    }
    @Published public var aiEnabled: Bool {
        didSet {
            defaults.set(aiEnabled, forKey: Keys.aiEnabled)
            if aiEnabled { ensureAPIKeyLoaded() }
            if !isApplyingRemoteSync { pushSyncConfig() }
        }
    }
    @Published public var asrEngineKind: ASREngineKind {
        didSet {
            defaults.set(asrEngineKind.rawValue, forKey: Keys.asrEngineKind)
            let kind = asrEngineKind
            let locale = speechMode.sourceLocale
            if kind == .cloudOpenAI {
                ensureCloudASRKeyLoaded()
            }
            Task {
                switch kind {
                case .sherpaParaformer:
                    try? await sherpaEngine.warmUp(locale: locale)
                case .appleFastStreaming, .appleDictation:
                    await appleSpeechEngine.setTranscriberKind(kind.appleTranscriberKind, warmLocale: locale)
                case .cloudOpenAI:
                    let key = await loadCloudASRKeyNow()
                    await cloudEngine.updateCredentials(config: cloudASRConfig, apiKey: key)
                    try? await cloudEngine.warmUp(locale: locale)
                }
            }
        }
    }
    @Published public var noiseMode: NoiseMode {
        didSet {
            defaults.set(noiseMode.rawValue, forKey: Keys.noiseMode)
            if !isApplyingRemoteSync { pushSyncConfig() }
            let targetMode = noiseMode
            let enrolled = voiceprintEnrolled
            Task {
                if targetMode == .off {
                    await speechDenoiser.unload()
                } else if targetMode == .general || (targetMode == .personal && enrolled) {
                    try? await speechDenoiser.prepareForSession(mode: targetMode)
                }
            }
        }
    }
    @Published public private(set) var voiceprintEnrolled: Bool = false
    @Published public private(set) var voiceprintDurationSeconds: Double = 0
    @Published public private(set) var isRecordingVoiceprint: Bool = false
    @Published public private(set) var voiceprintRecordProgress: Double = 0
    @Published public private(set) var voiceprintRecordLevel: Float = 0
    @Published public var voiceprintStatusMessage: String?
    @Published public private(set) var sherpaModelStatus: SherpaModelStatus = SherpaModelManager.shared.status()
    @Published public private(set) var denoiserModelStatus: SherpaModelStatus = SherpaModelManager.shared.denoiserStatus(for: .personal)

    // MARK: - Transport & Connection State
    @Published public var wifiEnabled: Bool {
        didSet {
            defaults.set(wifiEnabled, forKey: Keys.wifiEnabled)
            if hasStartedServices { restartTransports() }
        }
    }
    @Published public var awdlPeerToPeerEnabled: Bool {
        didSet {
            defaults.set(awdlPeerToPeerEnabled, forKey: Keys.awdlPeerToPeerEnabled)
            if hasStartedServices { restartTransports() }
        }
    }
    @Published public var btEnabled: Bool {
        didSet {
            defaults.set(btEnabled, forKey: Keys.btEnabled)
            if hasStartedServices { restartTransports() }
        }
    }
    @Published public var pairingToken: String {
        didSet {
            defaults.set(pairingToken, forKey: Keys.pairingToken)
        }
    }

    @Published public private(set) var activeTransport: TransportKind?
    @Published public private(set) var connectedDeviceName: String?
    @Published public private(set) var rttMs: Int?
    @Published public private(set) var wifiListeningPort: UInt16 = ProtocolConstants.defaultTCPPort
    @Published public private(set) var localIPv4: String = PairingQRCode.primaryLANIPv4()
    @Published public private(set) var lastTransportError: String?

    // MARK: - Audio & Recognition Session State
    @Published public private(set) var hudState: FloatingHUDState = .hidden
    @Published public private(set) var audioLevel: Float = 0
    @Published public private(set) var isRecordingSession: Bool = false

    // MARK: - AI Config & Presets
    @Published public var aiConfig: OpenAICompatConfig {
        didSet {
            if let data = try? JSONEncoder().encode(aiConfig) {
                defaults.set(data, forKey: Keys.aiConfig)
            }
        }
    }
    @Published public var apiKey: String {
        didSet {
            guard !isPopulatingAPIKeyFromKeychain else { return }
            hasLoadedAPIKey = true
            let keyToSave = apiKey
            Task.detached(priority: .utility) {
                _ = KeychainStore.saveAPIKey(keyToSave)
            }
        }
    }
    @Published public var cloudASRConfig: CloudASRConfig {
        didSet {
            if let data = try? JSONEncoder().encode(cloudASRConfig) {
                defaults.set(data, forKey: Keys.cloudASRConfig)
            }
            let cfg = cloudASRConfig
            let key = cloudASRAPIKey
            Task { await cloudEngine.updateCredentials(config: cfg, apiKey: key) }
        }
    }
    @Published public var cloudASRAPIKey: String {
        didSet {
            guard !isPopulatingCloudASRKeyFromKeychain else { return }
            hasLoadedCloudASRKey = true
            let keyToSave = cloudASRAPIKey
            let cfg = cloudASRConfig
            Task.detached(priority: .utility) {
                _ = KeychainStore.saveASRAPIKey(keyToSave)
            }
            Task { await cloudEngine.updateCredentials(config: cfg, apiKey: keyToSave) }
        }
    }
    public let presetStore: PromptPresetStore

    // MARK: - History, Latency & Diagnostics
    @Published public var selectedMainTab: MainTab = .console
    @Published public private(set) var history: [HistoryItem] = []
    @Published public private(set) var latencyTracker = LatencyHistoryTracker(capacity: 5)
    @Published public private(set) var diagnostics = SystemDiagnostics()
    @Published public var triggerTranslationPackDownload: Bool = false

    // MARK: - Core Services
    private let wifiServer = WiFiTCPServer(port: ProtocolConstants.defaultTCPPort)
    private let btServer = BluetoothRFCOMMServer()
    private let appleSpeechEngine: AppleSpeechEngine
    private let sherpaEngine = SherpaParaformerEngine()
    private let cloudEngine = CloudASREngine()
    private let speechDenoiser = SherpaSpeechDenoiser()
    private let voiceprintRecorder = VoiceprintRecorder()
    private let translator = IncrementalTranslator()
    private let aiClient = OpenAICompatClient()
    private let textInjector = TextInjector()
    private let defaults: UserDefaults
    private let pcmBridge = PCMPipelineBridge()

    private var activeASREngine: any ASREngine {
        switch asrEngineKind {
        case .sherpaParaformer: return sherpaEngine
        case .appleFastStreaming, .appleDictation: return appleSpeechEngine
        case .cloudOpenAI: return cloudEngine
        }
    }

    private var activeServer: (any TransportServer)? {
        switch activeTransport {
        case .wifi: return wifiServer
        case .bluetooth: return btServer
        case .none: return nil
        }
    }

    private var isApplyingRemoteSync = false
    private var hasStartedServices = false
    private var hasLoadedAPIKey = false
    private var isLoadingAPIKey = false
    private var isPopulatingAPIKeyFromKeychain = false
    private var hasLoadedCloudASRKey = false
    private var isLoadingCloudASRKey = false
    private var isPopulatingCloudASRKeyFromKeychain = false
    private var sessionStartTimeNs: UInt64 = 0
    private var asrReadyNs: UInt64 = 0
    private var lastLatencyMs: Int = 0
    private var sessionTranslationMsSamples: [Int] = []
    private var sessionInjectTotalMs: Int = 0
    private var currentRawText: String = ""
    private var currentTranslatedText: String = ""
    private var currentSessionPresetId: String?
    private var currentSessionLiveInject: Bool = true
    private var currentSessionAIEnabled: Bool = false
    private var currentSessionMode: SpeechMode = .zhToZh
    private var currentSessionNoiseMode: NoiseMode = .off
    private var currentSessionEngineKind: ASREngineKind = .sherpaParaformer
    private var currentSessionEngine: (any ASREngine)?
    private var isClientTextSession: Bool = false
    private var clientTextFirstPartialNs: UInt64?
    private var clientTextTranslatorReadyTask: Task<Void, Never>?

    private var audioSessionTask: Task<Void, Never>?
    private var aiTask: Task<Void, Never>?
    private var hudDismissTask: Task<Void, Never>?
    private var partialTranslationTask: Task<Void, Never>?

    private var heartbeatTask: Task<Void, Never>?
    private var pendingPingPayloads: [Data: UInt64] = [:]

    private var cancellables = Set<AnyCancellable>()

    private enum Keys {
        static let speechMode = "SpeakToText.speechMode"
        static let liveInject = "SpeakToText.liveInject"
        static let aiEnabled = "SpeakToText.aiEnabled"
        static let asrEngineKind = "SpeakToText.asrEngineKind"
        static let noiseMode = "SpeakToText.noiseMode"
        static let legacyTranscriberKind = "SpeakToText.transcriberKind"
        static let wifiEnabled = "SpeakToText.wifiEnabled"
        static let awdlPeerToPeerEnabled = "SpeakToText.awdlPeerToPeerEnabled"
        static let btEnabled = "SpeakToText.btEnabled"
        static let pairingToken = "SpeakToText.pairingToken"
        static let aiConfig = "SpeakToText.aiConfig"
        static let cloudASRConfig = "SpeakToText.cloudASRConfig"
        static let history = "SpeakToText.history"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let savedMode = defaults.string(forKey: Keys.speechMode).flatMap(SpeechMode.init(rawValue:)) ?? .zhToZh
        let initialSherpaStatus = SherpaModelManager.shared.status()
        let initialDenoiserStatus = SherpaModelManager.shared.denoiserStatus(for: .personal)
        let savedEngine: ASREngineKind
        if let raw = defaults.string(forKey: Keys.asrEngineKind), let parsed = ASREngineKind(rawValue: raw) {
            savedEngine = parsed
        } else if initialSherpaStatus.isInstalled {
            savedEngine = .sherpaParaformer
        } else if let legacyRaw = defaults.string(forKey: Keys.legacyTranscriberKind),
                  let legacyParsed = ASREngineKind(rawValue: legacyRaw) {
            savedEngine = legacyParsed
        } else {
            savedEngine = .appleFastStreaming
        }
        let savedNoiseMode = defaults.string(forKey: Keys.noiseMode).flatMap(NoiseMode.init(rawValue:)) ?? .off
        let vpValidation = VoiceprintRecorder.validateVoiceprintWAV(at: SherpaModelManager.shared.voiceprintURL)

        self.speechMode = savedMode
        self.asrEngineKind = savedEngine
        self.noiseMode = savedNoiseMode
        self.voiceprintEnrolled = vpValidation.valid
        self.voiceprintDurationSeconds = vpValidation.durationSeconds
        self.sherpaModelStatus = initialSherpaStatus
        self.denoiserModelStatus = initialDenoiserStatus
        self.appleSpeechEngine = AppleSpeechEngine(transcriberKind: savedEngine.appleTranscriberKind)
        self.liveInject = defaults.object(forKey: Keys.liveInject) as? Bool ?? true
        self.aiEnabled = defaults.object(forKey: Keys.aiEnabled) as? Bool ?? false
        self.wifiEnabled = defaults.object(forKey: Keys.wifiEnabled) as? Bool ?? true
        self.awdlPeerToPeerEnabled = defaults.object(forKey: Keys.awdlPeerToPeerEnabled) as? Bool ?? false
        self.btEnabled = defaults.object(forKey: Keys.btEnabled) as? Bool ?? true
        self.pairingToken = defaults.string(forKey: Keys.pairingToken) ?? ""

        if let cfgData = defaults.data(forKey: Keys.aiConfig),
           let decoded = try? JSONDecoder().decode(OpenAICompatConfig.self, from: cfgData) {
            self.aiConfig = decoded
        } else {
            self.aiConfig = OpenAICompatConfig()
        }
        if let cloudData = defaults.data(forKey: Keys.cloudASRConfig),
           let decodedCloud = try? JSONDecoder().decode(CloudASRConfig.self, from: cloudData) {
            self.cloudASRConfig = decodedCloud
        } else {
            self.cloudASRConfig = CloudASRConfig()
        }
        self.apiKey = ""
        self.cloudASRAPIKey = ""
        self.presetStore = PromptPresetStore(userDefaults: defaults)

        if let histData = defaults.data(forKey: Keys.history),
           let decodedHist = try? JSONDecoder().decode([HistoryItem].self, from: histData) {
            self.history = decodedHist
        }

        presetStore.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.refreshDiagnostics()
                }
            }
            .store(in: &cancellables)

        wireTransportCallbacks()
    }

    /// Starts network/Bluetooth listeners and warms up ASR only after the main RunLoop & window are up.
    public func startServicesIfNeeded() {
        guard !hasStartedServices else { return }
        hasStartedServices = true

        restartTransports()

        let shouldPreloadAPIKey = self.aiEnabled
        let engineKind = self.asrEngineKind
        let locale = self.speechMode.sourceLocale
        let initialNoise = self.noiseMode
        let enrolled = self.voiceprintEnrolled
        Task {
            await refreshDiagnostics()
            if shouldPreloadAPIKey {
                ensureAPIKeyLoaded()
            }
            if engineKind == .cloudOpenAI {
                let key = await loadCloudASRKeyNow()
                await cloudEngine.updateCredentials(config: cloudASRConfig, apiKey: key)
            } else if engineKind == .sherpaParaformer {
                try? await sherpaEngine.warmUp(locale: locale)
            } else {
                try? await appleSpeechEngine.warmUp(locale: locale)
            }
            if initialNoise == .general || (initialNoise == .personal && enrolled) {
                try? await speechDenoiser.prepareForSession(mode: initialNoise)
            }
        }
    }

    public func shutdown() {
        heartbeatTask?.cancel()
        audioSessionTask?.cancel()
        pcmBridge.endInputStream()
        aiTask?.cancel()
        hudDismissTask?.cancel()
        partialTranslationTask?.cancel()
        wifiServer.stop()
        btServer.stop()
    }

    public func refreshLANIP() {
        localIPv4 = PairingQRCode.primaryLANIPv4()
    }

    public func refreshDiagnostics() async {
        sherpaModelStatus = SherpaModelManager.shared.status()
        denoiserModelStatus = SherpaModelManager.shared.denoiserStatus(for: .personal)
        refreshVoiceprintStatus(pushSyncIfChanged: false)
        diagnostics = await PermissionChecker.collectDiagnostics()
    }

    public func refreshVoiceprintStatus(pushSyncIfChanged: Bool = true) {
        let validation = VoiceprintRecorder.validateVoiceprintWAV(at: SherpaModelManager.shared.voiceprintURL)
        let changed = (voiceprintEnrolled != validation.valid)
        voiceprintEnrolled = validation.valid
        voiceprintDurationSeconds = validation.durationSeconds
        if changed && pushSyncIfChanged {
            pushSyncConfig()
        }
    }

    public func startVoiceprintRecording() {
        guard !isRecordingVoiceprint else { return }
        isRecordingVoiceprint = true
        voiceprintRecordProgress = 0
        voiceprintRecordLevel = 0
        voiceprintStatusMessage = "请用正常语速连续朗读 4 秒（如：今天天气不错，我正在录制个人声纹样本）…"

        let destination = SherpaModelManager.shared.voiceprintURL
        Task { [weak self] in
            guard let self else { return }
            do {
                let recordedSeconds = try await self.voiceprintRecorder.recordVoiceprint(
                    to: destination,
                    durationSeconds: VoiceprintRecorder.defaultRecordDurationSeconds
                ) { [weak self] progress, level in
                    Task { @MainActor [weak self] in
                        self?.voiceprintRecordProgress = progress
                        self?.voiceprintRecordLevel = level
                    }
                }
                self.isRecordingVoiceprint = false
                self.voiceprintRecordProgress = 1.0
                self.voiceprintRecordLevel = 0
                self.refreshVoiceprintStatus(pushSyncIfChanged: true)
                self.voiceprintStatusMessage = String(format: "✓ 声纹录入成功（%.1fs），已自动启用本地声纹验证", recordedSeconds)
                await self.refreshDiagnostics()
                if self.noiseMode == .personal {
                    try? await self.speechDenoiser.prepareForSession(mode: .personal)
                }
            } catch {
                self.isRecordingVoiceprint = false
                self.voiceprintRecordProgress = 0
                self.voiceprintRecordLevel = 0
                self.voiceprintStatusMessage = "✕ \(error.localizedDescription)"
                await self.refreshDiagnostics()
            }
        }
    }

    public func deleteVoiceprint() {
        _ = VoiceprintRecorder.deleteVoiceprint(at: SherpaModelManager.shared.voiceprintURL)
        refreshVoiceprintStatus(pushSyncIfChanged: true)
        voiceprintStatusMessage = "已删除本地声纹样本"
        Task {
            if noiseMode == .personal {
                await speechDenoiser.unload()
            }
            await refreshDiagnostics()
        }
    }

    public func downloadDenoiserModels() {
        Task {
            do {
                try await SherpaModelManager.shared.downloadDenoiserModels { [weak self] stage in
                    Task { @MainActor [weak self] in
                        self?.denoiserModelStatus = .downloading(stage: stage)
                    }
                }
                await refreshDiagnostics()
                if noiseMode != .off {
                    try? await speechDenoiser.prepareForSession(mode: noiseMode)
                }
            } catch {
                denoiserModelStatus = SherpaModelManager.shared.denoiserStatus(for: .personal)
                lastTransportError = error.localizedDescription
            }
        }
    }

    public func openSherpaModelsDirectory() {
        SherpaModelManager.shared.openModelsDirectory()
    }

    public func downloadSherpaModels() {
        Task {
            do {
                try await SherpaModelManager.shared.downloadMissingModels { [weak self] stage in
                    Task { @MainActor [weak self] in
                        self?.sherpaModelStatus = .downloading(stage: stage)
                    }
                }
                await refreshDiagnostics()
                if asrEngineKind == .sherpaParaformer {
                    try? await sherpaEngine.warmUp(locale: speechMode.sourceLocale)
                }
            } catch {
                sherpaModelStatus = SherpaModelManager.shared.status()
                lastTransportError = error.localizedDescription
            }
        }
    }

    public func setActivePreset(_ id: String) {
        presetStore.activePresetId = id
        if !aiEnabled {
            aiEnabled = true
        } else {
            pushSyncConfig()
        }
    }

    public func notifyPresetsChanged() {
        pushSyncConfig(includePresets: true)
    }

    // MARK: - HUD User Actions

    public func injectRawFallbackFromHUD(_ rawText: String) {
        aiTask?.cancel()
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            dismissHUD()
            return
        }
        textInjector.beginSession()
        textInjector.commitFinalText(trimmed, preferPasteForBatch: true)
        recordHistory(trimmed, mode: currentSessionMode)
        if textInjector.didInjectInSession {
            showDoneHUD(title: "已直接上屏原文", subtitle: "原文零丢失")
        } else {
            showDoneHUD(title: "未获辅助功能权限", subtitle: "已存入历史记录，请前往系统设置授权")
        }
    }

    public func retryAIFromHUD(rawText: String, presetId: String?) {
        let preset = presetStore.preset(for: presetId)
        startAIPostProcessing(rawText: rawText, preset: preset, finalizeMs: 0, audioEndNs: DispatchTime.now().uptimeNanoseconds)
    }

    public func cancelAIFromHUD() {
        aiTask?.cancel()
        dismissHUD()
    }

    public func dismissHUD() {
        hudDismissTask?.cancel()
        hudState = .hidden
    }

    public func triggerDemoHUD() {
        hudDismissTask?.cancel()
        if speechMode.requiresTranslation {
            hudState = .listeningBilingual(
                sourceText: "这是一条无焦点悬浮预览框测试。",
                translatedText: "This is a non-activating floating HUD test."
            )
        } else {
            hudState = .listeningPreview(sourceText: "SpeakToText 悬浮预览框测试：无焦点浮窗已就绪，绝不抢占当前输入框光标。")
        }
        hudDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            self?.showDoneHUD(title: "悬浮框测试正常", subtitle: "无焦点 NSPanel · 就绪")
        }
    }

    public func ensureAPIKeyLoaded() {
        guard !hasLoadedAPIKey && !isLoadingAPIKey else { return }
        isLoadingAPIKey = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let loaded = KeychainStore.loadAPIKey()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isLoadingAPIKey = false
                self.hasLoadedAPIKey = true
                if self.apiKey.isEmpty && !loaded.isEmpty {
                    self.isPopulatingAPIKeyFromKeychain = true
                    self.apiKey = loaded
                    self.isPopulatingAPIKeyFromKeychain = false
                }
            }
        }
    }

    public func loadAPIKeyNow() async -> String {
        if hasLoadedAPIKey || !apiKey.isEmpty {
            return apiKey
        }
        let loaded = await Task.detached(priority: .userInitiated) {
            KeychainStore.loadAPIKey()
        }.value
        hasLoadedAPIKey = true
        if apiKey.isEmpty && !loaded.isEmpty {
            isPopulatingAPIKeyFromKeychain = true
            apiKey = loaded
            isPopulatingAPIKeyFromKeychain = false
        }
        return apiKey
    }

    public func testAIConnection() async throws -> OpenAITestResult {
        let resolvedKey = await loadAPIKeyNow()
        return try await aiClient.testConnection(config: aiConfig, apiKey: resolvedKey)
    }

    public func ensureCloudASRKeyLoaded() {
        guard !hasLoadedCloudASRKey && !isLoadingCloudASRKey else { return }
        isLoadingCloudASRKey = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let loaded = KeychainStore.loadASRAPIKey()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isLoadingCloudASRKey = false
                self.hasLoadedCloudASRKey = true
                if self.cloudASRAPIKey.isEmpty && !loaded.isEmpty {
                    self.isPopulatingCloudASRKeyFromKeychain = true
                    self.cloudASRAPIKey = loaded
                    self.isPopulatingCloudASRKeyFromKeychain = false
                }
            }
        }
    }

    public func loadCloudASRKeyNow() async -> String {
        if hasLoadedCloudASRKey || !cloudASRAPIKey.isEmpty {
            return cloudASRAPIKey
        }
        let loaded = await Task.detached(priority: .userInitiated) {
            KeychainStore.loadASRAPIKey()
        }.value
        hasLoadedCloudASRKey = true
        if cloudASRAPIKey.isEmpty && !loaded.isEmpty {
            isPopulatingCloudASRKeyFromKeychain = true
            cloudASRAPIKey = loaded
            isPopulatingCloudASRKeyFromKeychain = false
        }
        return cloudASRAPIKey
    }

    public func copyAIConfigToCloudASR() async {
        cloudASRConfig.baseURL = aiConfig.baseURL
        cloudASRConfig.timeoutSeconds = max(3, Int(aiConfig.timeoutSeconds.rounded()))
        let existingAIKey = await loadAPIKeyNow()
        if !existingAIKey.isEmpty {
            cloudASRAPIKey = existingAIKey
        }
        await cloudEngine.updateCredentials(config: cloudASRConfig, apiKey: cloudASRAPIKey)
    }

    public func testCloudASRConnection() async throws -> (endpointURL: String, latencyMs: Int, previewText: String) {
        let resolvedKey = await loadCloudASRKeyNow()
        return try await CloudASREngine.testConnection(config: cloudASRConfig, apiKey: resolvedKey)
    }

    // MARK: - Transport Management

    private func wireTransportCallbacks() {
        let startHotHandler: @Sendable () -> Void = { [weak self] in
            self?.pcmBridge.armPendingStart()
        }

        let pcmHandler: @Sendable (Data) -> Void = { [weak self] pcm in
            guard let self else { return }
            // Hot path: push PCM on network queue (zero @MainActor hop), throttle UI level to ~12Hz.
            if let throttledLevel = self.pcmBridge.pushPCM(pcm) {
                Task { @MainActor [weak self] in
                    guard let self, self.isRecordingSession else { return }
                    self.audioLevel = throttledLevel
                }
            }
        }

        wifiServer.onAudioStartHot = startHotHandler
        btServer.onAudioStartHot = startHotHandler
        wifiServer.onAudioPCM = pcmHandler
        btServer.onAudioPCM = pcmHandler

        wifiServer.onEvent = { [weak self] event in
            self?.handleTransportEvent(event, from: .wifi)
        }
        btServer.onEvent = { [weak self] event in
            self?.handleTransportEvent(event, from: .bluetooth)
        }
    }

    private func restartTransports() {
        lastTransportError = nil
        if wifiEnabled {
            do {
                wifiServer.includePeerToPeer = awdlPeerToPeerEnabled
                try wifiServer.start()
                wifiListeningPort = wifiServer.port
            } catch {
                lastTransportError = error.localizedDescription
            }
        } else {
            wifiServer.stop()
            if activeTransport == .wifi {
                clearActiveConnection()
            }
        }

        if btEnabled {
            do {
                try btServer.start()
            } catch {
                lastTransportError = error.localizedDescription
            }
        } else {
            btServer.stop()
            if activeTransport == .bluetooth {
                clearActiveConnection()
            }
        }
        refreshLANIP()
    }

    private func clearActiveConnection() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        pendingPingPayloads.removeAll()
        activeTransport = nil
        connectedDeviceName = nil
        rttMs = nil
    }

    private func handleTransportEvent(_ event: TransportEvent, from source: TransportKind) {
        switch event {
        case .connected(let deviceName, let transport, _):
            activeTransport = transport
            if connectedDeviceName == nil {
                connectedDeviceName = deviceName
            }
            rttMs = nil
            lastTransportError = nil
            startHeartbeatMonitor(for: transport)
        case .disconnected:
            if activeTransport == source {
                clearActiveConnection()
                if isRecordingSession {
                    Task { await handleAudioCancel() }
                }
            }
        case .error(let msg):
            lastTransportError = msg
        case .frameReceived(let frame, let transport):
            handleIncomingFrame(frame, from: transport)
        }
    }

    private func handleIncomingFrame(_ frame: ProtocolFrame, from transport: TransportKind) {
        switch frame.type {
        case .auth:
            handleAuth(frame.payload, from: transport)
        case .heartbeat:
            handleHeartbeat(frame.payload, from: transport)
        case .syncConfig:
            handleSyncConfig(frame.payload)
        case .audioStart:
            handleAudioStart(frame.payload, from: transport)
        case .audioPCM:
            // Fallback in case a transport delivers PCM via frameReceived
            _ = pcmBridge.pushPCM(frame.payload)
        case .audioEnd:
            Task { await handleAudioEnd() }
        case .audioCancel:
            Task { await handleAudioCancel() }
        case .clientTextStart:
            handleClientTextStart(frame.payload, from: transport)
        case .clientTextPartial:
            handleClientTextPartial(frame.payload)
        case .clientTextFinal:
            Task { await handleClientTextFinal(frame.payload) }
        default:
            break
        }
    }

    private func server(for transport: TransportKind) -> any TransportServer {
        transport == .wifi ? wifiServer : btServer
    }

    private func handleHeartbeat(_ payload: Data, from transport: TransportKind) {
        if !payload.isEmpty, let sentNs = pendingPingPayloads.removeValue(forKey: payload) {
            let now = DispatchTime.now().uptimeNanoseconds
            let measuredMs = max(1, LatencyMetrics.elapsedMs(from: sentNs, to: now))
            if activeTransport == transport {
                rttMs = measuredMs
            }
            return
        }
        server(for: transport).send(type: .heartbeat, payload: payload)
    }

    private func startHeartbeatMonitor(for transport: TransportKind) {
        heartbeatTask?.cancel()
        pendingPingPayloads.removeAll()
        heartbeatTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            while !Task.isCancelled {
                guard let self, self.activeTransport == transport else { break }
                self.sendPing(on: transport)
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func sendPing(on transport: TransportKind) {
        let now = DispatchTime.now().uptimeNanoseconds
        var beTimestamp = now.bigEndian
        let payload = withUnsafeBytes(of: &beTimestamp) { Data($0) }
        pendingPingPayloads[payload] = now
        if pendingPingPayloads.count > 8 {
            let cutoff = now > 30_000_000_000 ? now - 30_000_000_000 : 0
            pendingPingPayloads = pendingPingPayloads.filter { $0.value >= cutoff }
        }
        server(for: transport).send(type: .heartbeat, payload: payload)
    }

    private func handleAuth(_ payload: Data, from transport: TransportKind) {
        let auth = try? JSONDecoder().decode(AuthPayload.self, from: payload)
        let requiredToken = pairingToken.trimmingCharacters(in: .whitespacesAndNewlines)

        if !requiredToken.isEmpty && transport != .bluetooth {
            if auth?.token != requiredToken {
                let err = ErrorPayload(code: "AUTH_FAILED", message: "配对码校验失败")
                server(for: transport).sendJSON(type: .error, value: err)
                return
            }
        }

        activeTransport = transport
        let fallbackName = transport == .wifi ? "手机 (Wi-Fi)" : "手机 (蓝牙)"
        connectedDeviceName = auth?.device.isEmpty == false ? auth?.device : fallbackName
        rttMs = nil

        let authOK = AuthOKPayload(
            speechMode: speechMode.rawValue,
            liveInject: liveInject,
            aiEnabled: aiEnabled,
            activePresetId: presetStore.activePresetId,
            presets: presetStore.presets.map(\.summary),
            noiseMode: noiseMode.rawValue,
            voiceprintEnrolled: voiceprintEnrolled
        )
        server(for: transport).sendJSON(type: .authOK, value: authOK)
        startHeartbeatMonitor(for: transport)
    }

    private func handleSyncConfig(_ payload: Data) {
        guard let sync = try? JSONDecoder().decode(SyncConfigPayload.self, from: payload) else {
            return
        }
        isApplyingRemoteSync = true
        defer { isApplyingRemoteSync = false }

        if let modeRaw = sync.speechMode, let mode = SpeechMode(rawValue: modeRaw) {
            speechMode = mode
        }
        if let live = sync.liveInject {
            liveInject = live
        }
        if let ai = sync.aiEnabled {
            aiEnabled = ai
        }
        if let presetId = sync.activePresetId,
           presetStore.presets.contains(where: { $0.id == presetId }) {
            presetStore.activePresetId = presetId
        }
        if let noiseRaw = sync.noiseMode, let parsedNoise = NoiseMode(rawValue: noiseRaw) {
            noiseMode = parsedNoise
        }
    }

    public func pushSyncConfig(includePresets: Bool = false) {
        guard let server = activeServer else { return }
        let payload = SyncConfigPayload(
            speechMode: speechMode.rawValue,
            liveInject: liveInject,
            aiEnabled: aiEnabled,
            activePresetId: presetStore.activePresetId,
            presets: includePresets ? presetStore.presets.map(\.summary) : nil,
            noiseMode: noiseMode.rawValue,
            voiceprintEnrolled: voiceprintEnrolled
        )
        server.sendJSON(type: .syncConfig, value: payload)
    }

    // MARK: - Audio & Recognition Pipeline (Strict FIFO, Standby Warm Takeover)

    private func handleAudioStart(_ payload: Data, from transport: TransportKind) {
        hudDismissTask?.cancel()
        aiTask?.cancel()
        partialTranslationTask?.cancel()
        audioSessionTask?.cancel()
        clientTextTranslatorReadyTask?.cancel()
        clientTextTranslatorReadyTask = nil
        isClientTextSession = false
        clientTextFirstPartialNs = nil

        activeTransport = transport
        if let start = try? JSONDecoder().decode(AudioStartPayload.self, from: payload) {
            currentSessionMode = SpeechMode(rawValue: start.speechMode) ?? speechMode
            currentSessionLiveInject = start.liveInject
            currentSessionAIEnabled = start.aiEnabled
            currentSessionPresetId = start.presetId ?? presetStore.activePresetId
            currentSessionNoiseMode = start.noiseMode.flatMap(NoiseMode.init(rawValue:)) ?? noiseMode
        } else {
            currentSessionMode = speechMode
            currentSessionLiveInject = liveInject
            currentSessionAIEnabled = aiEnabled
            currentSessionPresetId = presetStore.activePresetId
            currentSessionNoiseMode = noiseMode
        }

        let startNs = DispatchTime.now().uptimeNanoseconds
        isRecordingSession = true
        sessionStartTimeNs = startNs
        asrReadyNs = startNs
        lastLatencyMs = 0
        sessionTranslationMsSamples = []
        sessionInjectTotalMs = 0
        currentRawText = ""
        currentTranslatedText = ""
        audioLevel = 0.08
        textInjector.beginSession()

        if currentSessionMode.requiresTranslation {
            hudState = .listeningBilingual(sourceText: "正在聆听…", translatedText: "")
        } else if currentSessionAIEnabled || !currentSessionLiveInject || asrEngineKind == .cloudOpenAI {
            hudState = .listeningPreview(sourceText: "")
        } else {
            hudState = .listeningCompact
        }

        let bufferingPolicy: AsyncStream<Data>.Continuation.BufferingPolicy =
            (currentSessionNoiseMode == .personal) ? .bufferingNewest(50) : .unbounded
        let (stream, continuation) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: bufferingPolicy)
        let boundStartNs = pcmBridge.beginSession(continuation: continuation, fallbackStartNs: startNs)
        sessionStartTimeNs = boundStartNs
        asrReadyNs = boundStartNs

        let mode = currentSessionMode
        let sessionNoiseMode = currentSessionNoiseMode
        let engineKind = asrEngineKind
        let engine = activeASREngine
        currentSessionEngineKind = engineKind
        currentSessionEngine = engine
        let cloudConfigSnapshot = cloudASRConfig
        let speechDenoiser = self.speechDenoiser
        let cloudEngineRef = self.cloudEngine
        let translatorRef = self.translator
        let pcmBridgeRef = self.pcmBridge

        audioSessionTask = Task.detached(priority: .userInitiated) { [weak self] in
            await translatorRef.reset()
            do {
                try Task.checkCancellation()
                try await speechDenoiser.prepareForSession(mode: sessionNoiseMode)

                if engineKind == .cloudOpenAI {
                    let resolvedKey = await self?.loadCloudASRKeyNow() ?? ""
                    await cloudEngineRef.updateCredentials(config: cloudConfigSnapshot, apiKey: resolvedKey)
                }

                try await engine.startSession(locale: mode.sourceLocale) { [weak self] partial in
                    let hasNonEmptyText = !partial.fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    let speechToCharMs = hasNonEmptyText ? pcmBridgeRef.markFirstCharIfNeeded() : 0
                    Task { @MainActor [weak self] in
                        self?.handleASRPartial(partial, speechToCharMs: speechToCharMs)
                    }
                }
                let readyNs = DispatchTime.now().uptimeNanoseconds
                await MainActor.run { [weak self] in
                    self?.asrReadyNs = readyNs
                }

                for await chunk in stream {
                    if Task.isCancelled { break }
                    if sessionNoiseMode == .off {
                        await engine.feedPCM16(chunk)
                    } else {
                        let denoised = await speechDenoiser.processPCM16(chunk)
                        if !denoised.pcm16.isEmpty {
                            let gated: Data
                            if sessionNoiseMode == .personal
                                && engineKind != .sherpaParaformer
                                && denoised.denoisedRMS < SherpaSpeechDenoiser.personalEnergyGateThreshold {
                                gated = SherpaSpeechDenoiser.silentPCM16(byteCount: denoised.pcm16.count)
                            } else {
                                gated = denoised.pcm16
                            }
                            await engine.feedPCM16(gated)
                        }
                    }
                }

                if !Task.isCancelled && sessionNoiseMode != .off {
                    let tail = await speechDenoiser.flush()
                    if !tail.isEmpty {
                        let tailRMS = SherpaSpeechDenoiser.pcm16RMS(tail)
                        let gatedTail: Data
                        if sessionNoiseMode == .personal
                            && engineKind != .sherpaParaformer
                            && tailRMS < SherpaSpeechDenoiser.personalEnergyGateThreshold {
                            gatedTail = SherpaSpeechDenoiser.silentPCM16(byteCount: tail.count)
                        } else {
                            gatedTail = tail
                        }
                        await engine.feedPCM16(gatedTail)
                    }
                }
            } catch is CancellationError {
                await speechDenoiser.reset()
                await engine.cancelSession()
            } catch {
                await speechDenoiser.reset()
                pcmBridgeRef.endInputStream()
                let code = (error is SpeechDenoiserError) ? "VOICEPRINT_REQUIRED" : "ASR_UNAVAILABLE"
                let message = error.localizedDescription
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.isRecordingSession = false
                    self.showDoneHUD(title: "无法启动识别", subtitle: message)
                    self.activeServer?.sendJSON(
                        type: .error,
                        value: ErrorPayload(code: code, message: message)
                    )
                }
            }
        }
    }

    private func handleASRPartial(_ partial: ASRPartialResult, speechToCharMs: Int) {
        guard isRecordingSession else { return }

        let hasNonEmptyText = !partial.fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasNonEmptyText && lastLatencyMs == 0 {
            lastLatencyMs = max(1, speechToCharMs)
        }

        let full = partial.fullText
        currentRawText = full

        if currentSessionMode.requiresTranslation {
            let mode = currentSessionMode
            let resetTask = clientTextTranslatorReadyTask
            partialTranslationTask?.cancel()
            partialTranslationTask = Task { [weak self] in
                guard let self else { return }
                await resetTask?.value
                let tStart = DispatchTime.now().uptimeNanoseconds
                do {
                    let translated = try await self.translator.translatePartial(full, mode: mode)
                    let tMs = LatencyMetrics.elapsedMs(from: tStart, to: DispatchTime.now().uptimeNanoseconds)
                    guard !Task.isCancelled, self.isRecordingSession else { return }
                    self.sessionTranslationMsSamples.append(tMs)
                    self.currentTranslatedText = translated
                    self.hudState = .listeningBilingual(sourceText: full, translatedText: translated)

                    if self.currentSessionLiveInject && !self.currentSessionAIEnabled {
                        let injStart = DispatchTime.now().uptimeNanoseconds
                        let res = self.textInjector.applyLiveText(translated)
                        if res != .noOp {
                            self.sessionInjectTotalMs += LatencyMetrics.elapsedMs(from: injStart, to: DispatchTime.now().uptimeNanoseconds)
                        }
                    }

                    let partialPayload = TextPartialPayload(
                        committed: partial.committed,
                        volatile: partial.volatile,
                        translated: translated,
                        latencyMs: self.lastLatencyMs
                    )
                    self.activeServer?.sendJSON(type: .textPartial, value: partialPayload)
                } catch {
                    self.hudState = .listeningBilingual(sourceText: full, translatedText: "（翻译准备中或离线包未就绪）")
                }
            }
        } else {
            if currentSessionAIEnabled || !currentSessionLiveInject {
                hudState = .listeningPreview(sourceText: full)
            } else {
                let injStart = DispatchTime.now().uptimeNanoseconds
                let res = textInjector.applyLiveText(full)
                if res != .noOp {
                    sessionInjectTotalMs += LatencyMetrics.elapsedMs(from: injStart, to: DispatchTime.now().uptimeNanoseconds)
                }
            }
            let partialPayload = TextPartialPayload(
                committed: partial.committed,
                volatile: partial.volatile,
                translated: "",
                latencyMs: lastLatencyMs
            )
            activeServer?.sendJSON(type: .textPartial, value: partialPayload)
        }
    }

    // MARK: - Client-Side Direct Text Streaming (0x30 / 0x31 / 0x32)

    private func handleClientTextStart(_ payload: Data, from transport: TransportKind) {
        hudDismissTask?.cancel()
        aiTask?.cancel()
        partialTranslationTask?.cancel()
        audioSessionTask?.cancel()
        audioSessionTask = nil
        pcmBridge.endInputStream()
        clientTextTranslatorReadyTask?.cancel()

        activeTransport = transport
        isClientTextSession = true
        currentSessionEngine = nil
        clientTextFirstPartialNs = nil

        if let start = try? JSONDecoder().decode(ClientTextStartPayload.self, from: payload) {
            currentSessionMode = SpeechMode(rawValue: start.speechMode) ?? speechMode
            currentSessionLiveInject = start.liveInject
            currentSessionAIEnabled = start.aiEnabled
            currentSessionPresetId = start.presetId ?? presetStore.activePresetId
        } else {
            currentSessionMode = speechMode
            currentSessionLiveInject = liveInject
            currentSessionAIEnabled = aiEnabled
            currentSessionPresetId = presetStore.activePresetId
        }

        let startNs = DispatchTime.now().uptimeNanoseconds
        isRecordingSession = true
        sessionStartTimeNs = startNs
        asrReadyNs = startNs
        lastLatencyMs = 0
        sessionTranslationMsSamples = []
        sessionInjectTotalMs = 0
        currentRawText = ""
        currentTranslatedText = ""
        audioLevel = 0.08
        textInjector.beginSession()

        let translatorRef = self.translator
        clientTextTranslatorReadyTask = Task {
            await translatorRef.reset()
        }

        if currentSessionMode.requiresTranslation {
            hudState = .listeningBilingual(sourceText: "手机转写中…", translatedText: "")
        } else if currentSessionAIEnabled || !currentSessionLiveInject {
            hudState = .listeningPreview(sourceText: "")
        } else {
            hudState = .listeningCompact
        }
    }

    private func handleClientTextPartial(_ payload: Data) {
        guard isRecordingSession, isClientTextSession,
              let partial = try? JSONDecoder().decode(ClientTextPartialPayload.self, from: payload) else {
            return
        }
        let result = ASRPartialResult(committed: partial.committed, volatile: partial.volatile)
        let hasNonEmpty = !result.fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let speechToCharMs: Int
        if hasNonEmpty {
            let nowNs = DispatchTime.now().uptimeNanoseconds
            if clientTextFirstPartialNs == nil {
                clientTextFirstPartialNs = nowNs
            }
            speechToCharMs = LatencyMetrics.elapsedMs(from: sessionStartTimeNs, to: nowNs)
        } else {
            speechToCharMs = 0
        }
        handleASRPartial(result, speechToCharMs: speechToCharMs)
    }

    private func handleClientTextFinal(_ payload: Data) async {
        guard isRecordingSession, isClientTextSession else { return }
        let finalArriveNs = DispatchTime.now().uptimeNanoseconds
        isRecordingSession = false
        audioLevel = 0
        partialTranslationTask?.cancel()

        await clientTextTranslatorReadyTask?.value
        clientTextTranslatorReadyTask = nil

        let decodedText = (try? JSONDecoder().decode(ClientTextFinalPayload.self, from: payload))?.text ?? ""
        let raw = decodedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? currentRawText : decodedText
        let finalizeMs = LatencyMetrics.elapsedMs(from: finalArriveNs, to: DispatchTime.now().uptimeNanoseconds)
        await finalizeAndDeliverOutput(rawText: raw, finalizeMs: finalizeMs, audioEndNs: finalArriveNs)
    }

    private func handleAudioCancel() async {
        isRecordingSession = false
        let wasClientText = isClientTextSession
        isClientTextSession = false
        clientTextTranslatorReadyTask?.cancel()
        clientTextTranslatorReadyTask = nil
        pcmBridge.endInputStream()
        audioSessionTask?.cancel()
        audioSessionTask = nil
        partialTranslationTask?.cancel()
        aiTask?.cancel()
        audioLevel = 0

        if !wasClientText {
            let engine = currentSessionEngine ?? activeASREngine
            currentSessionEngine = nil
            await speechDenoiser.reset()
            await engine.cancelSession()
        } else {
            currentSessionEngine = nil
        }

        textInjector.cancelSession()
        dismissHUD()
    }

    private func handleAudioEnd() async {
        guard isRecordingSession else { return }
        if isClientTextSession {
            await handleClientTextFinal(Data())
            return
        }
        let audioEndNs = DispatchTime.now().uptimeNanoseconds
        isRecordingSession = false
        audioLevel = 0

        pcmBridge.endInputStream()
        await audioSessionTask?.value
        audioSessionTask = nil
        partialTranslationTask?.cancel()

        let engine = currentSessionEngine ?? activeASREngine
        currentSessionEngine = nil
        let finalizedRaw: String
        do {
            let engineFinal = try await engine.finishSession()
            finalizedRaw = engineFinal.isEmpty ? currentRawText : engineFinal
        } catch {
            if currentRawText.isEmpty {
                let msg = error.localizedDescription
                activeServer?.sendJSON(type: .error, value: ErrorPayload(code: "ASR_FAILED", message: msg))
                showDoneHUD(title: "识别失败", subtitle: msg)
                return
            }
            finalizedRaw = currentRawText
        }
        let finalizeDoneNs = DispatchTime.now().uptimeNanoseconds
        let finalizeMs = LatencyMetrics.elapsedMs(from: audioEndNs, to: finalizeDoneNs)
        await finalizeAndDeliverOutput(rawText: finalizedRaw, finalizeMs: finalizeMs, audioEndNs: audioEndNs)
    }

    private func finalizeAndDeliverOutput(rawText: String, finalizeMs: Int, audioEndNs: UInt64) async {
        let trimmedRaw = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRaw.isEmpty else {
            dismissHUD()
            return
        }

        var finalizedTranslated = ""
        if currentSessionMode.requiresTranslation {
            let tStart = DispatchTime.now().uptimeNanoseconds
            do {
                finalizedTranslated = try await translator.finalize(trimmedRaw, mode: currentSessionMode)
                sessionTranslationMsSamples.append(
                    LatencyMetrics.elapsedMs(from: tStart, to: DispatchTime.now().uptimeNanoseconds)
                )
            } catch {
                finalizedTranslated = currentTranslatedText.isEmpty ? trimmedRaw : currentTranslatedText
            }
        }

        let baseOutput = currentSessionMode.requiresTranslation ? finalizedTranslated : trimmedRaw

        if currentSessionAIEnabled {
            let preset = presetStore.preset(for: currentSessionPresetId)
            startAIPostProcessing(
                rawText: baseOutput,
                translatedPrefix: finalizedTranslated,
                originalRaw: trimmedRaw,
                preset: preset,
                finalizeMs: finalizeMs,
                audioEndNs: audioEndNs
            )
        } else {
            let injStart = DispatchTime.now().uptimeNanoseconds
            let res = textInjector.commitFinalText(baseOutput, preferPasteForBatch: !currentSessionLiveInject)
            await textInjector.waitUntilIdle()
            let finalInjectMs = res == .noOp ? 0 : LatencyMetrics.elapsedMs(from: injStart, to: DispatchTime.now().uptimeNanoseconds)
            let totalInjectMs = max(sessionInjectTotalMs, finalInjectMs)

            let didInject = textInjector.didInjectInSession
            let totalEndToEndMs = LatencyMetrics.elapsedMs(from: audioEndNs, to: DispatchTime.now().uptimeNanoseconds)
            let finalPayload = TextFinalPayload(
                raw: trimmedRaw,
                translated: finalizedTranslated,
                final: baseOutput,
                injected: didInject,
                totalMs: totalEndToEndMs
            )
            activeServer?.sendJSON(type: .textFinal, value: finalPayload)
            recordHistory(baseOutput, mode: currentSessionMode)
            recordLatencyMetrics(
                finalizeMs: finalizeMs,
                injectMs: totalInjectMs,
                aiFirstTokenMs: nil,
                aiTotalMs: nil,
                totalEndToEndMs: totalEndToEndMs
            )

            if didInject {
                showDoneHUD(title: "已输入", subtitle: "\(totalEndToEndMs)ms · 定稿完成")
            } else {
                showDoneHUD(title: "未获辅助功能权限，未上屏", subtitle: "文本已保存至历史 · 请授权辅助功能")
            }
        }
    }

    private func startAIPostProcessing(
        rawText: String,
        translatedPrefix: String = "",
        originalRaw: String? = nil,
        preset: PromptPreset,
        finalizeMs: Int,
        audioEndNs: UInt64
    ) {
        aiTask?.cancel()
        hudDismissTask?.cancel()

        let aiStartNs = DispatchTime.now().uptimeNanoseconds
        hudState = .aiProcessing(presetName: preset.name, rawText: rawText, streamedText: "")

        let configSnapshot = aiConfig
        let shouldLiveStreamType = currentSessionLiveInject && preset.id != "bullets"

        aiTask = Task { [weak self] in
            guard let self else { return }
            let keySnapshot = await self.loadAPIKeyNow()
            var accumulated = ""
            var abortedLiveBecauseMultiline = false
            var aiFirstTokenMs: Int?

            do {
                for try await chunk in self.aiClient.streamChat(
                    config: configSnapshot,
                    apiKey: keySnapshot,
                    systemPrompt: preset.systemPrompt,
                    userText: rawText
                ) {
                    try Task.checkCancellation()
                    if aiFirstTokenMs == nil {
                        aiFirstTokenMs = LatencyMetrics.elapsedMs(from: aiStartNs, to: DispatchTime.now().uptimeNanoseconds)
                    }
                    accumulated += chunk
                    self.hudState = .aiProcessing(
                        presetName: preset.name,
                        rawText: rawText,
                        streamedText: accumulated
                    )

                    let delta = TextAIDeltaPayload(text: chunk, presetName: preset.name)
                    self.activeServer?.sendJSON(type: .textAIDelta, value: delta)

                    if shouldLiveStreamType && !abortedLiveBecauseMultiline {
                        if accumulated.contains("\n") {
                            abortedLiveBecauseMultiline = true
                            self.textInjector.cancelSession()
                        } else {
                            self.textInjector.applyLiveText(accumulated)
                        }
                    }
                }

                let aiTotalMs = LatencyMetrics.elapsedMs(from: aiStartNs, to: DispatchTime.now().uptimeNanoseconds)
                let finalAI = accumulated.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !finalAI.isEmpty else {
                    throw OpenAICompatError.emptyResponse
                }

                let injStart = DispatchTime.now().uptimeNanoseconds
                if !shouldLiveStreamType || abortedLiveBecauseMultiline {
                    self.textInjector.commitFinalText(finalAI, preferPasteForBatch: true)
                } else {
                    self.textInjector.commitFinalText(finalAI, preferPasteForBatch: false)
                }
                await self.textInjector.waitUntilIdle()
                let injectMs = LatencyMetrics.elapsedMs(from: injStart, to: DispatchTime.now().uptimeNanoseconds)

                let didInject = self.textInjector.didInjectInSession
                let totalEndToEndMs = LatencyMetrics.elapsedMs(from: audioEndNs, to: DispatchTime.now().uptimeNanoseconds)
                let finalPayload = TextFinalPayload(
                    raw: originalRaw ?? rawText,
                    translated: translatedPrefix,
                    final: finalAI,
                    injected: didInject,
                    totalMs: totalEndToEndMs
                )
                self.activeServer?.sendJSON(type: .textFinal, value: finalPayload)
                self.recordHistory(finalAI, mode: self.currentSessionMode)
                self.recordLatencyMetrics(
                    finalizeMs: finalizeMs,
                    injectMs: injectMs,
                    aiFirstTokenMs: aiFirstTokenMs,
                    aiTotalMs: aiTotalMs,
                    totalEndToEndMs: totalEndToEndMs
                )

                if didInject {
                    self.showDoneHUD(title: "已输入", subtitle: "\(totalEndToEndMs)ms · AI 定稿完成")
                } else {
                    self.showDoneHUD(title: "未获辅助功能权限，未上屏", subtitle: "AI 结果已保存至历史")
                }
            } catch is CancellationError {
                // Cancelled explicitly by user.
            } catch {
                if !self.textInjector.currentInjectedText.isEmpty {
                    self.textInjector.cancelSession()
                }
                let msg = error.localizedDescription
                self.hudState = .aiError(message: msg, rawText: rawText, presetId: preset.id)
                self.activeServer?.sendJSON(
                    type: .error,
                    value: ErrorPayload(code: "AI_FAILED", message: msg)
                )
            }
        }
    }

    private func recordLatencyMetrics(
        finalizeMs: Int,
        injectMs: Int,
        aiFirstTokenMs: Int?,
        aiTotalMs: Int?,
        totalEndToEndMs: Int
    ) {
        let isClientText = isClientTextSession
        let asrStartMs: Int
        let firstPcmMs: Int?
        let firstSpeechToCharMs: Int?

        if isClientText {
            asrStartMs = 0
            firstPcmMs = nil
            firstSpeechToCharMs = clientTextFirstPartialNs.map {
                LatencyMetrics.elapsedMs(from: sessionStartTimeNs, to: $0)
            }
        } else {
            let timings = pcmBridge.snapshotTimings()
            asrStartMs = LatencyMetrics.elapsedMs(from: timings.audioStartNs, to: asrReadyNs)
            firstPcmMs = timings.firstPcmNs.map { LatencyMetrics.elapsedMs(from: timings.audioStartNs, to: $0) }
            if let charNs = timings.firstCharNs {
                let base = timings.firstSpeechPcmNs ?? timings.firstPcmNs ?? timings.audioStartNs
                firstSpeechToCharMs = LatencyMetrics.elapsedMs(from: base, to: charNs)
            } else {
                firstSpeechToCharMs = nil
            }
        }

        let avgTransMs: Int?
        if !sessionTranslationMsSamples.isEmpty {
            avgTransMs = sessionTranslationMsSamples.reduce(0, +) / sessionTranslationMsSamples.count
        } else {
            avgTransMs = nil
        }

        let modeLabel = isClientText
            ? "手机端转写"
            : "\(currentSessionEngineKind.shortName) · \(currentSessionNoiseMode.displayName)"

        let metrics = LatencyMetrics(
            engineModeName: modeLabel,
            networkRttMs: rttMs,
            asrStartMs: asrStartMs,
            firstPcmMs: firstPcmMs,
            firstSpeechPcmToFirstCharMs: firstSpeechToCharMs,
            avgTranslationMs: avgTransMs,
            finalizeMs: finalizeMs,
            injectMs: injectMs,
            aiFirstTokenMs: aiFirstTokenMs,
            aiTotalMs: aiTotalMs,
            totalEndToEndMs: totalEndToEndMs
        )
        latencyTracker.append(metrics)
        let line = metrics.consoleLogLine
        Self.logger.info("\(line, privacy: .public)")
        print(line)
    }

    private func showDoneHUD(title: String, subtitle: String) {
        hudDismissTask?.cancel()
        hudState = .done(title: title, subtitle: subtitle)
        hudDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
            guard !Task.isCancelled else { return }
            self?.hudState = .hidden
        }
    }

    private func recordHistory(_ text: String, mode: SpeechMode) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        history.insert(HistoryItem(text: trimmed, modeDisplay: mode.displayName), at: 0)
        if history.count > 20 {
            history = Array(history.prefix(20))
        }
        if let data = try? JSONEncoder().encode(history) {
            defaults.set(data, forKey: Keys.history)
        }
    }
}
