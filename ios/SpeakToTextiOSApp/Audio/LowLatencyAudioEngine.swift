@preconcurrency import AVFoundation
import Foundation
import SpeakToTextiOSCore

public enum AudioInterruptionEvent: Sendable {
    case began
    case ended(shouldResume: Bool)
}

public enum AudioCaptureError: Error, LocalizedError {
    case permissionDenied
    case invalidHardwareFormat
    case converterUnavailable
    case engineStartFailed(Error)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未获得麦克风权限，请在系统设置中允许 SpeakToText 访问麦克风。"
        case .invalidHardwareFormat:
            return "音频输入硬件格式不可用。"
        case .converterUnavailable:
            return "无法创建 16kHz PCM 音频转换器。"
        case .engineStartFailed(let err):
            return "音频采集引擎启动失败：\(err.localizedDescription)"
        }
    }
}

private final class CaptureConvertState: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
    var consumed: Bool = false
    init(buffer: AVAudioPCMBuffer) { self.buffer = buffer }
}

/// Low-latency 20ms iOS audio capture pipeline.
/// Configures `AVAudioSession` safely (`.playAndRecord` for both `.voiceChat` and `.measurement`
/// to avoid `OSStatus -50` parameter errors), dynamically matches hardware input format via
/// `AVAudioConverter` into 16kHz / 16-bit Signed LE / Mono PCM, and emits exact 640-byte frames.
public final class LowLatencyAudioEngine: @unchecked Sendable {
    public var onPCMFrame: (@Sendable (Data) -> Void)?
    public var onAudioLevel: (@Sendable (Float) -> Void)?
    public var onInterruption: (@Sendable (AudioInterruptionEvent) -> Void)?

    private let engine = AVAudioEngine()
    private let stateLock = NSLock()
    private var chunker = AudioPCMChunker()
    private var converter: AVAudioConverter?
    private var converterInputFormat: AVAudioFormat?
    private var targetFormat: AVAudioFormat?
    private var isRunning: Bool = false
    private var tapInstalled: Bool = false
    private var sessionActive: Bool = false
    private var configuredVoiceChat: Bool?
    private var lastLevelDispatchNs: UInt64 = 0
    private var interruptionObserver: NSObjectProtocol?

    public init() {
        registerInterruptionObserver()
    }

    deinit {
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
    }

    /// Requests microphone record permission if undetermined (fast synchronous check when already granted).
    public func requestPermission() async -> Bool {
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

    /// Pre-warms `AVAudioSession` so pressing "按住说话" starts capturing with near-zero delay.
    public func prewarm(noiseMode: NoiseMode) {
        let session = AVAudioSession.sharedInstance()
        guard session.recordPermission == .granted else { return }
        let running = stateLock.withLock { isRunning }
        guard !running else { return }
        try? configureAudioSessionIfNeeded(noiseMode: noiseMode)
    }

    /// Deactivates the shared audio session cleanly (e.g. when app enters background or switches engine).
    public func deactivateSession() {
        _ = stop(flushRemainder: false, deactivateAudioSession: true)
    }

    /// Starts low-latency 16kHz / 20ms PCM capture.
    public func start(noiseMode: NoiseMode) async throws {
        let granted = await requestPermission()
        guard granted else {
            throw AudioCaptureError.permissionDenied
        }

        _ = stop(flushRemainder: false, deactivateAudioSession: false)

        try configureAudioSessionIfNeeded(noiseMode: noiseMode)

        guard let pcm16Format = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Double(AudioPCMChunker.sampleRate),
            channels: AVAudioChannelCount(AudioPCMChunker.channels),
            interleaved: true
        ) else {
            throw AudioCaptureError.converterUnavailable
        }

        // Reset AVAudioEngine so `inputNode` picks up the latest AVAudioSession route/sample-rate cleanly.
        engine.stop()
        engine.reset()

        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw AudioCaptureError.invalidHardwareFormat
        }

        guard let audioConverter = AVAudioConverter(from: inputFormat, to: pcm16Format) else {
            throw AudioCaptureError.converterUnavailable
        }

        stateLock.withLock {
            self.chunker.reset()
            self.converter = audioConverter
            self.converterInputFormat = inputFormat
            self.targetFormat = pcm16Format
            self.lastLevelDispatchNs = 0
            self.isRunning = true
            self.tapInstalled = true
        }

        // Passing `format: nil` guarantees the tap matches bus 0's live hardware format without throwing OSStatus -50.
        let bufferSize = AVAudioFrameCount(max(320, Int((inputFormat.sampleRate * 0.02).rounded())))
        inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: nil) { [weak self] buffer, _ in
            self?.processInputBuffer(buffer)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            let hadTap = stateLock.withLock { () -> Bool in
                let prev = tapInstalled
                tapInstalled = false
                isRunning = false
                converter = nil
                converterInputFormat = nil
                return prev
            }
            if hadTap {
                inputNode.removeTap(onBus: 0)
            }
            engine.stop()
            throw AudioCaptureError.engineStartFailed(error)
        }
    }

    /// Stops audio capture and synchronously returns any partial trailing PCM bytes if `flushRemainder` is true.
    @discardableResult
    public func stop(flushRemainder: Bool = true, deactivateAudioSession: Bool = false) -> Data? {
        let (wasRunning, hadTap) = stateLock.withLock { () -> (Bool, Bool) in
            let prevRun = isRunning
            let prevTap = tapInstalled
            isRunning = false
            tapInstalled = false
            return (prevRun, prevTap)
        }

        if hadTap {
            engine.inputNode.removeTap(onBus: 0)
        }
        if wasRunning || engine.isRunning {
            engine.stop()
        }
        if deactivateAudioSession {
            let wasActive = stateLock.withLock { () -> Bool in
                let prev = sessionActive
                sessionActive = false
                configuredVoiceChat = nil
                return prev
            }
            if wasActive {
                try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
            }
        }

        let tail: Data? = stateLock.withLock {
            let drained = flushRemainder ? chunker.flush(padWithSilence: false) : nil
            chunker.reset()
            converter = nil
            converterInputFormat = nil
            return drained
        }

        onAudioLevel?(0)
        return tail
    }

    // MARK: - Audio Session

    private func configureAudioSessionIfNeeded(noiseMode: NoiseMode) throws {
        let useVoiceChat = noiseMode.prefersVoiceChatAudioSession
        let alreadyReady = stateLock.withLock {
            sessionActive && configuredVoiceChat == useVoiceChat
        }
        if alreadyReady {
            return
        }

        let session = AVAudioSession.sharedInstance()
        let sessionMode: AVAudioSession.Mode = useVoiceChat ? .voiceChat : .measurement
        // IMPORTANT: `.voiceChat` requires `.playAndRecord` on iOS (passing `.record` throws OSStatus -50).
        // Using `.playAndRecord` for both modes also avoids costly CoreAudio category switching.
        try session.setCategory(
            .playAndRecord,
            mode: sessionMode,
            options: [.defaultToSpeaker, .allowBluetooth]
        )
        // Best-effort hints; hardware routes locked to 48kHz/24kHz will be resampled cleanly by AVAudioConverter.
        try? session.setPreferredSampleRate(Double(AudioPCMChunker.sampleRate))
        try? session.setPreferredIOBufferDuration(0.02)
        try session.setActive(true, options: [])

        stateLock.withLock {
            sessionActive = true
            configuredVoiceChat = useVoiceChat
        }
    }

    // MARK: - Audio Processing

    private func processInputBuffer(_ inputBuffer: AVAudioPCMBuffer) {
        let (running, activeConverter, outFormat): (Bool, AVAudioConverter?, AVAudioFormat?) = stateLock.withLock {
            guard isRunning, let outFormat = targetFormat else {
                return (false, nil, nil)
            }
            if let existing = converter, converterInputFormat == inputBuffer.format {
                return (true, existing, outFormat)
            }
            if let fresh = AVAudioConverter(from: inputBuffer.format, to: outFormat) {
                converter = fresh
                converterInputFormat = inputBuffer.format
                return (true, fresh, outFormat)
            }
            return (false, nil, nil)
        }
        guard running, let activeConverter, let outFormat else { return }

        let ratio = outFormat.sampleRate / max(1.0, inputBuffer.format.sampleRate)
        let outFrameCapacity = AVAudioFrameCount(max(1, Int(ceil(Double(inputBuffer.frameLength) * ratio)) + 32))
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: outFrameCapacity) else {
            return
        }

        var error: NSError?
        let convertState = CaptureConvertState(buffer: inputBuffer)
        let status = activeConverter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if convertState.consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            convertState.consumed = true
            outStatus.pointee = .haveData
            return convertState.buffer
        }

        guard status != .error, error == nil, outputBuffer.frameLength > 0 else {
            return
        }

        let byteCount = Int(outputBuffer.frameLength) * MemoryLayout<Int16>.size * Int(outFormat.channelCount)
        guard let int16Ptr = outputBuffer.int16ChannelData?[0] else {
            return
        }
        let pcmData = Data(bytes: int16Ptr, count: byteCount)

        let (frames, shouldEmitLevel, level): ([Data], Bool, Float) = stateLock.withLock {
            guard isRunning else { return ([], false, 0) }
            let emitted = chunker.append(pcmData)
            let nowNs = DispatchTime.now().uptimeNanoseconds
            if nowNs - lastLevelDispatchNs >= 66_000_000 {
                lastLevelDispatchNs = nowNs
                return (emitted, true, AudioPCMChunker.computeNormalizedRMS(pcm16LE: pcmData))
            }
            return (emitted, false, 0)
        }
        for frame in frames {
            onPCMFrame?(frame)
        }
        if shouldEmitLevel {
            onAudioLevel?(level)
        }
    }

    // MARK: - Interruption Handling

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
            switch type {
            case .began:
                let wasRunning = self.stateLock.withLock { () -> Bool in
                    self.sessionActive = false
                    self.configuredVoiceChat = nil
                    return self.isRunning
                }
                if wasRunning {
                    _ = self.stop(flushRemainder: false, deactivateAudioSession: false)
                    self.onInterruption?(.began)
                }
            case .ended:
                let rawOptions = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
                self.onInterruption?(.ended(shouldResume: options.contains(.shouldResume)))
            @unknown default:
                break
            }
        }
    }
}
