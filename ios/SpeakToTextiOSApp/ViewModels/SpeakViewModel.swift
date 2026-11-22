import Foundation
import SpeakToTextiOSCore
import SwiftUI
import UIKit

public enum AppTab: Hashable, Sendable {
    case voice
    case connect
}

public enum TalkMode: String, CaseIterable, Sendable {
    case hold
    case tap

    public var displayName: String {
        switch self {
        case .hold: return "按住说话"
        case .tap: return "点按连续说"
        }
    }
}

public struct RecentMacRecord: Codable, Equatable, Sendable {
    public let name: String
    public let host: String
    public let port: UInt16
    public let token: String
}

@MainActor
public final class SpeakViewModel: ObservableObject {
    // MARK: - Navigation & System State
    @Published public var selectedTab: AppTab = .voice
    @Published public var keepScreenAwake: Bool = false {
        didSet {
            UIApplication.shared.isIdleTimerDisabled = keepScreenAwake
        }
    }

    // MARK: - Discovery & Connection
    public let discoveryBrowser = MacDiscoveryBrowser()
    @Published public private(set) var connectionState: PeerConnectionState = .disconnected(reason: nil)
    @Published public var manualHost: String = "192.168.31.104"
    @Published public var manualPort: String = "\(ProtocolConstants.defaultTCPPort)"
    @Published public var pairingToken: String = ""
    @Published public var recentMac: RecentMacRecord?
    @Published public var connectionError: String? {
        didSet {
            if let connectionError, !connectionError.isEmpty {
                lastErrorForFeedback = connectionError
            }
        }
    }

    // MARK: - Bidirectional Synced Config
    @Published public private(set) var speechMode: SpeechMode = .zhToZh
    @Published public private(set) var liveInject: Bool = true
    @Published public private(set) var noiseMode: NoiseMode = .off
    @Published public private(set) var voiceprintEnrolled: Bool = false
    @Published public private(set) var aiEnabled: Bool = false
    @Published public private(set) var activePresetId: String = "typo"
    @Published public private(set) var presets: [PresetSummary] = PresetSummary.builtinDefaults

    // MARK: - Voice Input & Echo State
    @Published public private(set) var recognitionLocation: RecognitionLocation
    public let isIOS26OrLater: Bool
    public let onDeviceCapabilityLabel: String
    @Published public var talkMode: TalkMode = .hold
    @Published public private(set) var isRecording: Bool = false
    @Published public private(set) var isCancellingSwipe: Bool = false
    @Published public private(set) var audioLevel: Float = 0
    @Published public private(set) var recordingElapsedSec: TimeInterval = 0
    @Published public private(set) var echoStatus: String = "准备就绪 · 20ms 低延迟采音"
    @Published public private(set) var committedText: String = ""
    @Published public private(set) var volatileText: String = ""
    @Published public private(set) var translatedText: String = ""
    @Published public private(set) var aiStreamText: String = ""
    @Published public private(set) var finalText: String = ""
    @Published public private(set) var lastLatencyMs: Int?
    @Published public var errorBanner: String? {
        didSet {
            if let errorBanner, !errorBanner.isEmpty {
                lastErrorForFeedback = errorBanner
            }
        }
    }
    @Published public var toastMessage: String?

    // MARK: - Feedback State
    @Published public var isFeedbackSheetPresented: Bool = false
    @Published public private(set) var feedbackInitialCategory: FeedbackCategory = .bug
    @Published public private(set) var feedbackDraftSummary: String = ""
    @Published public private(set) var lastErrorForFeedback: String?
    private var eventLog = FeedbackEventRingBuffer(capacity: 20)

    // MARK: - Private Services
    private let tcpClient = PeerTCPClient()
    private let audioEngine = LowLatencyAudioEngine()
    private let onDeviceSpeechEngine = IOSOnDeviceSpeechEngine()
    private let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private let heavyImpact = UIImpactFeedbackGenerator(style: .heavy)
    private let streamGateLock = NSLock()
    private nonisolated(unsafe) var isStreamingAudio: Bool = false
    private var activeSessionID: UUID?
    private var activeSessionLocation: RecognitionLocation = .desktopAudio
    private var lastSentPartialPair: (String, String)?
    private var recordingTimer: Task<Void, Never>?
    private var prewarmTask: Task<Void, Never>?
    private var backgroundCleanupTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var recordingStartDate: Date?

    private enum DefaultsKey {
        static let recentMac = "speaktotext.ios.recentMac"
        static let manualHost = "speaktotext.ios.manualHost"
        static let manualPort = "speaktotext.ios.manualPort"
        static let pairingToken = "speaktotext.ios.pairingToken"
        static let talkMode = "speaktotext.ios.talkMode"
        static let recognitionLocation = "speaktotext.ios.recognitionLocation"
    }

    public init() {
        let os26Plus = IOSOnDeviceSpeechEngine.isIOS26OrLater
        self.isIOS26OrLater = os26Plus
        self.onDeviceCapabilityLabel = os26Plus
            ? "检测到 iOS 26+ · 默认启用本机 \(IOSOnDeviceSpeechEngine.activeSource.displayName)"
            : "当前系统低于 iOS 26 · 默认传 20ms 语音给电脑识别"
        self.recognitionLocation = RecognitionRouting.defaultLocation(isIOS26OrLater: os26Plus)

        loadPersistedState()
        self.echoStatus = self.recognitionLocation == .onDevice
            ? "准备就绪 · \(IOSOnDeviceSpeechEngine.activeSource.displayName) 直传"
            : "准备就绪 · 20ms 低延迟采音"
        bindServices()
        discoveryBrowser.start()
    }

    // MARK: - Computed Helpers

    public var isConnected: Bool {
        connectionState.isConnected
    }

    public var connectedMacName: String {
        switch connectionState {
        case .connected(let name, _, _):
            return name
        case .connecting(let name), .authenticating(let name):
            return name
        case .disconnected:
            return "未连接 Mac"
        }
    }

    public var channelStatusText: String {
        switch connectionState {
        case .disconnected:
            return "等待连接"
        case .connecting:
            return "连接中…"
        case .authenticating:
            return "鉴权中…"
        case .connected(_, let channel, let rtt):
            if let rtt {
                return "\(channel) · \(rtt)ms"
            }
            return channel
        }
    }

    public var displaySourceText: String {
        committedText + volatileText
    }

    public var displayEchoText: String {
        if !aiStreamText.isEmpty {
            return aiStreamText
        }
        if !finalText.isEmpty {
            return finalText
        }
        if speechMode.requiresTranslation && !translatedText.isEmpty {
            return translatedText
        }
        let combined = displaySourceText
        if !combined.isEmpty {
            return combined
        }
        return "按住底部大按钮说话，文字将实时进入 Mac 当前光标；上滑可安全撤回本次已输入文字。"
    }

    public var hasCopyableEcho: Bool {
        !aiStreamText.isEmpty || !finalText.isEmpty || !translatedText.isEmpty || !displaySourceText.isEmpty
    }

    // MARK: - Binding & Persistence

    private func bindServices() {
        tcpClient.onEvent = { [weak self] event in
            self?.handleClientEvent(event)
        }

        let client = tcpClient
        audioEngine.onPCMFrame = { [weak self] frame in
            guard let self else { return }
            let canSend = self.streamGateLock.withLock { self.isStreamingAudio }
            guard canSend else { return }
            // Directly enqueue onto PeerTCPClient's serial networkQueue (no @MainActor hop, strict FIFO order).
            client.sendAudioPCM(frame)
        }

        audioEngine.onAudioLevel = { [weak self] level in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.audioLevel = self.isRecording ? level : 0
            }
        }

        audioEngine.onInterruption = { [weak self] interruption in
            Task { @MainActor [weak self] in
                self?.handleAudioInterruption(interruption)
            }
        }
    }

    private func loadPersistedState() {
        let defaults = UserDefaults.standard
        if let host = defaults.string(forKey: DefaultsKey.manualHost), !host.isEmpty {
            manualHost = host
        }
        if let port = defaults.string(forKey: DefaultsKey.manualPort), !port.isEmpty {
            manualPort = port
        }
        if let token = defaults.string(forKey: DefaultsKey.pairingToken) {
            pairingToken = token
        }
        if let talkRaw = defaults.string(forKey: DefaultsKey.talkMode),
           let mode = TalkMode(rawValue: talkRaw) {
            talkMode = mode
        }
        if let locRaw = defaults.string(forKey: DefaultsKey.recognitionLocation),
           let location = RecognitionLocation(rawValue: locRaw) {
            recognitionLocation = location
        }
        if let data = defaults.data(forKey: DefaultsKey.recentMac),
           let record = try? JSONDecoder().decode(RecentMacRecord.self, from: data) {
            recentMac = record
        }
    }

    private func saveRecentMac(_ record: RecentMacRecord) {
        recentMac = record
        manualHost = record.host
        manualPort = "\(record.port)"
        pairingToken = record.token
        let defaults = UserDefaults.standard
        defaults.set(record.host, forKey: DefaultsKey.manualHost)
        defaults.set("\(record.port)", forKey: DefaultsKey.manualPort)
        defaults.set(record.token, forKey: DefaultsKey.pairingToken)
        if let data = try? JSONEncoder().encode(record) {
            defaults.set(data, forKey: DefaultsKey.recentMac)
        }
    }

    public func setTalkMode(_ mode: TalkMode) {
        if isRecording {
            cancelActiveRecording()
        }
        talkMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: DefaultsKey.talkMode)
    }

    public func setRecognitionLocation(_ location: RecognitionLocation) {
        guard recognitionLocation != location else { return }
        if isRecording {
            cancelActiveRecording()
        }
        let previous = recognitionLocation
        recognitionLocation = location
        UserDefaults.standard.set(location.rawValue, forKey: DefaultsKey.recognitionLocation)
        recordEvent(location == .onDevice ? "mode=onDevice" : "mode=desktopAudio")
        echoStatus = location == .onDevice
            ? "准备就绪 · \(IOSOnDeviceSpeechEngine.activeSource.displayName) 直传"
            : "准备就绪 · 20ms 低延迟采音"

        // Cleanly hand off AVAudioSession between engines before prewarming the newly selected engine.
        prewarmTask?.cancel()
        let pendingCleanup = backgroundCleanupTask
        backgroundCleanupTask = nil
        pendingCleanup?.cancel()
        let currentSpeechMode = speechMode
        let currentNoiseMode = noiseMode
        let speechEngine = onDeviceSpeechEngine
        let pcmEngine = audioEngine
        prewarmTask = Task {
            await pendingCleanup?.value
            if previous == .onDevice {
                await speechEngine.deactivateSession()
            } else {
                pcmEngine.deactivateSession()
            }
            guard !Task.isCancelled else { return }
            if location == .onDevice {
                await speechEngine.prewarm(speechMode: currentSpeechMode, noiseMode: currentNoiseMode)
            } else {
                pcmEngine.prewarm(noiseMode: currentNoiseMode)
            }
        }
    }

    public func prewarmActiveEngine() {
        mediumImpact.prepare()
        lightImpact.prepare()
        heavyImpact.prepare()
        guard !isRecording else { return }
        prewarmTask?.cancel()
        let pendingCleanup = backgroundCleanupTask
        backgroundCleanupTask = nil
        pendingCleanup?.cancel()
        let location = recognitionLocation
        let currentSpeechMode = speechMode
        let currentNoiseMode = noiseMode
        let speechEngine = onDeviceSpeechEngine
        let pcmEngine = audioEngine
        prewarmTask = Task {
            await pendingCleanup?.value
            guard !Task.isCancelled else { return }
            if location == .onDevice {
                await speechEngine.prewarm(speechMode: currentSpeechMode, noiseMode: currentNoiseMode)
            } else {
                pcmEngine.prewarm(noiseMode: currentNoiseMode)
            }
        }
    }

    public func handleAppDidBecomeActive() {
        recordEvent("scene=active")
        tcpClient.handleAppDidBecomeActive()
        prewarmActiveEngine()
    }

    public func handleAppDidBackground() {
        recordEvent("scene=background")
        if isRecording {
            cancelActiveRecording()
        }
        prewarmTask?.cancel()
        prewarmTask = nil
        backgroundCleanupTask?.cancel()
        let pcmEngine = audioEngine
        let speechEngine = onDeviceSpeechEngine
        backgroundCleanupTask = Task {
            guard !Task.isCancelled else { return }
            pcmEngine.deactivateSession()
            guard !Task.isCancelled else { return }
            await speechEngine.deactivateSession()
        }
    }

    // MARK: - Connection Actions

    public func connect(to discovered: DiscoveredMac) {
        connectionError = nil
        tcpClient.connect(
            to: .bonjour(name: discovered.name, endpoint: discovered.endpoint),
            token: pairingToken.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    public func connectManual() {
        connectionError = nil
        do {
            let parsed = try EndpointParser.parseHostAndPort(host: manualHost, port: manualPort)
            let token = pairingToken.trimmingCharacters(in: .whitespacesAndNewlines)
            let record = RecentMacRecord(
                name: parsed.name ?? parsed.host,
                host: parsed.host,
                port: parsed.port,
                token: token
            )
            saveRecentMac(record)
            tcpClient.connect(
                to: .hostPort(name: record.name, host: record.host, port: record.port),
                token: token
            )
        } catch {
            connectionError = describeEndpointError(error)
        }
    }

    public func connectRecentMac() {
        guard let recentMac else { return }
        connectionError = nil
        tcpClient.connect(
            to: .hostPort(name: recentMac.name, host: recentMac.host, port: recentMac.port),
            token: recentMac.token
        )
    }

    public func connectFromQRCode(_ rawCode: String) {
        connectionError = nil
        do {
            let parsed = try EndpointParser.parseQRCode(rawCode)
            let record = RecentMacRecord(
                name: parsed.name ?? parsed.host,
                host: parsed.host,
                port: parsed.port,
                token: parsed.token
            )
            saveRecentMac(record)
            tcpClient.connect(
                to: .hostPort(name: record.name, host: record.host, port: record.port),
                token: record.token
            )
            showToast("正在连接 \(record.name)…")
        } catch {
            connectionError = describeEndpointError(error)
            showToast(connectionError ?? "二维码格式无效")
        }
    }

    public func disconnect() {
        if isRecording {
            cancelActiveRecording()
        }
        tcpClient.disconnect(reason: "已手动断开")
    }

    // MARK: - Sync Config Actions

    public func setSpeechMode(_ mode: SpeechMode) {
        guard speechMode != mode else { return }
        speechMode = mode
        sendSyncConfig(SyncConfigPayload(speechMode: mode.rawValue))
        prewarmActiveEngine()
    }

    public func setLiveInject(_ enabled: Bool) {
        guard liveInject != enabled else { return }
        liveInject = enabled
        sendSyncConfig(SyncConfigPayload(liveInject: enabled))
    }

    public func setNoiseMode(_ mode: NoiseMode) {
        guard noiseMode != mode else { return }
        noiseMode = mode
        sendSyncConfig(SyncConfigPayload(noiseMode: mode.rawValue))
        prewarmActiveEngine()
    }

    public func setAIEnabled(_ enabled: Bool) {
        guard aiEnabled != enabled else { return }
        aiEnabled = enabled
        sendSyncConfig(SyncConfigPayload(aiEnabled: enabled))
    }

    public func selectPreset(_ presetId: String) {
        activePresetId = presetId
        aiEnabled = true
        sendSyncConfig(SyncConfigPayload(aiEnabled: true, activePresetId: presetId))
    }

    private func sendSyncConfig(_ payload: SyncConfigPayload) {
        guard isConnected else { return }
        tcpClient.sendJSON(type: .syncConfig, value: payload)
    }

    // MARK: - Recording State Machine

    public func beginHoldRecording() {
        guard talkMode == .hold else {
            recordEvent("ptt=blocked(wrong_talk_mode)")
            return
        }
        startRecordingSession()
    }

    public func updateHoldSwipeCancel(_ cancelling: Bool) {
        guard isRecording, talkMode == .hold else { return }
        if cancelling != isCancellingSwipe {
            isCancellingSwipe = cancelling
            streamGateLock.withLock {
                isStreamingAudio = !cancelling
            }
            if cancelling {
                heavyImpact.impactOccurred()
                heavyImpact.prepare()
            } else {
                lightImpact.impactOccurred()
                lightImpact.prepare()
            }
        }
    }

    public func endHoldRecording() {
        guard talkMode == .hold, isRecording else { return }
        if isCancellingSwipe {
            cancelActiveRecording()
        } else {
            finishActiveRecording()
        }
    }

    public func toggleTapRecording() {
        guard talkMode == .tap else { return }
        if isRecording {
            finishActiveRecording()
        } else {
            startRecordingSession()
        }
    }

    public func cancelActiveRecording() {
        guard isRecording else { return }
        recordEvent("ptt=cancel")
        recordEvent("audio=stop")
        let sessionLocation = activeSessionLocation
        activeSessionID = nil
        lastSentPartialPair = nil
        streamGateLock.withLock { isStreamingAudio = false }
        isRecording = false
        isCancellingSwipe = false
        stopRecordingTimer()
        audioLevel = 0

        if sessionLocation == .desktopAudio {
            _ = audioEngine.stop(flushRemainder: false, deactivateAudioSession: false)
            prewarmActiveEngine()
        } else {
            let engine = onDeviceSpeechEngine
            Task { @MainActor [weak self] in
                await engine.cancel(deactivateAudioSession: false)
                self?.prewarmActiveEngine()
            }
        }
        tcpClient.sendFrame(type: .audioCancel)

        committedText = ""
        volatileText = ""
        translatedText = ""
        aiStreamText = ""
        finalText = ""
        echoStatus = "已取消本次输入 · Mac 端已安全撤回"

        let notification = UINotificationFeedbackGenerator()
        notification.notificationOccurred(.warning)
    }

    private func finishActiveRecording() {
        guard isRecording else { return }
        recordEvent("ptt=up")
        recordEvent("audio=stop")
        let sessionID = activeSessionID
        let sessionLocation = activeSessionLocation
        streamGateLock.withLock { isStreamingAudio = false }
        isRecording = false
        isCancellingSwipe = false
        stopRecordingTimer()
        audioLevel = 0

        lightImpact.impactOccurred()
        lightImpact.prepare()

        if sessionLocation == .desktopAudio {
            activeSessionID = nil
            if let tail = audioEngine.stop(flushRemainder: true, deactivateAudioSession: false), !tail.isEmpty {
                tcpClient.sendAudioPCM(tail)
            }
            tcpClient.sendFrame(type: .audioEnd)
            echoStatus = aiEnabled ? "AI 后处理中…" : "正在定稿…"
        } else {
            echoStatus = aiEnabled ? "本机定稿 · AI 后处理中…" : "正在定稿上屏…"
            let engine = onDeviceSpeechEngine
            let client = tcpClient
            Task { @MainActor [weak self] in
                do {
                    let finalRecognized = try await engine.finish()
                    guard let self, self.activeSessionID == sessionID else { return }
                    self.activeSessionID = nil
                    let textToSend = finalRecognized.isEmpty
                        ? (self.committedText + self.volatileText).trimmingCharacters(in: .whitespacesAndNewlines)
                        : finalRecognized
                    self.committedText = textToSend
                    self.volatileText = ""
                    client.sendJSON(type: .clientTextFinal, value: ClientTextFinalPayload(text: textToSend))
                    self.prewarmActiveEngine()
                } catch {
                    guard let self, self.activeSessionID == sessionID else { return }
                    self.activeSessionID = nil
                    let fallback = (self.committedText + self.volatileText).trimmingCharacters(in: .whitespacesAndNewlines)
                    client.sendJSON(type: .clientTextFinal, value: ClientTextFinalPayload(text: fallback))
                    self.prewarmActiveEngine()
                }
            }
        }
    }

    private func startRecordingSession() {
        guard isConnected else {
            switch connectionState {
            case .connecting, .authenticating:
                recordEvent("ptt=blocked(reconnecting)")
                showToast("正在重连 Mac，请稍候…")
            case .disconnected, .connected:
                recordEvent("ptt=blocked(not_connected)")
                showToast("请先连接一台 Mac")
                selectedTab = .connect
            }
            return
        }
        guard !isRecording else {
            recordEvent("ptt=blocked(already_recording)")
            return
        }

        let sessionID = UUID()
        let sessionLocation = recognitionLocation
        activeSessionID = sessionID
        activeSessionLocation = sessionLocation
        lastSentPartialPair = nil
        recordEvent("ptt=down")
        recordEvent(sessionLocation == .onDevice ? "audio=start(onDevice)" : "audio=start(desktopAudio)")

        errorBanner = nil
        committedText = ""
        volatileText = ""
        translatedText = ""
        aiStreamText = ""
        finalText = ""
        lastLatencyMs = nil
        isCancellingSwipe = false

        isRecording = true
        recordingStartDate = Date()
        recordingElapsedSec = 0
        startRecordingTimer()

        mediumImpact.impactOccurred()
        mediumImpact.prepare()
        prewarmTask?.cancel()
        let pendingCleanup = backgroundCleanupTask
        backgroundCleanupTask = nil
        pendingCleanup?.cancel()

        if sessionLocation == .desktopAudio {
            echoStatus = "正在采集 16kHz PCM…"
            streamGateLock.withLock { isStreamingAudio = true }

            let startPayload = AudioStartPayload(
                sampleRate: AudioPCMChunker.sampleRate,
                channels: AudioPCMChunker.channels,
                bitDepth: AudioPCMChunker.bitDepth,
                speechMode: speechMode.rawValue,
                liveInject: liveInject,
                aiEnabled: aiEnabled,
                presetId: activePresetId,
                noiseMode: noiseMode.rawValue
            )
            tcpClient.sendJSON(type: .audioStart, value: startPayload)

            let activeNoiseMode = noiseMode
            let pcmEngine = audioEngine
            Task {
                await pendingCleanup?.value
                do {
                    try await pcmEngine.start(noiseMode: activeNoiseMode)
                    let stillActive = await MainActor.run {
                        self.activeSessionID == sessionID && self.isRecording
                    }
                    if !stillActive {
                        _ = pcmEngine.stop(flushRemainder: false, deactivateAudioSession: false)
                    }
                } catch {
                    await MainActor.run {
                        guard self.activeSessionID == sessionID else { return }
                        self.activeSessionID = nil
                        self.streamGateLock.withLock { self.isStreamingAudio = false }
                        self.isRecording = false
                        self.stopRecordingTimer()
                        self.tcpClient.sendFrame(type: .audioCancel)
                        self.recordEvent("audio=err(\(type(of: error)))")
                        self.errorBanner = error.localizedDescription
                        self.echoStatus = "麦克风采集启动失败"
                    }
                }
            }
        } else {
            echoStatus = "本机实时转写中…"
            streamGateLock.withLock { isStreamingAudio = false }

            let startPayload = ClientTextStartPayload(
                speechMode: speechMode.rawValue,
                liveInject: liveInject,
                aiEnabled: aiEnabled,
                presetId: activePresetId,
                source: IOSOnDeviceSpeechEngine.activeSource.rawValue
            )
            tcpClient.sendJSON(type: .clientTextStart, value: startPayload)

            let activeSpeechMode = speechMode
            let activeNoiseMode = noiseMode
            let engine = onDeviceSpeechEngine
            let client = tcpClient

            Task {
                await pendingCleanup?.value
                do {
                    _ = try await engine.start(
                        speechMode: activeSpeechMode,
                        noiseMode: activeNoiseMode,
                        onPartial: { [weak self] committed, volatile in
                            Task { @MainActor [weak self] in
                                guard let self,
                                      self.activeSessionID == sessionID,
                                      self.isRecording,
                                      !self.isCancellingSwipe else { return }
                                if let last = self.lastSentPartialPair, last.0 == committed && last.1 == volatile {
                                    return
                                }
                                self.lastSentPartialPair = (committed, volatile)
                                self.committedText = committed
                                self.volatileText = volatile
                                client.sendJSON(
                                    type: .clientTextPartial,
                                    value: ClientTextPartialPayload(committed: committed, volatile: volatile)
                                )
                            }
                        },
                        onAudioLevel: { [weak self] level in
                            Task { @MainActor [weak self] in
                                guard let self, self.activeSessionID == sessionID, self.isRecording else { return }
                                self.audioLevel = level
                            }
                        },
                        onInterruption: { [weak self] interruption in
                            Task { @MainActor [weak self] in
                                guard let self, self.activeSessionID == sessionID else { return }
                                self.handleAudioInterruption(interruption)
                            }
                        }
                    )
                    let stillActive = await MainActor.run {
                        self.activeSessionID == sessionID && self.isRecording
                    }
                    if !stillActive {
                        await engine.cancel(deactivateAudioSession: false)
                    }
                } catch {
                    await MainActor.run {
                        guard self.activeSessionID == sessionID else { return }
                        self.activeSessionID = nil
                        self.isRecording = false
                        self.stopRecordingTimer()
                        self.tcpClient.sendFrame(type: .audioCancel)
                        self.recordEvent("audio=err(\(type(of: error)))")
                        self.errorBanner = error.localizedDescription
                        self.echoStatus = "本机语音识别启动失败"
                    }
                }
            }
        }
    }

    private func handleAudioInterruption(_ event: AudioInterruptionEvent) {
        switch event {
        case .began:
            if isRecording {
                if activeSessionLocation == .onDevice {
                    finishActiveRecording()
                    echoStatus = "已被系统来电 / Siri 打断并定稿"
                } else {
                    streamGateLock.withLock { isStreamingAudio = false }
                    activeSessionID = nil
                    isRecording = false
                    isCancellingSwipe = false
                    stopRecordingTimer()
                    tcpClient.sendFrame(type: .audioEnd)
                    echoStatus = "已被系统来电 / Siri 打断并定稿"
                }
            }
        case .ended:
            break
        }
    }

    private func startRecordingTimer() {
        stopRecordingTimer()
        recordingTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard let self, self.isRecording, let start = self.recordingStartDate else { break }
                self.recordingElapsedSec = Date().timeIntervalSince(start)
            }
        }
    }

    private func stopRecordingTimer() {
        recordingTimer?.cancel()
        recordingTimer = nil
    }

    // MARK: - Protocol Event Handling

    private func handleClientEvent(_ event: PeerClientEvent) {
        switch event {
        case .stateChanged(let newState):
            connectionState = newState
            if case .disconnected(let reason) = newState {
                if isRecording {
                    streamGateLock.withLock { isStreamingAudio = false }
                    activeSessionID = nil
                    isRecording = false
                    isCancellingSwipe = false
                    stopRecordingTimer()
                    if activeSessionLocation == .desktopAudio {
                        _ = audioEngine.stop(flushRemainder: false)
                    } else {
                        let engine = onDeviceSpeechEngine
                        Task { await engine.cancel() }
                    }
                }
                if let reason, !reason.isEmpty {
                    connectionError = reason
                }
            }

        case .authOK(let ok):
            errorBanner = nil
            connectionError = nil
            applyServerConfig(
                speechModeRaw: ok.speechMode,
                liveInject: ok.liveInject,
                aiEnabled: ok.aiEnabled,
                activePresetId: ok.activePresetId,
                presets: ok.presets,
                noiseModeRaw: ok.noiseMode,
                voiceprintEnrolled: ok.voiceprintEnrolled
            )
            if selectedTab == .connect {
                selectedTab = .voice
            }
            showToast("已连接 \(connectedMacName)")

        case .textPartial(let partial):
            committedText = partial.committed
            volatileText = partial.volatile
            translatedText = partial.translated
            lastLatencyMs = partial.latencyMs
            if !isRecording {
                echoStatus = "识别回显 · \(partial.latencyMs)ms"
            } else {
                echoStatus = "实时流式回显 · \(partial.latencyMs)ms"
            }

        case .textAIDelta(let delta):
            aiStreamText += delta.text
            echoStatus = "AI 后处理 · \(delta.presetName)"

        case .textFinal(let finalPayload):
            committedText = finalPayload.raw
            volatileText = ""
            if !finalPayload.translated.isEmpty {
                translatedText = finalPayload.translated
            }
            finalText = finalPayload.final
            lastLatencyMs = finalPayload.totalMs
            echoStatus = finalPayload.injected
                ? "已上屏 · 耗时 \(finalPayload.totalMs)ms"
                : "定稿完成 · \(finalPayload.totalMs)ms"

        case .syncConfig(let sync):
            applyServerConfig(
                speechModeRaw: sync.speechMode,
                liveInject: sync.liveInject,
                aiEnabled: sync.aiEnabled,
                activePresetId: sync.activePresetId,
                presets: sync.presets,
                noiseModeRaw: sync.noiseMode,
                voiceprintEnrolled: sync.voiceprintEnrolled
            )

        case .serverError(let err):
            recordEvent("server=err(\(err.code))")
            errorBanner = "[\(err.code)] \(err.message)"
            if err.code == "AUTH_FAILED" {
                connectionError = err.message
                selectedTab = .connect
            }

        case .lifecycleEvent(let ev):
            recordEvent(ev)
        }
    }

    private func applyServerConfig(
        speechModeRaw: String?,
        liveInject: Bool?,
        aiEnabled: Bool?,
        activePresetId: String?,
        presets: [PresetSummary]?,
        noiseModeRaw: String?,
        voiceprintEnrolled: Bool?
    ) {
        if let raw = speechModeRaw, let mode = SpeechMode(rawValue: raw) {
            self.speechMode = mode
        }
        if let live = liveInject {
            self.liveInject = live
        }
        if let ai = aiEnabled {
            self.aiEnabled = ai
        }
        if let presetId = activePresetId {
            self.activePresetId = presetId
        }
        if let presets, !presets.isEmpty {
            self.presets = presets
        }
        if let noiseRaw = noiseModeRaw, let mode = NoiseMode(rawValue: noiseRaw) {
            self.noiseMode = mode
        }
        if let enrolled = voiceprintEnrolled {
            self.voiceprintEnrolled = enrolled
        }
    }

    // MARK: - Feedback

    public func presentFeedback(
        category: FeedbackCategory = .feature,
        prefillError: String? = nil,
        afterAlertDismiss: Bool = false
    ) {
        feedbackInitialCategory = category
        if let prefillError, !prefillError.isEmpty {
            lastErrorForFeedback = prefillError
            feedbackDraftSummary = "遇到报错：\(prefillError)\n\n复现步骤：\n1. "
        } else {
            feedbackDraftSummary = ""
        }

        if afterAlertDismiss {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 180_000_000)
                self?.isFeedbackSheetPresented = true
            }
        } else {
            isFeedbackSheetPresented = true
        }
    }

    public func makeFeedbackDiagnostics() -> FeedbackDiagnostics {
        let info = Bundle.main.infoDictionary
        let shortVersion = info?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let buildNumber = info?["CFBundleVersion"] as? String ?? "1"
        let appVersion = "\(shortVersion) (\(buildNumber))"

        let sanitizedConnection: String
        switch connectionState {
        case .connected(_, let channel, let rtt):
            if let rtt {
                sanitizedConnection = "\(channel) · \(rtt)ms"
            } else {
                sanitizedConnection = channel
            }
        case .connecting:
            sanitizedConnection = "连接中"
        case .authenticating:
            sanitizedConnection = "鉴权中"
        case .disconnected:
            sanitizedConnection = "未连接"
        }

        let recognitionModeLabel: String
        if recognitionLocation == .onDevice {
            let sourceName = IOSOnDeviceSpeechEngine.activeSource == .speechAnalyzer
                ? "SpeechAnalyzer"
                : "SFSpeech"
            recognitionModeLabel = "本机转写 (\(sourceName))"
        } else {
            recognitionModeLabel = "传语音给电脑"
        }

        return FeedbackDiagnostics(
            appVersion: appVersion,
            platform: "iOS",
            osVersion: UIDevice.current.systemVersion,
            deviceModel: Self.hardwareModelIdentifier(),
            connectionStatus: sanitizedConnection,
            recognitionMode: recognitionModeLabel,
            speechMode: "\(speechMode.displayName) (\(speechMode.rawValue))",
            noiseMode: "\(noiseMode.displayName) (\(noiseMode.rawValue))",
            liveInject: liveInject,
            aiEnabled: aiEnabled,
            lastError: lastErrorForFeedback,
            recentEvents: eventLog.snapshot()
        )
    }

    private func recordEvent(_ event: String) {
        eventLog.record(event)
    }

    private static func hardwareModelIdentifier() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let mirror = Mirror(reflecting: systemInfo.machine)
        let identifier = mirror.children.reduce(into: "") { result, element in
            guard let value = element.value as? Int8, value != 0 else { return }
            result.append(String(UnicodeScalar(UInt8(value))))
        }
        return identifier.isEmpty ? UIDevice.current.model : identifier
    }

    // MARK: - Utilities

    public func copyEchoText() {
        guard hasCopyableEcho else { return }
        UIPasteboard.general.string = displayEchoText
        let impact = UIImpactFeedbackGenerator(style: .light)
        impact.impactOccurred()
        showToast("已复制到剪贴板")
    }

    public func showToast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    private func describeEndpointError(_ error: Error) -> String {
        guard let parserErr = error as? EndpointParserError else {
            return error.localizedDescription
        }
        switch parserErr {
        case .invalidQRJSON:
            return "无法识别配对二维码 JSON 格式"
        case .unsupportedQRVersion(let v):
            return "不支持的配对二维码版本：v\(v)"
        case .emptyHost:
            return "请输入 Mac 的局域网 IP 或主机名"
        case .invalidPort(let p):
            return "端口号无效（\(p)），请填写 1~65535"
        case .invalidFormat:
            return "地址格式无效，示例：192.168.31.104:19876 或 [::1]:19876"
        }
    }
}
