import AVFoundation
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

/// Low-latency 20ms iOS audio capture pipeline.
/// Configures `AVAudioSession` with 16kHz preferred sample rate and 20ms IO buffer duration,
/// converts microphone input via `AVAudioConverter` into 16kHz / 16-bit Signed LE / Mono PCM,
/// emits exact 640-byte frames via `AudioPCMChunker`, and handles system interruptions cleanly.
public final class LowLatencyAudioEngine: @unchecked Sendable {
    public var onPCMFrame: (@Sendable (Data) -> Void)?
    public var onAudioLevel: (@Sendable (Float) -> Void)?
    public var onInterruption: (@Sendable (AudioInterruptionEvent) -> Void)?

    private let engine = AVAudioEngine()
    private let stateLock = NSLock()
    private var chunker = AudioPCMChunker()
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private var isRunning: Bool = false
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

    /// Requests microphone record permission if undetermined.
    public func requestPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    /// Starts low-latency 16kHz / 20ms PCM capture.
    public func start(noiseMode: NoiseMode) async throws {
        let granted = await requestPermission()
        guard granted else {
            throw AudioCaptureError.permissionDenied
        }

        _ = stop(flushRemainder: false)

        let session = AVAudioSession.sharedInstance()
        let sessionMode: AVAudioSession.Mode = noiseMode.prefersVoiceChatAudioSession ? .voiceChat : .measurement
        try session.setCategory(.record, mode: sessionMode, options: [])
        try session.setPreferredSampleRate(Double(AudioPCMChunker.sampleRate))
        try session.setPreferredIOBufferDuration(0.02) // 20ms hardware frame
        try session.setActive(true, options: [])

        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw AudioCaptureError.invalidHardwareFormat
        }

        guard let pcm16Format = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Double(AudioPCMChunker.sampleRate),
            channels: AVAudioChannelCount(AudioPCMChunker.channels),
            interleaved: true
        ) else {
            throw AudioCaptureError.converterUnavailable
        }

        guard let audioConverter = AVAudioConverter(from: inputFormat, to: pcm16Format) else {
            throw AudioCaptureError.converterUnavailable
        }

        stateLock.withLock {
            self.chunker.reset()
            self.converter = audioConverter
            self.targetFormat = pcm16Format
            self.lastLevelDispatchNs = 0
            self.isRunning = true
        }

        let bufferSize = AVAudioFrameCount(max(320, Int((inputFormat.sampleRate * 0.02).rounded())))
        inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: inputFormat) { [weak self] buffer, _ in
            self?.processInputBuffer(buffer)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            stateLock.withLock {
                self.isRunning = false
                self.converter = nil
            }
            throw AudioCaptureError.engineStartFailed(error)
        }
    }

    /// Stops audio capture and synchronously returns any partial trailing PCM bytes if `flushRemainder` is true.
    @discardableResult
    public func stop(flushRemainder: Bool = true) -> Data? {
        let wasRunning = stateLock.withLock { () -> Bool in
            let prev = isRunning
            isRunning = false
            return prev
        }

        if wasRunning {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }

        let tail: Data? = stateLock.withLock {
            let drained = flushRemainder ? chunker.flush(padWithSilence: false) : nil
            chunker.reset()
            converter = nil
            return drained
        }

        onAudioLevel?(0)
        return tail
    }

    // MARK: - Audio Processing

    private func processInputBuffer(_ inputBuffer: AVAudioPCMBuffer) {
        let (running, activeConverter, outFormat) = stateLock.withLock {
            (isRunning, converter, targetFormat)
        }
        guard running, let activeConverter, let outFormat else { return }

        let ratio = outFormat.sampleRate / inputBuffer.format.sampleRate
        let outFrameCapacity = AVAudioFrameCount(max(1, Int(ceil(Double(inputBuffer.frameLength) * ratio)) + 16))
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: outFrameCapacity) else {
            return
        }

        var error: NSError?
        var consumed = false
        let status = activeConverter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return inputBuffer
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
                let tail = self.stop(flushRemainder: true)
                if let tail, !tail.isEmpty {
                    self.onPCMFrame?(tail)
                }
                self.onInterruption?(.began)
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
